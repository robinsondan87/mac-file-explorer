#!/bin/bash
# Create one drag-to-install image for Apple silicon and Intel Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/packaging.XXXXXX")
image="$stage/image"
mkdir "$image"
app="$image/File Explorer.app"
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
filename="Mac-File-Explorer-$version-universal.dmg"
identity="${SIGN_IDENTITY:--}"
if [[ -n "${NOTARY_PROFILE:-}" && "$identity" == "-" ]]; then
    echo "Developer ID signing is required for notarisation." >&2
    exit 1
fi
EXPLORER_OUTPUT_DIR="$image" CONFIGURATION=release ./Scripts/build.sh
case "$(uname -m)" in
    arm64) other=x86_64 ;;
    x86_64) other=arm64 ;;
    *) echo "Unknown host architecture" >&2; exit 1 ;;
esac
swift build -c release --arch "$other"
otherdir="$(swift build -c release --arch "$other" --show-bin-path)"
for path in MacOS/Explorer Helpers/ExplorerLauncher; do
    executable="$app/Contents/$path"
    xcrun lipo -create "$executable" "$otherdir/${path##*/}" -output "$stage/fat"
    xcrun strip -S -x "$stage/fat"
    case "$(xcrun lipo -archs "$stage/fat")" in
        "x86_64 arm64"|"arm64 x86_64") ;;
        *) echo "Both Intel and Apple silicon are required." >&2; exit 1 ;;
    esac
    mv "$stage/fat" "$executable"
done
sign=(--force --sign "$identity" --options runtime)
if [[ "$identity" != "-" ]]; then sign+=(--timestamp); fi
codesign "${sign[@]}" "$app/Contents/Helpers/ExplorerLauncher"
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$image/Applications"
hdiutil create -quiet -volname "File Explorer $version" -srcfolder "$image" -format UDZO -fs HFS+ "$stage/$filename"
if [[ "$identity" != "-" ]]; then
    codesign --force --sign "$identity" --timestamp "$stage/$filename"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$stage/$filename" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/$filename"
    xcrun stapler validate "$stage/$filename"
fi
hdiutil verify -quiet "$stage/$filename"
mv "$stage/$filename" "dist/$filename"
(cd dist && shasum -a 256 "$filename" > "$filename.sha256")
echo "$PWD/dist/$filename"
