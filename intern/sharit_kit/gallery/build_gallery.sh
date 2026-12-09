#!/bin/zsh
# SPDX-FileCopyrightText: 2026 SHARiT
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Builds the control kit gallery for the Simulator (no signing) and, optionally, installs and
# launches it on a booted Simulator. It does not touch Blender's build or the build lock.
#
# Usage: zsh build_gallery.sh [--run <simulator udid>]
set -euo pipefail
HERE=${0:A:h}
KIT=${HERE:h}
SRC_ROOT=${KIT:h:h}
OUT=${SHARIT_KIT_BUILD:-/private/tmp/claude-501/kit_gallery_build}
APP=$OUT/SHARiTKit.app
SDK=iphonesimulator
TARGET=arm64-apple-ios26.0-simulator
mkdir -p $OUT/obj $APP

FLAGS=(-fobjc-arc -target $TARGET -isysroot $(xcrun --sdk $SDK --show-sdk-path)
       -I$KIT -Wall -Wextra -Wno-unused-parameter -O1 -g)
objs=()
for f in $KIT/*.m $HERE/*.m $HERE/*.mm; do
  [[ -e $f ]] || continue
  o=$OUT/obj/${f:t:r}.o
  if [[ ! -e $o || $f -nt $o || -n $(find $KIT -maxdepth 1 -name '*.h' -newer $o) ]]; then
    if [[ $f == *.mm ]]; then
      xcrun -sdk $SDK clang++ -std=c++17 $FLAGS -c $f -o $o
    else
      xcrun -sdk $SDK clang -std=gnu11 $FLAGS -c $f -o $o
    fi
  fi
  objs+=$o
done
xcrun -sdk $SDK clang++ -target $TARGET -isysroot $(xcrun --sdk $SDK --show-sdk-path) -fobjc-arc \
  $objs -o $APP/SHARiTKit \
  -framework Foundation -framework CoreGraphics -framework CoreText -framework UIKit -framework Metal -framework MetalKit -framework QuartzCore \
  -framework CoreImage -framework GameController -framework UniformTypeIdentifiers

# Rebuild the icon catalog when a source changed since the last one.
if [[ ! -e $APP/Assets.car || -n $(find $KIT -name '*.m*' -newer $APP/Assets.car) ]]; then
  python3 -I $HERE/make_assets.py $SRC_ROOT/release/datafiles/icons_svg $OUT/Icons.xcassets $KIT
  xcrun actool $OUT/Icons.xcassets --compile $APP --platform $SDK --minimum-deployment-target 26.0 \
    --target-device ipad --output-partial-info-plist $OUT/assets.plist > $OUT/actool.log
fi
cp $HERE/Info.plist $APP/Info.plist
codesign -f -s - $APP > /dev/null 2>&1
echo "built $APP"

if [[ ${1:-} == --run ]]; then
  UDID=$2
  xcrun simctl install $UDID $APP
  xcrun simctl launch $UDID com.y5n465vuqg.sharitkit
fi
