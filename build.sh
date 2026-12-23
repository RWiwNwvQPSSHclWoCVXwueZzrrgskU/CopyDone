#!/bin/bash
# Builds "Copy Done.app" (and Copy Done.zip for sharing) next to this script.
# Needs the Xcode command line tools: xcode-select --install
#
# Add --no-open to build without opening the app afterwards.

set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Copy Done"
EXEC_NAME="CopyDone"
BUNDLE_ID="local.copydone"
SOURCES=(CopyEngine.swift Checksums.swift UnfinishedCopies.swift CopyDoneApp.swift)
VERSION="1.3.4"
MIN_MACOS="13.0"
ARCHS=(arm64 x86_64)

OPEN=1
[ "${1:-}" = "--no-open" ] && OPEN=0

for f in "${SOURCES[@]}" icon_1024.png; do
    if [ ! -f "$f" ]; then echo "Error: $f not found next to this script." >&2; exit 1; fi
done

if pgrep -x "$EXEC_NAME" >/dev/null; then
    echo "Copy Done is open. Quit it, then run this again."
    exit 1
fi

echo "Cleaning old build..."
APP="$APP_NAME.app"
rm -rf "$APP" "$APP_NAME.zip" .build_tmp
mkdir -p .build_tmp "$APP/Contents/MacOS" "$APP/Contents/Resources"

# One copy of the program for Apple Silicon and one for Intel, joined together.
# If the other kind of Mac can't be built for, this Mac's kind is enough.
BUILT=()
for arch in "${ARCHS[@]}"; do
    echo "Compiling for $arch..."
    if swiftc -O -swift-version 5 -parse-as-library \
        -target "$arch-apple-macos$MIN_MACOS" \
        "${SOURCES[@]}" -o ".build_tmp/$EXEC_NAME-$arch"; then
        BUILT+=(".build_tmp/$EXEC_NAME-$arch")
    elif [ "$arch" != "$(uname -m)" ]; then
        echo "Could not build for $arch. This build will run only on $(uname -m) Macs."
    else
        exit 1
    fi
done
lipo -create "${BUILT[@]}" -output "$APP/Contents/MacOS/$EXEC_NAME"

echo "Making the icon..."
ICONSET=".build_tmp/AppIcon.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size icon_1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double icon_1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$EXEC_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "Signing..."
codesign --force --sign - "$APP"
touch "$APP"   # so Finder shows the new icon

echo "Zipping for sharing..."
ditto -c -k --keepParent "$APP" "$APP_NAME.zip"
rm -rf .build_tmp

echo "Built: $PWD/$APP"
echo "Zip:   $PWD/$APP_NAME.zip"
[ "$OPEN" = 1 ] && open "$APP"
exit 0
