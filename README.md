## Copy Done 1.4

A file copier for your Mac that tells you clearly when a copy has finished, and checks that it worked.

Finder closes its progress window when a copy ends and never confirms it. Copy Done compares every copy with
its original, counts both sides, and keeps the result on screen until you dismiss it.

### Screenshots

| Copying and checking | Finished | About |
| --- | --- | --- |
| ![Save checksums switch, a check and a copy](screenshots/copydone-start.png) | ![A finished copy with totals](screenshots/copydone-result.png) | ![About window](screenshots/copydone-about.png) |

### Copying

- Copies **files and folders**, including hidden files.
- **Never overwrites or deletes your files.** If an item is already there, nothing is replaced.
- Runs **several copies at once**, each with its own progress bar, numbered **Copy 1, Copy 2** and so on.
- **Queue copies**, if you turn it on, makes each new copy wait its turn and start by itself when the one before it
  finishes. Often faster with hard drives, which slow down when two copies use them at once.
- Shows the **speed and time left**, and the file being copied.
- **Cancel** stops straight away, partway through a file if need be, and leaves no half-finished files.
- Checks there is **enough free space** before starting, allowing for other copies to the same drive.
- Keeps your **Mac awake** while copying, then lets it sleep normally.
- Keeps **dates, tags, permissions and locked files** where the drive allows.

### Checking

- Every copied file is **read back and compared** with its original. The drive is told to finish writing first,
  and the copy is read from the drive rather than from the Mac's memory.
- At the end, **files, folders and bytes** on both sides are counted again and shown side by side, each marked
  **Same** or **Different**.
- The result stays on screen, with a sound, until you click **Dismiss**.

### Checking later

- Turn on **Save checksums** and each copy gets a SHA-256 checksum of every file, saved beside it in
  a small file such as `Photos checksums.sha256`. The switch is off until you turn it on, and is remembered.
- **Check This Copy** on a finished copy checks it straight away against the checksums it just saved.
- **Check a Copy…** opens that file later, reads every file back from the drive and lists any that have
  **changed** or gone **missing**, without needing the original. It never changes any files.
- The file uses the standard format, so Terminal can check it too: in the folder that holds it, run
  `shasum -a 256 -c "Photos checksums.sha256"`.
- A checksums file is never replaced. Copying again saves `Photos checksums 2.sha256` and so on.

### Carrying on

- **Copy What's Missing**: if the items are already there, only missing files are copied. Files that match are
  left alone.
- A file that **differs** from the original is renamed and kept as an older copy, beside the new one.
- **Remembers unfinished copies.** If the app quits, crashes or loses power partway, the copy is listed as
  **Copy interrupted** next time, ready to **Continue**.
- Folder dates and permissions are set to match the original again, in case the earlier copy was cut off before that.
- Each file is written under a temporary hidden name and only gets its real name once it is complete, so a file
  with its proper name is always a whole one.

### Install

Download `Copy.Done.zip` from the [latest release](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/CopyDone/releases/latest), unzip, and move `Copy Done.app` to your Applications folder.
Needs macOS 13 or later.

### Opening it the first time

The app is ad-hoc signed but not notarized by Apple (that needs a paid developer account), so macOS
warns you the first time you open it. Right-click the app and choose **Open**. If macOS still won't
open it, go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

To copy into protected places such as Desktop, Documents or an external drive, click **Allow** when macOS asks.

### Good to know

- **FAT32** drives can't hold a file of 4 GB or more.
- **Symbolic links** are copied as links, not as the files they point to.
- Files that change during the copy may fail the check. Quit apps such as Photos before copying their libraries.
- It copies your own files, but won't make a bootable copy of macOS.

### What's new in 1.4

- **A timer** counts up while something is being copied or checked. It stops when it finishes, and the total time stays
  with the result until you dismiss it. Time spent waiting in the queue isn't counted.
- **Step 1 of 2 and step 2 of 2** show whether it is copying or checking. The bar is about halfway when the copying ends,
  because every file is then read back and checked.
- **Continue and Try Again** make sure they have the same drives as before, not others with the same names.
- If a drive can't confirm that it has finished writing, the result shows a clear warning instead of a small note.
- The time left is steadier. It goes by the last minute, not the last ten seconds.
- A check of a copy can be cancelled right from the start, and button names are never cut short.

### What's new in 1.3.5

Bug fixes only:

- **Temporary files** have a name that is different for every copy, so a file of yours can never be mistaken for one
  and removed.
- **Renaming never replaces anything,** even a file that another app makes at the same moment, on drives that can't
  check and rename in one step.
- **Checking a copy** no longer says every file matches if part of the checksums file is damaged.
- **Hidden files whose names start with `._`** are now copied and counted. macOS was leaving them out on every kind of
  drive without saying so. The ones macOS makes itself, to hold tags on exFAT, FAT and network drives, are still left to
  the drive.
- **Copy What's Missing** checks for free space before it makes a new copy of a file that is the same size but different.
- If the drive reports that it could not finish writing, the copy says so.
- **Cancel** no longer waits for the drive to finish writing, for folder details or for checksums to be saved.
- **Continue** after a copy was cut off now keeps the tags on folders too.
- A queued copy names the copy that is just ahead of it, and one that never began no longer says it had started.
- It says so if no checksums could be saved because of the names of the files.

### What's new in 1.3.4

- Checking a copy now says which one it was, such as **Check of Copy 2**. Checking a file from an earlier copy
  that is no longer in the list still says **Check 1**, **Check 2** and so on.

### What's new in 1.3.3

- **Queue copies** switch, off by default: each new copy waits its turn and starts by itself when the one
  before it finishes. A waiting copy shows which copy it's waiting for, and **Remove** takes it out of the queue.

### What's new in 1.3

- **Save checksums** switch, off by default: saves a SHA-256 checksum of every copied file beside the copy.
- **Check This Copy** button on each finished copy that saved checksums, so there's no file to look for.
- **Check a Copy…** checks a copy against its saved checksums later, even without the original, and lists
  changed and missing files. Checks appear in the list as Check 1, Check 2 and so on.

### What's new in 1.0

- First release.

## Building

Requires macOS and the Xcode Command Line Tools (`xcode-select --install`).

```bash
bash test.sh && bash build.sh
```

`test.sh` runs the self-test. It makes a temporary folder and two small disk images (APFS and exFAT), tries
copies on them, including ones that are cancelled or killed partway, then removes everything it made.

`build.sh` compiles the app for both Apple Silicon and Intel, makes the icon from `icon_1024.png`, assembles
`Copy Done.app`, signs it ad-hoc (no Apple Developer account needed), zips it for sharing and opens it
(add `--no-open` to skip that).

| File | What it does |
| --- | --- |
| `CopyEngine.swift` | Copying, checking and counting |
| `Checksums.swift` | Saving checksums, and checking a copy against them later |
| `UnfinishedCopies.swift` | Remembers copies that didn't finish |
| `CopyDoneApp.swift` | The main window and the About window |
| `SelfTest/main.swift` | The self-test used by `test.sh` |

## Licence

Released under the GNU General Public License v3.0. See [LICENSE](LICENSE). This software comes with
no warranty.
