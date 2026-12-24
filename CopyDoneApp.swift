import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct CopyDoneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = CopyModel.shared

    var body: some Scene {
        WindowGroup("Copy Done") {
            ContentView(model: model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}   // one window only
            CommandGroup(replacing: .appInfo) {
                Button("About Copy Done") { AboutPanel.show() }
            }
        }
    }
}

/// The About window, with a list of what the app does.
@MainActor
enum AboutPanel {
    static let features = [
        "Copies files and folders, including hidden files",
        "Never overwrites or deletes your files",
        "Checks every copy against its original, reading it back from the drive",
        "Counts files, folders and bytes on both sides and shows them side by side",
        "Checks there is enough free space before starting",
        "Runs several copies at once, or queues them to run one after another",
        "Copies only what's missing when items are already there",
        "Keeps a file that differs, renamed as an older copy, instead of replacing it",
        "Remembers unfinished copies after a quit, crash or power cut",
        "Cancels straight away, leaving no half-finished files",
        "Shows speed and time left, and how long each copy took",
        "Keeps your Mac awake while copying",
        "Keeps dates, tags, permissions and locked files where the drive allows",
        "Can save SHA-256 checksums with a copy, to check it again later without the original",
        "Plays a sound and keeps the result on screen until you dismiss it",
    ]

    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let hosting = NSHostingView(rootView: AboutView())
            let newWindow = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                     backing: .buffered, defer: false)
            newWindow.title = "About Copy Done"
            newWindow.isReleasedWhenClosed = false
            newWindow.contentView = hosting
            newWindow.setContentSize(hosting.fittingSize)
            newWindow.center()
            window = newWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
            VStack(spacing: 2) {
                Text("Copy Done").font(.title2.weight(.semibold))
                Text("Version \(version)").font(.callout).foregroundColor(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(AboutPanel.features, id: \.self) { feature in
                    Label {
                        Text(feature).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        .frame(width: 440)
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the window mid-copy leaves copies running; click the Dock icon to reopen it.
        !CopyModel.shared.isRunning
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard CopyModel.shared.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A copy is still running"
        alert.informativeText = "If you quit now, the copy will be incomplete. You can continue it the next time you open Copy Done."
        alert.addButton(withTitle: "Keep Copying")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

/// One copy: its progress while running, then its result.
@MainActor
final class CopyJob: ObservableObject, Identifiable {
    let id = UUID()
    let number: Int       // shown as "Copy 1", "Copy 2" and so on
    let sources: [URL]
    let destination: URL
    let resume: Bool      // carry on with a copy that is already partly there

    @Published var progress = CopyProgress(phase: "Starting", currentName: "", fraction: 0)
    @Published var isCancelling = false
    @Published var report: CopyReport?
    @Published var isWaiting = false    // queued behind another copy
    /// When this run began, not counting time in the queue, and how long it took in the end.
    @Published private(set) var runningSince: Date?
    @Published private(set) var timeTaken: TimeInterval?

    /// Called when what needs to be remembered about this copy may have changed.
    var onChange: () -> Void = {}

    private let startedAt: Date
    private var copyingBegan = false
    let saveChecksums: Bool
    let createdAt = Date()
    private let engine: CopyEngine
    private let earlierRuns: [UUID]     // the runs this copy carries on from
    let volumes: [String: String]       // which drive each path was on when it was set up
    private(set) var clockAtStart = 0.0
    private var activity: NSObjectProtocol?

    init(number: Int, sources: [URL], destination: URL, resume: Bool = false,
         saveChecksums: Bool = false, earlierRuns: [UUID] = [],
         volumes: [String: String] = [:]) {
        self.number = number
        self.saveChecksums = saveChecksums
        self.sources = sources
        self.destination = destination
        self.resume = resume
        self.earlierRuns = earlierRuns
        // What was known before counts, not what is connected now.
        self.volumes = CopyEngine.volumeIDs(of: sources + [destination]).merging(volumes) { $1 }
        engine = CopyEngine(earlierRuns: earlierRuns, volumes: self.volumes)
        startedAt = Date()
    }

    /// A copy that was cut off last time. It waits for you to click Continue.
    init(restoring copy: UnfinishedCopy) {
        number = copy.number
        saveChecksums = copy.saveChecksums ?? false
        sources = copy.sources.map { URL(fileURLWithPath: $0) }
        destination = URL(fileURLWithPath: copy.destination)
        resume = copy.hadStarted
        startedAt = copy.startedAt
        earlierRuns = copy.runs ?? []
        volumes = copy.volumes ?? [:]
        engine = CopyEngine()
        var report = CopyReport()
        report.interrupted = true
        report.started = copy.hadStarted
        report.finishedAt = copy.startedAt
        self.report = report
    }

    /// The runs that may have left a temporary file behind, for the next one to remove.
    var runs: [UUID] {
        let ran = report == nil ? !isWaiting : (report?.started == true && report?.interrupted == false)
        return ran ? earlierRuns + [engine.runID] : earlierRuns
    }

    /// What to remember if the app closes now, or nil if nothing is left to do.
    var unfinished: UnfinishedCopy? {
        let hadStarted = resume || copyingBegan || report?.started == true
        if let report = report {
            if report.succeeded { return nil }
            // Refused before it began, so there is nothing half-done.
            if !hadStarted && !report.interrupted { return nil }
        }
        return UnfinishedCopy(number: number, sources: sources.map { $0.path },
                              destination: destination.path, hadStarted: hadStarted,
                              startedAt: startedAt, saveChecksums: saveChecksums, runs: runs,
                              volumes: volumes)
    }

    var isRunning: Bool { report == nil }
    var targets: [URL] { sources.map { destination.appendingPathComponent($0.lastPathComponent) } }

    var route: String {
        let what = sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) items"
        return "\(what) → \(destination.lastPathComponent)"
    }

    var title: String { "Copy \(number): \(route)" }

    func start() {
        runningSince = Date()
        clockAtStart = steadyClock()
        // Stops the Mac going to sleep on its own during a long copy.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")

        let engine = self.engine
        let sources = self.sources
        let destination = self.destination
        let resume = self.resume
        let saveChecksums = self.saveChecksums
        DispatchQueue.global(qos: .userInitiated).async {
            let result = engine.run(sources: sources, destination: destination, resume: resume,
                                    saveChecksums: saveChecksums) { step in
                DispatchQueue.main.async { self.show(step) }
            }
            DispatchQueue.main.async { self.finish(result) }
        }
    }

    private func show(_ step: CopyProgress) {
        progress = step
        if !copyingBegan && step.phase == "Copying" {
            copyingBegan = true
            onChange()
        }
    }

    /// Copying now, as opposed to waiting in the queue or finished.
    var isActive: Bool { isRunning && !isWaiting }

    func cancel() {
        if isWaiting {
            // It never started, so there is nothing to stop.
            isWaiting = false
            var result = CopyReport()
            result.cancelled = true
            result.finishedAt = Date()
            report = result
            onChange()
            return
        }
        isCancelling = true
        engine.cancel()
    }

    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }

    private func finish(_ result: CopyReport) {
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        timeTaken = steadyClock() - clockAtStart
        report = result
        onChange()
        if !result.cancelled {
            NSSound(named: result.succeeded ? "Glass" : "Basso")?.play()
        }
    }
}

@MainActor
final class CopyModel: ObservableObject {
    static let shared = CopyModel()

    @Published var sources: [URL] = []
    @Published var destination: URL?
    @Published var jobs: [CopyJob] = []
    @Published var startProblem: String?
    @Published var checks: [CheckJob] = []

    /// Whether new copies save checksums. Off until you turn it on, then remembered.
    @Published var saveChecksums = UserDefaults.standard.bool(forKey: "saveChecksums") {
        didSet { UserDefaults.standard.set(saveChecksums, forKey: "saveChecksums") }
    }

    /// Whether copies wait their turn instead of running side by side. Off until
    /// you turn it on, then remembered.
    @Published var queueCopies = UserDefaults.standard.bool(forKey: "queueCopies") {
        didSet {
            UserDefaults.standard.set(queueCopies, forKey: "queueCopies")
            startWaitingCopies()
        }
    }

    private let store = UnfinishedCopies.standard

    private init() {
        jobs = store.load().map { CopyJob(restoring: $0) }
    }

    private func saveUnfinished() {
        store.save(jobs.compactMap { $0.unfinished })
    }

    var isRunning: Bool { jobs.contains { $0.isRunning } || checks.contains { $0.isRunning } }

    /// Copies and checks together, newest first.
    var items: [ListItem] {
        let copies = jobs.map { ListItem(id: $0.id, createdAt: $0.createdAt, kind: .copy($0)) }
        let checked = checks.map { ListItem(id: $0.id, createdAt: $0.createdAt, kind: .check($0)) }
        return (copies + checked).sorted { $0.createdAt > $1.createdAt }
    }

    private var nextCheckNumber: Int { (checks.map { $0.number }.max() ?? 0) + 1 }

    func chooseChecksumFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "sha256") { panel.allowedContentTypes = [type] }
        panel.message = "Choose the checksums file saved with a copy"
        if panel.runModal() == .OK, let file = panel.url {
            check(file, copyNumber: copyThatSaved(file)?.number)
        }
    }

    /// The copy in the list that saved this checksums file, if it's still there.
    private func copyThatSaved(_ file: URL) -> CopyJob? {
        let path = file.resolvingSymlinksInPath().path
        return jobs.first { job in
            let names = job.report?.checksumFiles ?? []
            return names.contains { name in
                job.destination.appendingPathComponent(name).resolvingSymlinksInPath().path == path
            }
        }
    }

    /// Checks the checksums saved by a finished copy, without asking for the file.
    func checkSaved(by job: CopyJob) {
        for name in job.report?.checksumFiles ?? [] {
            check(job.destination.appendingPathComponent(name), copyNumber: job.number)
        }
    }

    private func check(_ file: URL, copyNumber: Int?) {
        let job = CheckJob(number: nextCheckNumber, copyNumber: copyNumber, file: file)
        checks.insert(job, at: 0)
        job.start()
    }

    func dismissCheck(_ job: CheckJob) {
        checks.removeAll { $0.id == job.id }
    }
    var canStart: Bool { !sources.isEmpty && destination != nil }

    /// Starts again from 1 once every copy, and every check of one, has been dismissed,
    /// so a result still on screen never shares its number with a newer copy.
    private var nextNumber: Int {
        let used = jobs.map { $0.number } + checks.compactMap { $0.copyNumber }
        return (used.max() ?? 0) + 1
    }

    func chooseSources() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose the files or folders to copy"
        if panel.runModal() == .OK {
            sources = panel.urls
            startProblem = nil
        }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose the folder to copy into"
        if panel.runModal() == .OK {
            destination = panel.url
            startProblem = nil
        }
    }

    func start() {
        guard canStart, let destination = destination else { return }
        if launch(CopyJob(number: nextNumber, sources: sources, destination: destination,
                          saveChecksums: saveChecksums)) {
            sources = []      // ready for the next copy; the destination is kept
        }
    }

    /// Runs a copy again. If part of it is already there, only the rest is copied.
    func retry(_ job: CopyJob) {
        let resume = job.resume || job.report?.started == true || job.report?.alreadyThere == true
        if launch(CopyJob(number: job.number, sources: job.sources,
                          destination: job.destination, resume: resume,
                          saveChecksums: job.saveChecksums, earlierRuns: job.runs,
                          volumes: job.volumes)) {
            dismiss(job)
        }
    }

    private func launch(_ job: CopyJob) -> Bool {
        // A queued copy waits until it is alone, so it may overlap with others.
        if !queueCopies, let other = jobs.first(where: { $0.isRunning && conflicts(job, $0) }) {
            startProblem = "This overlaps with a copy that is still running (\(other.title)). Start it when that one finishes, or turn on Queue copies."
            return false
        }
        startProblem = nil
        job.onChange = { [weak self] in self?.jobChanged() }
        jobs.insert(job, at: 0)
        if queueCopies && jobs.contains(where: { $0.isRunning && $0.id != job.id }) {
            job.isWaiting = true
            saveUnfinished()
        } else {
            saveUnfinished()
            job.start()
        }
        return true
    }

    private func jobChanged() {
        saveUnfinished()
        startWaitingCopies()
    }

    /// Starts queued copies, oldest first: one at a time with Queue copies on,
    /// otherwise every one that doesn't overlap with a running copy.
    private func startWaitingCopies() {
        let waiting = jobs.filter { $0.isWaiting }.sorted { $0.createdAt < $1.createdAt }
        for job in waiting {
            let active = jobs.filter { $0.isActive }
            if queueCopies {
                if !active.isEmpty { return }
            } else if active.contains(where: { conflicts(job, $0) }) {
                continue
            }
            job.isWaiting = false
            saveUnfinished()
            job.start()
        }
    }

    /// The copy a queued copy is waiting for, to name it on screen.
    func waitingFor(_ job: CopyJob) -> CopyJob? {
        guard job.isWaiting else { return nil }
        let active = jobs.filter { $0.isActive }
        // With the queue off, it waits only for a copy it overlaps with.
        if !queueCopies { return active.first { conflicts(job, $0) } }
        let ahead = jobs.filter { $0.isWaiting && $0.createdAt < job.createdAt }
        return ahead.max { $0.createdAt < $1.createdAt } ?? active.first
    }

    func dismiss(_ job: CopyJob) {
        jobs.removeAll { $0.id == job.id }
        saveUnfinished()
    }

    /// Two copies may read the same originals, but neither may write to
    /// anything the other is reading or writing.
    private func conflicts(_ a: CopyJob, _ b: CopyJob) -> Bool {
        overlap(a.targets, b.targets) || overlap(a.sources, b.targets) || overlap(a.targets, b.sources)
    }

    private func overlap(_ first: [URL], _ second: [URL]) -> Bool {
        let a = first.map { comparablePath($0) }
        let b = second.map { comparablePath($0) }
        return a.contains { x in b.contains { y in x.hasPrefix(y) || y.hasPrefix(x) } }
    }

    private func comparablePath(_ url: URL) -> String {
        // The item may not exist yet, so resolve its parent folder instead.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(url.lastPathComponent).path.lowercased() + "/"
    }
}

struct ContentView: View {
    @ObservedObject var model: CopyModel

    var body: some View {
        VStack(spacing: 0) {
            setup
                .padding(20)
            Divider()
            if model.jobs.isEmpty && model.checks.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(model.items) { item in
                            switch item.kind {
                            case .copy(let job):
                                JobView(job: job, waitingFor: model.waitingFor(job)?.number,
                                        onRetry: { model.retry(job) },
                                        onCheck: { model.checkSaved(by: job) },
                                        onDismiss: { model.dismiss(job) })
                            case .check(let job):
                                CheckJobView(job: job, onDismiss: { model.dismissCheck(job) })
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(minWidth: 740, minHeight: 540)
        .background(Color(NSColor.underPageBackgroundColor))
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            PickerRow(symbol: "doc.on.doc", value: sourceName, detail: sourceDetail,
                      placeholder: "Choose the files or folders to copy",
                      button: "Choose Items…") { model.chooseSources() }
            PickerRow(symbol: "externaldrive", value: model.destination?.lastPathComponent,
                      detail: model.destination?.deletingLastPathComponent().path,
                      placeholder: "Choose the folder to copy into",
                      button: "Copy Into…") { model.chooseDestination() }
            if let problem = model.startProblem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: $model.saveChecksums) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Save checksums")
                            Text("So the copy can be checked again later, even without the original")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $model.queueCopies) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Queue copies")
                            Text("Each copy starts when the one before it finishes")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
                .fixedSize()
                Spacer()
                Button {
                    model.chooseChecksumFile()
                } label: {
                    Label("Check a Copy…", systemImage: "checkmark.shield")
                }
                .controlSize(.large)
                .fixedSize()       // never cut the words short
                Button {
                    model.start()
                } label: {
                    Label("Start Copy", systemImage: "arrow.right.circle.fill")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .fixedSize()
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart)
            }
            .padding(.top, 4)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "doc.on.doc")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("No copies yet").font(.title3.weight(.semibold))
            Text("Choose what to copy and where to put it, then click Start Copy.\nYou can start another copy while one is running.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var sourceName: String? {
        switch model.sources.count {
        case 0: return nil
        case 1: return model.sources[0].lastPathComponent
        default: return "\(model.sources.count) items"
        }
    }

    private var sourceDetail: String? {
        switch model.sources.count {
        case 0: return nil
        case 1: return model.sources[0].deletingLastPathComponent().path
        default: return model.sources.map { $0.lastPathComponent }.joined(separator: ", ")
        }
    }
}

/// One of the two choices at the top: what to copy, and where to.
struct PickerRow: View {
    let symbol: String
    let value: String?
    let detail: String?
    let placeholder: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundColor(.accentColor)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(value ?? placeholder)
                    .font(value == nil ? .body : .body.weight(.semibold))
                    .foregroundColor(value == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                if let detail = detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            Button(button, action: action).controlSize(.large)
        }
        .padding(10)
        .card(cornerRadius: 10)
    }
}

struct JobView: View {
    @ObservedObject var job: CopyJob
    let waitingFor: Int?       // number of the copy this one is queued behind
    let onRetry: () -> Void
    let onCheck: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Copy \(job.number)")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(job.report?.color ?? (job.isWaiting ? .gray : .accentColor)))
                Text(job.route).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if job.isRunning {
                    Button(job.isWaiting ? "Remove" : "Cancel") { job.cancel() }.disabled(job.isCancelling)
                }
            }
            if let report = job.report {
                ResultView(job: job, report: report, onRetry: onRetry, onCheck: onCheck, onDismiss: onDismiss)
            } else if job.isWaiting {
                HStack(spacing: 10) {
                    Image(systemName: "clock")
                        .font(.system(size: 20))
                        .foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Waiting in the queue").font(.subheadline.weight(.semibold))
                        Text(waitingFor.map { "Starts when Copy \($0) finishes" } ?? "Starts when the copy before it finishes")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                ProgressSection(progress: job.progress, isCancelling: job.isCancelling, since: job.runningSince,
                                clockAtStart: job.clockAtStart, isCopy: true)
            }
        }
        .padding(16)
        .card(cornerRadius: 12)
    }
}

/// Seconds on a clock that nobody can set, and that keeps going while the Mac is
/// asleep. The time of day can be changed in the middle of a copy.
func steadyClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

/// Like a stopwatch: 0:07, 12:34 or 5:03:21.
func elapsedText(_ interval: TimeInterval) -> String {
    let seconds = Int(max(interval, 0) + 0.05)     // a tick can arrive a hair early
    let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest)
                     : String(format: "%d:%02d", minutes, rest)
}

/// The stopwatch after it has stopped, kept with the result.
struct TimeTakenLabel: View {
    let time: TimeInterval

    var body: some View {
        Label("Total time \(elapsedText(time))", systemImage: "stopwatch")
            .font(.callout.monospacedDigit())
            .foregroundColor(.secondary)
    }
}

/// A progress bar with the phase, percentage, current file, speed and time left.
struct ProgressSection: View {
    let progress: CopyProgress
    let isCancelling: Bool
    let since: Date?
    let clockAtStart: Double
    var isCopy = false      // a copy has two steps, a check of one has only one

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isCancelling ? "Cancelling…" : phase)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let since = since {
                    // Counts up once a second by itself, even while one big file is being copied.
                    TimelineView(.periodic(from: since, by: 1)) { _ in
                        Label(elapsedText(steadyClock() - clockAtStart), systemImage: "stopwatch")
                    }
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
                    .help("Time so far")
                    .padding(.trailing, 8)
                }
                Text("\(Int(fraction * 100))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            ProgressView(value: fraction)
            HStack {
                Text(progress.currentName.isEmpty ? " " : progress.currentName)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text(pace).font(.callout.monospacedDigit())
            }
            .font(.callout)
            .foregroundColor(.secondary)
            if isCopy && !isCancelling {
                Text("Keep the drives connected until both steps have finished.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// The bar is about halfway when the copying ends, so say what each half is.
    private var phase: String {
        guard isCopy else { return progress.phase }
        switch progress.phase {
        case "Copying", "Finishing writing": return progress.phase + " (step 1 of 2)"
        case "Checking", "Comparing totals", "Saving checksums": return progress.phase + " (step 2 of 2)"
        default: return progress.phase      // starting or counting
        }
    }

    private var fraction: Double { min(max(progress.fraction, 0), 1) }

    private var pace: String {
        var parts: [String] = []
        if let speed = progress.bytesPerSecond {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s")
        }
        if let seconds = progress.secondsLeft {
            parts.append(timeLeft(seconds))
        }
        return parts.joined(separator: " · ")
    }

    private func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "less than a minute left" }
        let minutes = Int(min(seconds / 60, 60_000).rounded(.up))
        if minutes < 60 { return minutes == 1 ? "about 1 minute left" : "about \(minutes) minutes left" }
        return "about \(minutes / 60) h \(minutes % 60) min left"
    }
}

/// The original and the copy side by side, counted after the copy finished.
struct TotalsView: View {
    let original: Tally
    let copy: Tally

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("").frame(width: 70, alignment: .leading)
                Text("Original").frame(width: 150, alignment: .trailing)
                Text("Copy").frame(width: 150, alignment: .trailing)
                Spacer(minLength: 0)
            }
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            Divider()
            row("Files", original.files.formatted(), nil, copy.files.formatted(), nil,
                same: original.files == copy.files)
            row("Folders", original.folders.formatted(), nil, copy.folders.formatted(), nil,
                same: original.folders == copy.folders)
            row("Size", size(original.bytes), bytes(original.bytes), size(copy.bytes), bytes(copy.bytes),
                same: original.bytes == copy.bytes)
        }
        .font(.callout.monospacedDigit())
        .padding(12)
        .frame(maxWidth: 540, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func row(_ label: String, _ first: String, _ firstDetail: String?,
                     _ second: String, _ secondDetail: String?, same: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundColor(.secondary).frame(width: 70, alignment: .leading)
            value(first, firstDetail)
            value(second, secondDetail)
            Spacer(minLength: 12)
            Label(same ? "Same" : "Different",
                  systemImage: same ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(same ? .green : .orange)
        }
    }

    private func value(_ text: String, _ detail: String?) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(text)
            if let detail = detail {
                Text(detail).font(.caption.monospacedDigit()).foregroundColor(.secondary)
            }
        }
        .frame(width: 150, alignment: .trailing)
    }

    private func size(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func bytes(_ value: Int64) -> String { value.formatted() + " bytes" }
}

struct ResultView: View {
    let job: CopyJob
    let report: CopyReport
    let onRetry: () -> Void
    let onCheck: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: report.symbol)
                    .font(.system(size: 28))
                    .foregroundColor(report.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.title3.weight(.semibold))
                    Text(detail)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if report.started, let time = job.timeTaken {
                        TimeTakenLabel(time: time)
                    }
                }
            }
            if let original = report.original, let copy = report.copy {
                TotalsView(original: original, copy: copy)
            }
            if !messages.isEmpty {
                MessageList(messages: messages, problemCount: report.problems.count + report.warnings.count)
            }
            HStack {
                if report.filesCopied + report.filesAlreadyThere > 0 {
                    Button {
                        job.showInFinder()
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                }
                if !report.checksumFiles.isEmpty {
                    Button {
                        onCheck()
                    } label: {
                        Label("Check This Copy", systemImage: "checkmark.shield")
                    }
                    .help("Checks the copy against the checksums saved with it")
                }
                Spacer()
                Button("Dismiss") { onDismiss() }
                if !report.succeeded {
                    Button(retryTitle) { onRetry() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var messages: [String] { report.problems + report.warnings + report.notes }

    private var retryTitle: String {
        if report.alreadyThere { return "Copy What's Missing" }
        return report.started || report.interrupted ? "Continue" : "Try Again"
    }

    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: report.bytesCopied, countStyle: .file)
        let time = report.finishedAt.formatted(date: .abbreviated, time: .shortened)
        if report.interrupted {
            return report.started ? "Copy Done closed before this finished. Started \(time)"
                                  : "Copy Done closed before this started. Added \(time)"
        }
        var parts = [report.filesCopied == 1 ? "1 file copied" : "\(report.filesCopied.formatted()) files copied"]
        if report.filesCopied > 0 { parts[0] += " (\(size))" }
        if report.filesAlreadyThere > 0 { parts.append("\(report.filesAlreadyThere.formatted()) already there") }
        if report.cancelled { return parts.joined(separator: ", ") + " before you cancelled, \(time)" }
        if !report.started { return "Nothing was copied, \(time)" }
        parts.append(report.succeeded ? "all checked" : "\(report.problems.count) problem(s)")
        return parts.joined(separator: ", ") + ". Finished \(time)"
    }
}

extension CopyReport {
    var title: String {
        if interrupted { return "Copy interrupted" }
        if cancelled { return "Copy cancelled" }
        if !started { return "Copy not started" }
        if succeeded && !warnings.isEmpty { return "Copy completed, with a warning" }
        return succeeded ? "Copy completed successfully" : "Copy finished with problems"
    }

    var symbol: String {
        if cancelled { return "minus.circle.fill" }
        return succeeded && warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    var color: Color {
        if cancelled { return .gray }
        return succeeded && warnings.isEmpty ? .green : .orange
    }
}

extension View {
    /// A raised panel that looks right in light and dark mode.
    func card(cornerRadius: CGFloat) -> some View {
        background(RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color(NSColor.controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    }
}

/// A shaded, scrolling list of problems (first) and notes.
struct MessageList: View {
    let messages: [String]
    let problemCount: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(messages.indices, id: \.self) { index in
                    let isProblem = index < problemCount
                    Label {
                        Text(messages[index]).textSelection(.enabled)
                    } icon: {
                        Image(systemName: isProblem ? "xmark.octagon.fill" : "info.circle.fill")
                            .foregroundColor(isProblem ? .orange : .secondary)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: messages.count > 2 ? 140 : 70)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}

/// One entry in the list: a copy, or a check of a checksums file.
/// Its id and date are copied in when it's made, so SwiftUI can read them from anywhere.
struct ListItem: Identifiable {
    enum Kind {
        case copy(CopyJob)
        case check(CheckJob)
    }

    let id: UUID
    let createdAt: Date
    let kind: Kind
}

/// Checking a copy against its saved checksums.
@MainActor
final class CheckJob: ObservableObject, Identifiable {
    let id = UUID()
    let number: Int       // shown as "Check 1", "Check 2" and so on
    let copyNumber: Int?  // the copy being checked, shown instead when it's known
    let file: URL
    let createdAt = Date()

    @Published var progress = CopyProgress(phase: "Starting", currentName: "", fraction: 0)
    @Published var isCancelling = false
    @Published var report: CheckReport?
    @Published private(set) var runningSince: Date?
    @Published private(set) var timeTaken: TimeInterval?

    private let checker = ChecksumChecker()
    private(set) var clockAtStart = 0.0
    private var activity: NSObjectProtocol?

    init(number: Int, copyNumber: Int?, file: URL) {
        self.number = number
        self.copyNumber = copyNumber
        self.file = file
    }

    var isRunning: Bool { report == nil }

    var label: String { copyNumber.map { "Check of Copy \($0)" } ?? "Check \(number)" }

    var route: String {
        var name = file.deletingPathExtension().lastPathComponent
        if name.hasSuffix(" checksums") { name = String(name.dropLast(" checksums".count)) }
        return "\(name) in \(file.deletingLastPathComponent().lastPathComponent)"
    }

    func start() {
        runningSince = Date()
        clockAtStart = steadyClock()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Checking files")
        let checker = self.checker
        let file = self.file
        DispatchQueue.global(qos: .userInitiated).async {
            let result = checker.run(checksums: file) { step in
                DispatchQueue.main.async { self.progress = step }
            }
            DispatchQueue.main.async { self.finish(result) }
        }
    }

    func cancel() {
        isCancelling = true
        checker.cancel()
    }

    func showInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    private func finish(_ result: CheckReport) {
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        timeTaken = steadyClock() - clockAtStart
        report = result
        if !result.cancelled {
            NSSound(named: result.succeeded ? "Glass" : "Basso")?.play()
        }
    }
}

struct CheckJobView: View {
    @ObservedObject var job: CheckJob
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(job.label)
                    .font(.caption.weight(.bold))
                    .fixedSize()
                    .foregroundColor(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(job.report?.color ?? .purple))
                Text(job.route).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if job.isRunning {
                    Button("Cancel") { job.cancel() }.disabled(job.isCancelling)
                }
            }
            if let report = job.report {
                CheckResultView(job: job, report: report, onDismiss: onDismiss)
            } else {
                ProgressSection(progress: job.progress, isCancelling: job.isCancelling, since: job.runningSince,
                                clockAtStart: job.clockAtStart)
            }
        }
        .padding(16)
        .card(cornerRadius: 12)
    }
}

struct CheckResultView: View {
    let job: CheckJob
    let report: CheckReport
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: report.symbol)
                    .font(.system(size: 28))
                    .foregroundColor(report.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.title3.weight(.semibold))
                    Text(detail)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if report.problems.isEmpty, let time = job.timeTaken {
                        TimeTakenLabel(time: time)
                    }
                }
            }
            if !messages.isEmpty {
                MessageList(messages: messages, problemCount: problemCount)
            }
            HStack {
                Button {
                    job.showInFinder()
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                Spacer()
                Button("Dismiss") { onDismiss() }
            }
        }
    }

    private static let limit = 300

    private var problemLines: [String] {
        var lines = report.problems
        lines += report.changed.map { "Changed since it was copied: \($0)" }
        lines += report.missing.map { "Missing: \($0)" }
        lines += report.unreadable.map { "Could not read \($0)" }
        if report.skippedLines > 0 && report.problems.isEmpty {
            // First, so it is never lost in a long list.
            lines.insert("\(report.skippedLines) line(s) in the checksums file could not be read, so the files they were for were not checked.", at: 0)
        }
        return lines
    }

    private var problemCount: Int { min(problemLines.count, CheckResultView.limit) }

    private var messages: [String] {
        var list = Array(problemLines.prefix(CheckResultView.limit))
        if problemLines.count > CheckResultView.limit {
            list.append("…and \((problemLines.count - CheckResultView.limit).formatted()) more.")
        }
        return list
    }

    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: report.bytesChecked, countStyle: .file)
        let time = report.finishedAt.formatted(date: .abbreviated, time: .shortened)
        let ok = report.filesOK == 1 ? "1 file matches" : "\(report.filesOK.formatted()) files match"
        if report.cancelled { return "\(ok) so far. Cancelled \(time)" }
        if !report.problems.isEmpty { return "Nothing was checked, \(time)" }
        if report.succeeded {
            let matched = report.filesOK == 1 ? "1 file matches its checksum"
                                              : "\(report.filesOK.formatted()) files match their checksums"
            return "\(matched) (\(size)), read back from the drive. Finished \(time)"
        }
        var parts = [ok]
        if !report.changed.isEmpty { parts.append("\(report.changed.count.formatted()) changed") }
        if !report.missing.isEmpty { parts.append("\(report.missing.count.formatted()) missing") }
        if !report.unreadable.isEmpty { parts.append("\(report.unreadable.count.formatted()) could not be read") }
        if report.skippedLines > 0 { parts.append("\(report.skippedLines.formatted()) line(s) skipped") }
        return parts.joined(separator: ", ") + ". Finished \(time)"
    }
}

extension CheckReport {
    var title: String {
        if cancelled { return "Check cancelled" }
        if !problems.isEmpty { return "Check not started" }
        return succeeded ? "Every file matches" : "Check found problems"
    }

    var symbol: String {
        if cancelled { return "minus.circle.fill" }
        return succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
    }

    var color: Color {
        if cancelled { return .gray }
        return succeeded ? .green : .orange
    }
}
