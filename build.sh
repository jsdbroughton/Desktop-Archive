#!/bin/sh
set -eu
cd "$(dirname "$0")"
app="build/Desktop Archive Drive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
mkdir -p build/module-cache build/tmp
export CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache"
export TMPDIR="$PWD/build/tmp"
xcrun swift generate_icon.swift
xcrun swiftc -swift-version 5 -O -framework AppKit -framework ServiceManagement DesktopArchiveDrive.swift -o "$app/Contents/MacOS/DesktopArchiveDrive"
cp archive.py "$app/Contents/Resources/archive.py"
cp build/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $app"
