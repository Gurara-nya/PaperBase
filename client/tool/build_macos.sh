#!/bin/bash
# Builds PaperBase for macOS and packs it as a disk image. Runs on a Mac only,
# with Xcode and Flutter 3.50 or later on it:
#
#   bash tool/build_macos.sh
#
# leaves build/macos/PaperBase-<version>-macos.dmg, for Apple and Intel
# processors alike. There is no Apple developer account behind it: a Mac that
# got it from the net asks to have it let through once, under
# 系统设置 > 隐私与安全性 > 仍要打开.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter build macos --release

app=build/macos/Build/Products/Release/PaperBase.app
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' \
  "$app/Contents/Info.plist")
image=build/macos/PaperBase-$version-macos.dmg

# With a signature that does not fit, or a part made for this processor only,
# it would open here and nowhere else.
codesign --verify --deep --strict "$app"
archs=$(lipo -archs "$app/Contents/MacOS/PaperBase")
for library in "$app"/Contents/Frameworks/*.framework; do
  name=$(basename "$library" .framework)
  # shellcheck disable=SC2086
  lipo "$library/$name" -verify_arch $archs ||
    { echo "$name is not for all of: $archs" >&2; exit 1; }
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/PaperBase.app"
ln -s /Applications "$stage/Applications"
rm -f "$image"
for attempt in 1 2 3 4 5; do
  if hdiutil create -quiet -volname PaperBase -srcfolder "$stage" -format UDZO "$image"; then
    break
  fi
  [ "$attempt" -lt 5 ] || { echo "hdiutil create failed after 5 attempts" >&2; exit 1; }
  rm -f "$image"
  sleep 2
done
hdiutil verify -quiet "$image"

echo "$image ($archs, $(du -h "$image" | cut -f1 | tr -d ' '))"
