#!/usr/bin/env bash
# builds libmpv with everything it needs inside. usage: ./build.sh linux|macos|windows
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TARGET="${1:?usage: ./build.sh linux|macos|windows}"
WORK="${WORK:-$ROOT/work}"
SRC="$WORK/src"
OUT="$WORK/build-$TARGET"
PREFIX="$WORK/prefix-$TARGET"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu)}"
MOLTENVK_VERSION=1.4.2
MOLTENVK_SHA256=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e

case "$TARGET" in
  linux) ARCH="$(uname -m)" ;;
  macos) ARCH=arm64; export MACOSX_DEPLOYMENT_TARGET=12.0 ;;
  windows) ARCH=x86_64 ;;
  *) echo "unknown target: $TARGET"; exit 1 ;;
esac
CROSS=x86_64-w64-mingw32

mkdir -p "$SRC" "$OUT/licenses" "$PREFIX/lib/pkgconfig" "$PREFIX/include" "$WORK/bin"
export CFLAGS="-O2 -ffunction-sections -fdata-sections -I$PREFIX/include"
export CXXFLAGS="$CFLAGS"
export LDFLAGS="-L$PREFIX/lib"

# the libraries are static, so whatever they need has to be linked as well
cat > "$WORK/bin/pkg-config-static" <<'SH'
#!/bin/sh
exec pkg-config --static "$@"
SH
chmod +x "$WORK/bin/pkg-config-static"
export PKG_CONFIG="$WORK/bin/pkg-config-static"
if [ "$TARGET" = linux ]; then
  export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig"
else
  # nothing of the machine that builds may end up in the library
  export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig"
fi

MESON=(--prefix "$PREFIX" --libdir lib --buildtype release --default-library static --wrap-mode nofallback)
CMAKE=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_PREFIX_PATH="$PREFIX" -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON)
if [ "$TARGET" = windows ]; then
  cat > "$WORK/windows.ini" <<INI
[binaries]
c = '$CROSS-gcc-posix'
cpp = '$CROSS-g++-posix'
ar = '$CROSS-gcc-ar-posix'
nm = '$CROSS-gcc-nm-posix'
strip = '$CROSS-strip'
windres = '$CROSS-windres'
dlltool = '$CROSS-dlltool'
pkg-config = '$PKG_CONFIG'
[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
INI
  MESON+=(--cross-file "$WORK/windows.ini")
  CMAKE+=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER="$CROSS-gcc-posix"
    -DCMAKE_CXX_COMPILER="$CROSS-g++-posix" -DCMAKE_RC_COMPILER="$CROSS-windres")
fi

# another compiler starts from scratch
if [ "$TARGET" = macos ]; then TOOLS="$(cc --version)"
else TOOLS="$(cat "$ROOT/docker/$TARGET.Dockerfile"; [ "$TARGET" = linux ] && gcc --version || "$CROSS-gcc-posix" --version)"; fi

# what has to be built before a library, and makes it outdated when it changes
dependencies() {
  case "$1" in
    freetype) echo zlib ;;
    harfbuzz) echo freetype ;;
    libass) echo freetype fribidi harfbuzz ;;
    libva) echo libdrm ;;
    vulkan-loader) echo vulkan-headers ;;
    libplacebo) echo lcms2 shaderc spirv-cross libdovi vulkan-headers vulkan-loader moltenvk ;;
    ffmpeg) echo zlib dav1d openssl libdrm libva nv-codec-headers ;;
    mpv) echo libass zimg display-info libplacebo ffmpeg ;;
  esac
}

# changes with everything that has an influence on a library
fingerprint() {
  { grep "^$1 " "$ROOT/sources.txt"; cat "$ROOT/patches/$1"-*.patch 2>/dev/null || true
    declare -f "build_${1//-/_}" meson_build cmake_build
    echo "$TOOLS $CFLAGS $LDFLAGS ${MESON[*]} ${CMAKE[*]}"
    for library in $(dependencies "$1"); do cat "$OUT/$library.done" 2>/dev/null || true; done; } | cksum
}

# downloads a library in the exact version of sources.txt, and applies our patches to it
fetch() {
  local name="$1" url commit dir="$SRC/$1"
  read -r url commit < <(awk -v name="$name" '$1 == name { print $2, $3 }' "$ROOT/sources.txt")
  rm -rf "$dir"
  git init -q "$dir"
  git -C "$dir" fetch -q --depth 1 "$url" "$commit"
  git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
  for patch in "$ROOT/patches/$name"-*.patch; do
    if [ -f "$patch" ]; then git -C "$dir" apply "$patch"; fi
  done
}

keep_licenses() {
  find "$2" -maxdepth 1 -type f \( -iname 'license*' -o -iname 'copying*' -o -iname 'copyright*' \) \
    | while read -r file; do cp "$file" "$OUT/licenses/$1-$(basename "$file")"; done
}

# builds a library unless that already happened. only what it installs is kept, so $WORK stays
# small enough to be cached
build() {
  local name="$1"
  [ "$(cat "$OUT/$name.done" 2>/dev/null)" = "$(fingerprint "$name")" ] && return
  echo "== $name"
  fetch "$name"
  rm -rf "${OUT:?}/$name"
  mkdir -p "$OUT/$name"
  (cd "$OUT/$name" && "build_${name//-/_}" "$SRC/$name")
  keep_licenses "$name" "$SRC/$name"
  fingerprint "$name" > "$OUT/$name.done"
  rm -rf "${OUT:?}/$name" "${SRC:?}/$name"
}

meson_build() {
  local src="$1"; shift
  meson setup . "$src" "${MESON[@]}" "$@"
  ninja -j "$JOBS"
  meson install --quiet
}

cmake_build() {
  local src="$1"; shift
  cmake "$src" "${CMAKE[@]}" "$@"
  ninja -j "$JOBS" install
}

build_zlib() {
  cmake_build "$1" -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_TESTING=OFF
  # cmake names it differently on windows
  [ -f "$PREFIX/lib/libz.a" ] || cp "$PREFIX"/lib/libz*.a "$PREFIX/lib/libz.a"
}
build_freetype() {
  meson_build "$1" -Dzlib=system -Dpng=disabled -Dbzip2=disabled -Dbrotli=disabled -Dharfbuzz=disabled
}
build_fribidi() { meson_build "$1" -Ddocs=false -Dtests=false -Dbin=false; }
build_harfbuzz() {
  meson_build "$1" -Dauto_features=disabled -Dfreetype=enabled -Dtests=disabled -Dutilities=disabled \
    -Dsubset=disabled -Draster=disabled -Dvector=disabled -Dgpu=disabled
}
build_libass() {
  local fonts=(-Dfontconfig=disabled)
  [ "$TARGET" = linux ] && fonts=(-Dfontconfig=enabled)
  [ "$TARGET" = macos ] && fonts+=(-Dcoretext=enabled)
  [ "$TARGET" = windows ] && fonts+=(-Ddirectwrite=enabled)
  meson_build "$1" -Dauto_features=disabled -Dasm=enabled "${fonts[@]}"
}
build_dav1d() { meson_build "$1" -Denable_tools=false -Denable_tests=false; }
build_lcms2() { meson_build "$1" -Dauto_features=disabled -Dutils=false -Dtests=disabled; }
build_zimg() {
  git -C "$1" submodule update -q --init --depth 1
  (cd "$1" && ./autogen.sh)
  "$1/configure" --prefix="$PREFIX" --disable-shared --enable-static --with-pic
  make -j "$JOBS" install
}
build_openssl() {
  "$1/Configure" --prefix="$PREFIX" --libdir=lib --openssldir=/etc/ssl no-shared no-tests no-docs \
    no-apps no-legacy no-engine no-module no-comp
  make -j "$JOBS" build_libs
  make install_dev
}
build_libdrm() {
  meson_build "$1" -Dauto_features=disabled -Dtests=false -Dudev=false
}
build_display_info() { meson_build "$1"; }
build_libva() {
  # every distribution keeps its drivers somewhere else
  local multiarch="/usr/lib/$ARCH-linux-gnu/dri"
  sed -i 's/shared_library(/library(/' "$1/va/meson.build"
  meson_build "$1" -Dwith_x11=no -Dwith_glx=no -Dwith_wayland=no -Denable_docs=false \
    -Ddriverdir="$multiarch:/usr/lib64/dri-nonfree:/usr/lib64/dri-freeworld:/usr/lib64/dri:/usr/lib/dri"
}
build_nv_codec_headers() { make -C "$1" PREFIX="$PREFIX" install; }
build_vulkan_headers() { cmake_build "$1"; }
build_vulkan_loader() {
  cmake_build "$1" -DBUILD_SHARED_LIBS=ON -DBUILD_TESTS=OFF -DBUILD_WSI_DIRECTFB_SUPPORT=OFF \
    -DCMAKE_INSTALL_SYSCONFDIR=/etc -DCMAKE_INSTALL_DATADIR=/usr/share -DSYSCONFDIR=/etc
}
build_shaderc() {
  (cd "$1" && python3 utils/git-sync-deps >/dev/null)
  cmake "$1" "${CMAKE[@]}" -DSHADERC_SKIP_TESTS=ON -DSHADERC_SKIP_EXAMPLES=ON \
    -DSHADERC_SKIP_COPYRIGHT_CHECK=ON -DSPIRV_SKIP_EXECUTABLES=ON -DENABLE_GLSLANG_BINARIES=OFF
  # installing it would also build a shared library and a program
  ninja -j "$JOBS" libshaderc/libshaderc_combined.a
  cp libshaderc/libshaderc_combined.a "$PREFIX/lib/"
  cp -R "$1/libshaderc/include/shaderc" "$PREFIX/include/"
  local cxx=-lstdc++
  [ "$TARGET" = macos ] && cxx=-lc++
  cat > "$PREFIX/lib/pkgconfig/shaderc.pc" <<PC
Name: shaderc
Description: shaderc, linked statically
Version: $(awk '$1 == "shaderc" { print $4 }' "$ROOT/sources.txt")
Libs: -L$PREFIX/lib -lshaderc_combined $cxx
Cflags: -I$PREFIX/include
PC
}
build_spirv_cross() {
  cmake_build "$1" -DSPIRV_CROSS_SHARED=OFF -DSPIRV_CROSS_STATIC=ON -DSPIRV_CROSS_CLI=OFF \
    -DSPIRV_CROSS_ENABLE_TESTS=OFF
  # mpv and libplacebo only look for the shared one
  cat > "$PREFIX/lib/pkgconfig/spirv-cross-c-shared.pc" <<PC
Name: spirv-cross-c-shared
Description: SPIRV-Cross, linked statically
Version: 0.70.0
Libs: -L$PREFIX/lib -lspirv-cross-c -lspirv-cross-hlsl -lspirv-cross-msl -lspirv-cross-cpp -lspirv-cross-reflect -lspirv-cross-glsl -lspirv-cross-util -lspirv-cross-core -lstdc++
Cflags: -I$PREFIX/include/spirv_cross
PC
}
build_libdovi() {
  local target=()
  [ "$TARGET" = windows ] && target=(--target x86_64-pc-windows-gnu)
  # macos 27 refuses to load the plugins of a build that xcode's strip went over. the paths of
  # whoever builds this don't belong into the library
  CARGO_PROFILE_RELEASE_STRIP=none RUSTFLAGS="--remap-path-prefix=$HOME=/build" CARGO_TARGET_DIR="$PWD" cargo cinstall --manifest-path "$1/dolby_vision/Cargo.toml" --release \
    --library-type staticlib --prefix "$PREFIX" --libdir "$PREFIX/lib" ${target[@]+"${target[@]}"}
}
build_libplacebo() {
  git -C "$1" submodule update -q --init --depth 1 3rdparty/glad 3rdparty/jinja 3rdparty/markupsafe \
    3rdparty/fast_float 3rdparty/Vulkan-Headers
  local gpu=(-Dvulkan=enabled -Dvk-proc-addr=enabled)
  [ "$TARGET" = windows ] && gpu=(-Dd3d11=enabled)
  [ "$TARGET" = linux ] && gpu+=(-Dopengl=enabled)
  meson_build "$1" -Dauto_features=disabled -Ddemos=false -Dshaderc=enabled -Dlcms=enabled \
    -Ddovi=enabled -Dlibdovi=enabled "${gpu[@]}"
}

# every decoder and demuxer, but nothing that writes files except what mpv itself needs
build_ffmpeg() {
  local options=(
    --prefix="$PREFIX" --pkg-config="$PKG_CONFIG" --enable-static --disable-shared --enable-pic
    --disable-autodetect --disable-programs --disable-doc --disable-debug --disable-avdevice
    --disable-encoders --enable-encoder=ac3,png,mjpeg --disable-muxers --enable-muxer=spdif
    --disable-filters --enable-filter=scale,format,aformat,aresample,anull,null,bwdif,yadif,hwdownload,hwupload,hwmap
    --enable-zlib --enable-libdav1d
    --extra-cflags="$CFLAGS" --extra-ldflags="$LDFLAGS"
  )
  case "$TARGET" in
    linux) options+=(--enable-openssl --enable-iconv --enable-libdrm --enable-vaapi --enable-ffnvcodec
      --enable-cuvid --enable-nvdec --enable-filter=scale_vaapi,deinterlace_vaapi) ;;
    macos) options+=(--enable-videotoolbox --enable-securetransport --enable-iconv --cc=clang) ;;
    windows) options+=(--enable-d3d11va --enable-dxva2 --enable-schannel --enable-w32threads
      --enable-cross-compile --cross-prefix="$CROSS-" --cc="$CROSS-gcc-posix" --cxx="$CROSS-g++-posix"
      --target-os=mingw32 --arch=x86_64) ;;
  esac
  CFLAGS='' LDFLAGS='' "$1/configure" "${options[@]}" || { tail -40 ffbuild/config.log; exit 1; }
  make -j "$JOBS" install
}

build_mpv() {
  local options=(-Dauto_features=disabled -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dbuild-date=false
    -Dlua=disabled -Dlcms2=enabled -Dzlib=enabled -Dvector=enabled --default-library shared -Db_lundef=true)
  local link
  case "$TARGET" in
    linux)
      options+=(-Dgl=enabled -Dplain-gl=enabled -Dvulkan=enabled -Ddrm=enabled -Dvaapi=enabled
        -Dvaapi-drm=enabled -Dcuda-hwaccel=enabled -Dcuda-interop=enabled -Dalsa=enabled -Dpulse=enabled
        -Dzimg=enabled -Diconv=enabled)
      link="-Wl,--gc-sections,--as-needed,--exclude-libs,ALL,-Bsymbolic -static-libgcc" ;;
    macos)
      echo '_mpv_*' > exports.txt
      options+=(-Dgl=disabled -Dvulkan=enabled -Dcoreaudio=enabled -Dvideotoolbox-pl=enabled
        -Diconv=enabled)
      link="-Wl,-dead_strip -Wl,-exported_symbols_list,$PWD/exports.txt" ;;
    windows)
      options+=(-Dgl=disabled -Dd3d11=enabled -Dshaderc=enabled -Dspirv-cross=enabled -Dd3d-hwaccel=enabled
        -Dwasapi=enabled -Dwin32-threads=enabled)
      link="-Wl,--gc-sections,--exclude-libs,ALL -static" ;;
  esac
  LDFLAGS="$LDFLAGS $link" meson setup . "$1" "${MESON[@]}" "${options[@]}"
  ninja -j "$JOBS"
  meson install --quiet
}

# there is no loader on macos, libmpv contains the driver itself
install_moltenvk() {
  [ "$(cat "$OUT/moltenvk.done" 2>/dev/null)" = "$MOLTENVK_SHA256" ] && return
  local tar="$SRC/moltenvk-$MOLTENVK_VERSION.tar"
  curl -fsSL -o "$tar" \
    "https://github.com/KhronosGroup/MoltenVK/releases/download/v$MOLTENVK_VERSION/MoltenVK-macos.tar"
  echo "$MOLTENVK_SHA256  $tar" | shasum -a 256 -c -
  tar -xf "$tar" -C "$OUT"
  keep_licenses moltenvk "$OUT/MoltenVK"
  lipo "$OUT/MoltenVK/MoltenVK/static/MoltenVK.xcframework/macos-arm64_x86_64/libMoltenVK.a" \
    -thin arm64 -output "$PREFIX/lib/libMoltenVK.a"
  cat > "$PREFIX/lib/pkgconfig/vulkan.pc" <<PC
Name: vulkan
Description: MoltenVK, linked statically
Version: 1.4.370
Libs: -L$PREFIX/lib -lMoltenVK -framework Metal -framework Foundation -framework QuartzCore -framework IOSurface -framework IOKit -framework CoreGraphics -framework AppKit -lc++
Cflags: -I$PREFIX/include
PC
  echo "$MOLTENVK_SHA256" > "$OUT/moltenvk.done"
  rm -rf "$tar" "$OUT/MoltenVK"
}

package() {
  local version name dir
  version="$(awk '$1 == "mpv" { print $4 }' "$ROOT/sources.txt")"
  name="libmpv-$version-$TARGET-$ARCH"
  dir="$WORK/$name"
  rm -rf "$dir"
  mkdir -p "$dir/include" "$dir/licenses" "$ROOT/dist"
  cp -R "$PREFIX/include/mpv" "$dir/include/"
  case "$TARGET" in
    linux)
      cp -L "$PREFIX/lib/libmpv.so.2" "$PREFIX/lib/libvulkan.so.1" "$dir/"
      strip --strip-unneeded "$dir"/*.so.* ;;
    macos)
      cp -L "$PREFIX/lib/libmpv.2.dylib" "$dir/"
      lipo "$dir/libmpv.2.dylib" -verify_arch "$ARCH"
      strip -x "$dir/libmpv.2.dylib"
      install_name_tool -id @rpath/libmpv.2.dylib "$dir/libmpv.2.dylib"
      codesign --force --sign - "$dir/libmpv.2.dylib"
      # a stripped library can turn out to be broken
      python3 -c 'import ctypes, sys; ctypes.CDLL(sys.argv[1]).mpv_client_api_version' "$dir/libmpv.2.dylib" ;;
    windows)
      cp "$PREFIX/bin/libmpv-2.dll" "$dir/"
      cp "$PREFIX/lib/libmpv.dll.a" "$dir/mpv.lib"
      "$CROSS-strip" --strip-unneeded "$dir/libmpv-2.dll"
      # these come with the compiler and not with windows
      if "$CROSS-objdump" -p "$dir/libmpv-2.dll" | grep "DLL Name: lib"; then exit 1; fi ;;
  esac
  cp "$ROOT/sources.txt" "$dir/"
  cp "$OUT"/licenses/* "$dir/licenses/"
  tar -C "$WORK" -czf "$ROOT/dist/$name.tar.gz" "$name"
  (cd "$ROOT/dist" && { sha256sum "$name.tar.gz" 2>/dev/null || shasum -a 256 "$name.tar.gz"; } > "$name.tar.gz.sha256")
  ls -l "$dir" "$ROOT/dist"
}

LIBRARIES=(freetype fribidi harfbuzz libass dav1d lcms2 shaderc)
case "$TARGET" in
  linux)
    # found before the shared one, so older systems don't need a newer c++ library
    ln -sf "$(g++ -print-file-name=libstdc++.a)" "$PREFIX/lib/libstdc++.a"
    LIBRARIES=(zlib "${LIBRARIES[@]}" zimg openssl libdrm display-info libva nv-codec-headers
      vulkan-headers vulkan-loader) ;;
  macos) LIBRARIES+=(vulkan-headers) ;;
  windows) LIBRARIES=(zlib "${LIBRARIES[@]}" spirv-cross) ;;
esac
if [ "$TARGET" = macos ]; then
  install_moltenvk
  printf 'Name: zlib\nDescription: of macos\nVersion: 1.2.12\nLibs: -lz\n' > "$PREFIX/lib/pkgconfig/zlib.pc"
fi
for library in "${LIBRARIES[@]}" libdovi libplacebo ffmpeg mpv; do
  build "$library"
done
package
