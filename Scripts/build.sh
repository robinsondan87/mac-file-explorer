#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
swift build -c "$configuration"
binary="$(swift build -c "$configuration" --show-bin-path)/Explorer"
target="$PWD/dist/File Explorer.app"
mkdir -p "$target/Contents/MacOS" "$target/Contents/Resources"
cp "$binary" "$target/Contents/MacOS/Explorer"
if [[ "$configuration" == release ]]; then
    xcrun strip -S -x "$target/Contents/MacOS/Explorer"
fi
cp Resources/Info.plist "$target/Contents/"
cp Resources/Explorer.icns "$target/Contents/Resources/"
codesign --force --sign - "$target"
codesign --verify --strict "$target"
if [[ "${1:-}" == "--install" ]]; then
    destination="$HOME/Applications/File Explorer.app"
    if [[ -e "$destination" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" != "io.github.robinsondan87.MacFileExplorer" ]]; then
        echo "Another app exists at $destination" >&2
        exit 1
    fi
    mkdir -p "$HOME/Applications"
    ditto "$target" "$destination"
    codesign --verify --strict "$destination"
    echo "$destination"
else
    echo "$target"
fi
