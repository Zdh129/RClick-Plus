#!/bin/zsh
# RClick Plus · Create a read-only distribution image, never modify /Applications.
set -euo pipefail
cd "${0:A:h}"
app='Derived/Build/Products/Release/RClick Plus.app'
codesign --verify --deep --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
test "$version" = "1.0.0"
mkdir -p dist
dmg="dist/RClick-Plus-$version-macOS-arm64.dmg"
[[ ! -e "$dmg" ]] || { echo "Already exists: $dmg" >&2; exit 1; }
stage="$(mktemp -d "$PWD/Derived/dmg-stage.XXXXXX")"
trap '[[ "$stage" == "$PWD"/Derived/dmg-stage.?????? && -d "$stage" && ! -L "$stage" ]] && /bin/rm -rf "$stage"' EXIT
ditto --noextattr --noqtn "$app" "$stage/RClick Plus.app"
ln -s /Applications "$stage/Applications"
cp INSTALL.txt "$stage/安装说明 - macOS only.txt"
cp LICENSE NOTICE.md "$stage/"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "RClick Plus - macOS only" -srcfolder "$stage" "$dmg"
hdiutil verify "$dmg"
shasum -a 256 "$dmg"
