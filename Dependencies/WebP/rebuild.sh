#!/bin/bash
# Build independent, relocatable arm64 libraries from the included release.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo "Use an Apple silicon Mac with the Xcode command-line tools." >&2; exit 1; }
archive=libwebp-1.6.0.tar.gz
/usr/bin/shasum -a 256 -c SHA256SUMS
[[ ! -e rebuilt && ! -L rebuilt ]] || { echo "Move or rename the existing rebuilt/ folder first." >&2; exit 1; }
stage="$(/usr/bin/mktemp -d ./.webp-build.XXXXXXXX)"
cleanup() {
  [[ "$stage" == ./.webp-build.???????? && -d "$stage" && ! -L "$stage" ]] || return
  /usr/bin/find "$stage" -depth -delete
}
trap cleanup EXIT
/usr/bin/tar -xzf "$archive" -C "$stage"
(
  cd "$stage/libwebp-1.6.0"
  export MACOSX_DEPLOYMENT_TARGET=11.0 CC=clang CFLAGS="-O3 -arch arm64" LDFLAGS="-Wl,-headerpad_max_install_names"
  ./configure --prefix=/usr/local --disable-static --enable-shared \
    --disable-libwebpmux --disable-libwebpdemux --disable-gl --disable-sdl \
    --disable-png --disable-jpeg --disable-tiff --disable-gif
  make -j4 -C sharpyuv
  make -j4 -C src
)
mkdir "$stage/out"
cp -L "$stage/libwebp-1.6.0/sharpyuv/.libs/libsharpyuv.0.dylib" "$stage/out/"
cp -L "$stage/libwebp-1.6.0/src/.libs/libwebp.7.dylib" "$stage/out/"
(
  cd "$stage/out"
  old="$(otool -L libwebp.7.dylib | awk '/libsharpyuv[.]0[.]dylib/ {print $1}')"
  test -n "$old"
  install_name_tool -change "$old" @loader_path/libsharpyuv.0.dylib libwebp.7.dylib
  for lib in libsharpyuv.0.dylib libwebp.7.dylib; do
    install_name_tool -id "@rpath/$lib" "$lib"
    strip -S -x "$lib"
    codesign --force --sign - --timestamp=none "$lib"
    codesign --verify --strict "$lib"
  done
  otool -L libwebp.7.dylib | grep -F '@loader_path/libsharpyuv.0.dylib'
)
mv "$stage/out" rebuilt
echo 'Created rebuilt/libwebp.7.dylib and rebuilt/libsharpyuv.0.dylib'
