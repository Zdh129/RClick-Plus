#!/bin/zsh
# RClick Plus 1.0.0 · Zdh129 · GPL-3.0
set -euo pipefail
cd "${0:A:h}"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo 'Requires an Apple silicon Mac with macOS 15.6 or later.' >&2; exit 1; }
if [[ ! -d Dependencies/WebP/rebuilt ]]; then
  bash Dependencies/WebP/rebuild.sh
fi
xcodebuild -project RClick.xcodeproj -scheme RClick -configuration Release \
  -derivedDataPath "$PWD/Derived" -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM="" ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES ENABLE_DEBUG_DYLIB=NO GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
  SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO COMPILER_INDEX_STORE_ENABLE=NO build
app='Derived/Build/Products/Release/RClick Plus.app'
ext="$app/Contents/PlugIns/FinderSyncExt.appex"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = io.github.Zdh129.RClickPlus
test "$(plutil -extract CFBundleIdentifier raw "$ext/Contents/Info.plist")" = io.github.Zdh129.RClickPlus.FinderSyncExt
for obj in "$app" "$ext"; do
  plutil -replace CFBundleDisplayName -string 'RClick Plus' "$obj/Contents/Info.plist"
  plutil -replace CFBundleName -string 'RClick Plus' "$obj/Contents/Info.plist"
  exe="$(plutil -extract CFBundleExecutable raw "$obj/Contents/Info.plist")"
  strip -S -x "$obj/Contents/MacOS/$exe"
done
mkdir -p "$app/Contents/Frameworks"
cp Dependencies/WebP/rebuilt/{libsharpyuv.0.dylib,libwebp.7.dylib} "$app/Contents/Frameworks/"
cp Dependencies/WebP/LICENSE "$app/Contents/Resources/libwebp-LICENSE.txt"
cp Dependencies/WebP/PATENTS "$app/Contents/Resources/libwebp-PATENTS.txt"
cp NOTICE.md LICENSE "$app/Contents/Resources/"
for lib in "$app"/Contents/Frameworks/*.dylib; do codesign --force --sign - --timestamp=none "$lib"; done
codesign --force --sign - --timestamp=none --entitlements FinderSyncExt/FinderSyncExt.entitlements "$ext"
codesign --force --sign - --timestamp=none --entitlements RClick/RClick.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
echo "$app"
