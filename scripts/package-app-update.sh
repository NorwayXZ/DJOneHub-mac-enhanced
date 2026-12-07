#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION=${1:?version tag required}
PARTS="$ROOT/dist/app-parts-universal"
[ -d "$PARTS/DJOneHubNotifier.app" ] || { echo 'Build universal DMG first' >&2; exit 1; }
TEMP=$(mktemp -d)
trap 'rm -rf "$TEMP"' EXIT
mkdir -p "$TEMP/DJOneHubUpdate"
# Remove the redundant libusb convenience symlink before cp -RL so we do not
# ship two dereferenced copies of libusb; djonehub-macos links libusb-1.0.0.dylib directly.
if [ -L "$PARTS/djonehub/lib/libusb-1.0.dylib" ]; then
  rm -f "$PARTS/djonehub/lib/libusb-1.0.dylib"
fi
cp -RL "$PARTS/djonehub" "$TEMP/DJOneHubUpdate/runtime"
rm -f "$TEMP/DJOneHubUpdate/runtime/lib/libusb-1.0.dylib"
cp -RL "$PARTS/DJOneHubNotifier.app" "$TEMP/DJOneHubUpdate/DJOneHubNotifier.app"
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$TEMP/DJOneHubUpdate" "$ROOT/dist/DJOneHub-macOS-universal-update.zip"
(cd "$ROOT/dist" && shasum -a 256 DJOneHub-macOS-universal-update.zip > DJOneHub-macOS-universal-update.zip.sha256)
echo "Update asset built for $VERSION"
