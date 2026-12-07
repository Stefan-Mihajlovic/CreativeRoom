#!/bin/bash
# Build outside Spotlight, verify, then atomically replace the installed app.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
bundle_id=studio.creativeroom.editor
destination=/Applications/CreativeRoom.app
stage="$(mktemp -d /Applications/.CreativeRoom-install.XXXXXX)"
mv "$stage" "$stage.noindex"
stage="$stage.noindex"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/CreativeRoom-build.XXXXXX")"
registrar=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
    for copy in "$stage/CreativeRoom.app" "$scratch/DerivedData.noindex/Build/Products/Release/CreativeRoom.app"; do
        if [[ -d "$copy" ]]; then "$registrar" -u "$copy" || true; fi
    done
    rm -rf -- "$stage" "$scratch"
}
trap cleanup EXIT
app_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist"; }
check_closed() {
    if pgrep -x CreativeRoom >/dev/null; then
        echo "Save your work and quit CreativeRoom before installing." >&2
        exit 1
    fi
}
check_closed
xcodebuild -project "$repo/CreativeRoom.xcodeproj" -scheme CreativeRoom -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$scratch/DerivedData.noindex" build
built="$scratch/DerivedData.noindex/Build/Products/Release/CreativeRoom.app"
test "$(app_id "$built")" = "$bundle_id"
ditto "$built" "$stage/CreativeRoom.app"
codesign --verify --deep --strict "$stage/CreativeRoom.app"
check_closed
python3 "$repo/Scripts/clean-app-copies.py" --apply --exclude "$stage" --exclude "$scratch"
if [[ -e "$destination" ]]; then
    test "$(app_id "$destination")" = "$bundle_id"
    "$registrar" -u "$destination" || true
    /usr/bin/swift -e 'import Darwin
        let args = CommandLine.arguments
        if renamex_np(args[1], args[2], UInt32(RENAME_SWAP)) != 0 { perror("replace CreativeRoom"); exit(1) }' \
        "$stage/CreativeRoom.app" "$destination"
    # The old bundle is now in stage. Remove it immediately; do not retain .app backups.
    rm -rf -- "$stage/CreativeRoom.app"
else
    mv "$stage/CreativeRoom.app" "$destination"
fi
"$registrar" -f "$destination"
