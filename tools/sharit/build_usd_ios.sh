#!/bin/zsh
# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later
#
# -=S=- (SHARiT_USD_PLAN.md, U5): builds Pixar's OpenUSD for the iPad (arm64) from a tagged
# release, the way Blender's own library build does it (build_files/build_environment/cmake/
# usd.cmake on WITH_APPLE_CROSSPLATFORM: its options, its patches in its order), against the
# other iOS libraries already built (TBB, OpenSubdiv, MaterialX, OpenVDB, OpenImageIO, Imath,
# Python). The result is a monolithic `libusd_ms.dylib`, its plugins, its headers and the `pxr`
# Python package, installed into OUT, laid out as lib/ios_arm64/usd and the python site-packages
# expect them. Nothing in the source tree or in DEPS is written.
#
#   build_usd_ios.sh <usd-vX.Y.tar.gz> <its MD5> <DEPS> <HOST_PYTHON> <WORK> <OUT>
#
#   DEPS         the iOS dependency install folder ("make deps" for iOS: .../deps_arm64/Release)
#   HOST_PYTHON  the Mac's Python of the same minor version as the app's (OpenUSD runs its
#                build scripts with it)
#   WORK         an empty folder for the build tree (removed after by the caller)
#   OUT          where it installs: OUT/usd and OUT/python/lib/pythonX.Y/site-packages/pxr
set -euo pipefail
# (The Mac's own CMake, as the bench builds use it.)
export PATH="$HOME/Developer/tools/bin:$PATH"

if [[ $# -ne 6 ]]; then
  sed -n '2,21p' "$0"
  exit 2
fi
ARCHIVE=$1 MD5=$2 DEPS=$3 HOST_PY=$4 WORK=$5 OUT=$6
HERE=${0:A:h}
TREE=${HERE:h:h}
PATCHES=$TREE/build_files/build_environment/patches
VERSION=$(basename "$ARCHIVE" | sed -E 's/^usd-v([0-9.]+)\.tar\.gz$/\1/')
NAMESPACE="pxrBlender_v${VERSION//./_}"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
PLATFORM=${SDK%/Developer/SDKs/*}
MIN=16.00
PY_SHORT=$("$HOST_PY" -c 'import sys; print("%d.%d" % sys.version_info[:2])')

echo "OpenUSD $VERSION for iOS arm64 (min $MIN), SDK $SDK, Python $PY_SHORT"

# The archive is the one pinned (versions.cmake), or nothing is built.
got=$(md5 -q "$ARCHIVE")
if [[ "$got" != "$MD5" ]]; then
  echo "MD5 mismatch: $got, wanted $MD5" >&2
  exit 1
fi
if [[ -e "$WORK" && -n "$(ls -A "$WORK")" ]]; then
  echo "$WORK is not empty" >&2
  exit 1
fi
for d in tbb opensubdiv materialx openvdb openimageio imath python; do
  [[ -d "$DEPS/$d" ]] || { echo "missing $DEPS/$d" >&2; exit 1; }
done
[[ -d "$DEPS/python/include/python$PY_SHORT" ]] ||
  { echo "the app's Python is not $PY_SHORT" >&2; exit 1; }

mkdir -p "$WORK/src" "$WORK/build" "$OUT"
tar -xzf "$ARCHIVE" -C "$WORK/src" --strip-components 1
SRC=$WORK/src

# Blender's patches, in usd.cmake's order (the iOS base patch first).
for p in usd_ios usd_core_profile usd_ctor usd_noboost usd_no_vulkan_sdk; do
  patch -p 1 -d "$SRC" < "$PATCHES/$p.diff"
done
rm -f "$SRC/pxr/imaging/hgiVulkan/vk_mem_alloc.h"
for p in usd_storm_vulkan usd_vulkan_headless_3931; do
  patch -p 1 -d "$SRC" < "$PATCHES/$p.diff"
done

C_RELEASE="-O2 -DNDEBUG -isysroot $SDK -miphoneos-version-min=$MIN -Wno-declaration-after-statement -arch arm64"
CXX_RELEASE="-O2 -DNDEBUG -isysroot $SDK -miphoneos-version-min=$MIN -std=c++20 -stdlib=libc++ -arch arm64"
MTLX_INC="-I $DEPS/materialx/include/"

cmake -S "$SRC" -B "$WORK/build" -Wno-dev \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$OUT/usd" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT="$SDK" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN \
  -DCMAKE_IPHONEOS_DEPLOYMENT_TARGET=$MIN \
  -DCMAKE_C_FLAGS=" -miphoneos-version-min=$MIN $MTLX_INC" \
  -DCMAKE_CXX_FLAGS=" -miphoneos-version-min=$MIN $MTLX_INC" \
  -DCMAKE_C_FLAGS_RELEASE="$C_RELEASE" \
  -DCMAKE_CXX_FLAGS_RELEASE="$CXX_RELEASE" \
  -DCMAKE_CXX_STANDARD_LIBRARIES=" -L $DEPS/materialx/lib" \
  -DCMAKE_SHARED_LINKER_FLAGS="-Xlinker -undefined -Xlinker dynamic_lookup" \
  -DCMAKE_CXX_STANDARD=20 \
  -DCMAKE_SIZEOF_VOID_P=8 \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_IOS_INSTALL_COMBINED=YES \
  -DCMAKE_XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH=NO \
  -DWITH_APPLE_CROSSPLATFORM=YES \
  -DCMAKE_APPLE_CROSSPLATFORM_SDK_ROOT="$PLATFORM" \
  -DCMAKE_FIND_ROOT_PATH="$PLATFORM/Developer" \
  -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY= \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE= \
  -DCMAKE_FIND_FRAMEWORK=FIRST \
  -DCMAKE_FIND_LIBRARY_SUFFIXES=.dylib \
  -DCMAKE_SYSTEM_FRAMEWORK_PATH="$PLATFORM/System/Library/Frameworks" \
  -DCMAKE_DEBUG_POSTFIX=_d \
  -DBUILD_SHARED_LIBS=ON \
  -DOPENSUBDIV_ROOT_DIR="$DEPS/opensubdiv" \
  -DOpenImageIO_ROOT="$DEPS/openimageio" \
  -DMaterialX_ROOT="$DEPS/materialx" \
  -DOPENEXR_LIBRARIES="$DEPS/imath/lib/libImath.dylib" \
  -DOPENEXR_INCLUDE_DIR="$DEPS/imath/include" \
  -DImath_DIR="$DEPS/imath/lib/cmake/Imath" \
  -DOPENVDB_LOCATION="$DEPS/openvdb" \
  -DPXR_SET_INTERNAL_NAMESPACE="$NAMESPACE" \
  -DPXR_ENABLE_PYTHON_SUPPORT=ON \
  -DPXR_USE_PYTHON_3=ON \
  -DPXR_BUILD_IMAGING=ON \
  -DPXR_BUILD_TESTS=OFF \
  -DPXR_BUILD_EXAMPLES=OFF \
  -DPXR_BUILD_TUTORIALS=OFF \
  -DPXR_BUILD_USDVIEW=OFF \
  -DPXR_ENABLE_HDF5_SUPPORT=OFF \
  -DPXR_ENABLE_MATERIALX_SUPPORT=ON \
  -DPXR_ENABLE_OPENVDB_SUPPORT=ON \
  -DPXR_BUILD_MONOLITHIC=ON \
  -DPXR_ENABLE_OSL_SUPPORT=OFF \
  -DPXR_ENABLE_GL_SUPPORT=OFF \
  -DPXR_ENABLE_METAL_SUPPORT=OFF \
  -DPXR_BUILD_APPLE_FRAMEWORK=OFF \
  -DPXR_BUILD_OPENIMAGEIO_PLUGIN=ON \
  -DPXR_BUILD_OPENCOLORIO_PLUGIN=OFF \
  -DPXR_ENABLE_PTEX_SUPPORT=OFF \
  -DPXR_BUILD_USD_TOOLS=OFF \
  -DPYTHON_EXECUTABLE="$HOST_PY" \
  -DPython3_EXECUTABLE="$HOST_PY" \
  -DPython3_ROOT_DIR="$DEPS/python/" \
  -DPYTHON_INCLUDE_DIR="$DEPS/python/include/python$PY_SHORT/" \
  -DPYTHON_LIBRARY="$DEPS/tbb/lib/libtbb.dylib" \
  -DTBB_DIR="$DEPS/tbb/lib/cmake/TBB" \
  -DTBB_INCLUDE_DIRS="$DEPS/tbb/include" \
  -DTBB_LIBRARIES="$DEPS/tbb/lib/libtbb.dylib" \
  -DTBB_LIBRARIES_DEBUG="$DEPS/tbb/lib/libtbb.dylib" \
  -DTBB_LIBRARIES_RELEASE="$DEPS/tbb/lib/libtbb.dylib"

cmake --build "$WORK/build" --config Release -j "$(sysctl -n hw.perflevel0.physicalcpu)"
cmake --install "$WORK/build" --config Release

echo "OpenUSD $VERSION installed in $OUT/usd"

# Blender's harvest (harvest.cmake and usd.cmake's harvest lines), into OUT/harvest laid out as
# lib/ios_arm64: headers, the library (its rpath @loader_path, version numbers taken out of its
# name and of what it links, as macOS notarization needs), lib/usd and plugin, and the `pxr`
# package beside the app's Python, its modules' rpath back to the library folder. Then stripped.
H=$OUT/harvest
SET_RPATH=$TREE/build_files/build_environment/utils/set_rpath.py
EXCLUDE=(--exclude pkgconfig --exclude cmake --exclude __pycache__ --exclude tests --exclude 'meson*')
mkdir -p "$H/usd/include" "$H/usd/lib" "$H/usd/plugin"
rsync -a "${EXCLUDE[@]}" --include '*/' --include '*.h' --include '*.hpp' --exclude '*' \
  "$OUT/usd/include/" "$H/usd/include/"
cp -P "$OUT/usd/lib/"libusd_ms*.dylib "$H/usd/lib/"
for f in "$H/usd/lib/"libusd_ms*.dylib; do
  "$HOST_PY" "$SET_RPATH" @loader_path "$f"
done
rsync -a "${EXCLUDE[@]}" "$OUT/usd/lib/usd" "$H/usd/lib/"
rsync -a "${EXCLUDE[@]}" "$OUT/usd/plugin/" "$H/usd/plugin/"
PXR=python/lib/python$PY_SHORT/site-packages/pxr
mkdir -p "$H/${PXR:h}"
rsync -a "${EXCLUDE[@]}" "$OUT/usd/lib/python$PY_SHORT/site-packages/pxr" "$H/${PXR:h}/"
find "$H/$PXR" -name '*.so*' | while read -r f; do
  if [[ -L "$f" ]]; then
    rm -f "$f"
    continue
  fi
  rel=${f:h}
  rel=${rel#$H/}
  ups=$(( $(echo "$rel" | tr -cd '/' | wc -c) + 2 ))
  "$HOST_PY" "$SET_RPATH" "@loader_path/$(printf '../%.0s' $(seq $ups))lib" "$f"
done
"$HOST_PY" "$TREE/build_files/build_environment/utils/strip_libraries.py" "$H" > /dev/null
echo "harvested in $H"
otool -l "$H/usd/lib/libusd_ms.dylib" | grep -A4 LC_BUILD_VERSION | grep -E "platform|minos"
