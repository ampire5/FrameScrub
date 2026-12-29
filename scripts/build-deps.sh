#!/usr/bin/env bash
# The recipe of FrameScrub's own FFmpeg: FFmpeg and dav1d, static, for $DEPS_ARCH (arm64 or x86_64; the Mac's
# own architecture unless set), built from source into .deps/<arch> (or $FRAMESCRUB_DEPS). The app links it in and needs
# no Homebrew at run time: Homebrew builds no Intel bottles any more, and its FFmpeg upgrades used to break the
# dynamic link. Decoders, demuxers, muxers and playback audio filters: FrameScrub encodes nothing, its clips are stream copies. Builds on
# either Mac, natively or as a cross build.
# Builds every time: scripts/deps.sh, which the build scripts call, downloads the prebuilt result of this exact
# recipe instead, and runs this only when there is none. A change here is a new recipe (a new prebuilt archive).
# The `# renovate:` lines let Renovate (renovate.json on main) propose version updates.
# Needs: brew install meson ninja pkgconf (and nasm for x86_64)
set -euo pipefail
cd "$(dirname "$0")/.."
# Pin the development branch by commit so the prebuilt archive still identifies an exact build.
ffmpeg_revision=d65878e7c9faa64797dcbed7d0a9ba478ac559fe
ffmpeg_version=master-${ffmpeg_revision:0:12}
# renovate: datasource=github-tags depName=videolan/dav1d
dav1d_version=1.6.0
min=26.0
arch=${DEPS_ARCH:-$(uname -m)}
case $arch in
    arm64) cpu_family=aarch64 ;;
    x86_64) cpu_family=x86_64 ;;
    *) echo "error: DEPS_ARCH is $arch, not arm64 or x86_64" >&2; exit 1 ;;
esac
xcrun metal --version >/dev/null || { echo "Install Xcode Metal Toolchain (xcodebuild -downloadComponent MetalToolchain)" >&2; exit 1; }
prefix=${FRAMESCRUB_DEPS:-$PWD/.deps/$arch}
rm -rf "$prefix"
src=$prefix/src
mkdir -p "$src"
jobs=${DEPS_JOBS:-$(( ( $(sysctl -n hw.physicalcpu) + 1 ) / 2 ))}
# Only this prefix: Homebrew's libraries must not leak into the static link.
export PKG_CONFIG_LIBDIR=$prefix/lib/pkgconfig
unset PKG_CONFIG_PATH
export MACOSX_DEPLOYMENT_TARGET=$min

git -c advice.detachedHead=false clone -q --depth 1 -b "$dav1d_version" https://github.com/videolan/dav1d "$src/dav1d"
git init -q "$src/ffmpeg"
git -C "$src/ffmpeg" fetch -q --depth 1 https://github.com/FFmpeg/FFmpeg.git "$ffmpeg_revision"
git -C "$src/ffmpeg" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
git -C "$src/ffmpeg" apply "$PWD"/third_party/ffmpeg/*.patch
# Expose the pinned snapshot through av_version_info().
echo "$ffmpeg_version" >"$src/ffmpeg/FF_VERSION"

# A cross file even for the Mac's own architecture: Meson otherwise takes the CPU from its Python, which may differ.
cat >"$src/$arch.meson" <<EOF
[binaries]
c = ['clang', '-arch', '$arch']
ar = 'ar'
strip = 'strip'
pkg-config = 'pkg-config'
nasm = 'nasm'

[built-in options]
c_args = ['-mmacosx-version-min=$min']
c_link_args = ['-mmacosx-version-min=$min']

[host_machine]
system = 'darwin'
cpu_family = '$cpu_family'
cpu = '$arch'
endian = 'little'
EOF
meson setup "$src/dav1d/build" "$src/dav1d" --cross-file "$src/$arch.meson" --prefix "$prefix" --libdir lib \
    --buildtype release --default-library static -Denable_tools=false -Denable_tests=false >/dev/null
ninja -j "$jobs" -C "$src/dav1d/build" install >/dev/null

(
    cd "$src/ffmpeg"
    ./configure --prefix="$prefix" --arch="$cpu_family" --target-os=darwin --enable-cross-compile --cc="clang -arch $arch" \
        --extra-cflags="-mmacosx-version-min=$min" --extra-ldflags="-mmacosx-version-min=$min" \
        --pkg-config=pkg-config --pkg-config-flags=--static --enable-static --disable-shared \
        --disable-autodetect --enable-metal --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib --enable-iconv \
        --enable-libdav1d --disable-programs --disable-doc --disable-avdevice \
        --disable-filters --enable-filter=abuffer,abuffersink,aformat,aresample,dynaudnorm,buffer,buffersink,yadif_videotoolbox,bwdif_videotoolbox,bwdecomb_videotoolbox \
        --enable-network --enable-securetransport \
        --disable-encoders >/dev/null
    make -j"$jobs" >/dev/null
    make install >/dev/null
)

# SwiftPM reads only `Libs`: each .pc gets its whole static link line there (pkg-config --static), keeping the flags
# SwiftPM allows (-L, -l, -framework), plus libiconv, which FFmpeg's subtitle and MPEG-TS text use but does not list.
pcdir=$prefix/lib/pkgconfig
for pc in "$pcdir"/*.pc; do
    name=$(basename "$pc" .pc)
    libs=$( (pkg-config --static --libs "$name"; echo -liconv) | tr ' ' '\n' | awk '
        framework { print "-framework " $0; framework = 0; next }
        $0 == "-framework" { framework = 1; next }
        /^-[lL]/ { print }' | awk '!seen[$0]++' | tr '\n' ' ')
    awk -v libs="$libs" '/^Libs:/ { print "Libs: " libs; next } /^(Libs|Requires)\.private:/ { next } { print }' \
        "$pc" >"$pc.flat"
done
for pc in "$pcdir"/*.pc; do mv "$pc.flat" "$pc"; done

[[ $(lipo -archs "$prefix/lib/libavcodec.a") == "$arch" ]] \
    || { echo "error: libavcodec.a is not $arch only: $(lipo -archs "$prefix/lib/libavcodec.a")" >&2; exit 1; }
symbols=$(nm -gU "$prefix/lib/libavfilter.a")
for filter in yadif bwdif bwdecomb; do
    [[ "$symbols" == *"_ff_vf_${filter}_videotoolbox"* ]] || { echo "error: missing $filter Metal filter" >&2; exit 1; }
done
symbols=$(nm -gU "$prefix/lib/libavformat.a")
for protocol in http https; do
    [[ "$symbols" == *"_ff_${protocol}_protocol"* ]] \
        || { echo "error: missing FFmpeg $protocol protocol" >&2; exit 1; }
done
rm -rf "$src"
echo "FFmpeg $ffmpeg_version, dav1d $dav1d_version ($arch, macOS $min) installed in $prefix"
