#!/bin/bash
set -euo pipefail

ios_dir="$(cd "$(dirname "$0")/.." && pwd)"
work="$ios_dir/.cubism"
sdk="$work/CubismSdkForNative-5-r.5"
mkdir -p "$work"
if [[ $# -gt 0 ]]; then
    unzip -q -n "$1" -d "$work"
fi
if [[ ! -f "$sdk/Core/include/Live2DCubismCore.h" ]]; then
    echo "Pass the official CubismSdkForNative-5-r.5.zip to this script." >&2
    exit 1
fi

build_arch() {
    local platform="$1" arch="$2" core_platform="$3" shaders="$4"
    local build="$work/build-$platform-$arch"
    cmake -S "$ios_dir/CubismBuild" -B "$build" \
        -D CMAKE_SYSTEM_NAME=iOS -D CMAKE_OSX_SYSROOT="$platform" \
        -D CMAKE_OSX_ARCHITECTURES="$arch" -D CMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -D CMAKE_BUILD_TYPE=Release -D CUBISM_SDK="$sdk" \
        -D PLATFORM_NAME="$platform" -D HE_BUILD_SHADERS="$shaders"
    cmake --build "$build" --parallel 6 --target Framework
    xcrun libtool -static -o "$build/libHECubism.a" "$build/Framework/libFramework.a" \
        "$sdk/Core/lib/ios/Release-$core_platform/libLive2DCubismCore.a"
    if [[ "$shaders" == ON ]]; then
        cmake --build "$build" --parallel 8 --target FrameworkShaders
        mkdir -p "$work/$platform"
        ditto "$build/Shaders/FrameworkMetallibs" "$work/$platform/FrameworkMetallibs"
    fi
}

build_arch iphoneos arm64 iphoneos ON
build_arch iphonesimulator arm64 iphonesimulator-arm64 ON
build_arch iphonesimulator x86_64 iphonesimulator-x86_64 OFF
cp "$work/build-iphoneos-arm64/libHECubism.a" "$work/iphoneos/libHECubism.a"
xcrun lipo -create "$work/build-iphonesimulator-arm64/libHECubism.a" \
    "$work/build-iphonesimulator-x86_64/libHECubism.a" -output "$work/iphonesimulator/libHECubism.a"

cat > "$work/Native.xcconfig" <<'XCCONFIG'
HE_CUBISM_NATIVE = 1
GCC_PREPROCESSOR_DEFINITIONS = $(inherited) HE_CUBISM_NATIVE=1
HEADER_SEARCH_PATHS = $(inherited) "$(SRCROOT)/.cubism/CubismSdkForNative-5-r.5/Core/include" "$(SRCROOT)/.cubism/CubismSdkForNative-5-r.5/Framework/src"
OTHER_LDFLAGS = $(inherited) -l"c++" -lHECubism
LIBRARY_SEARCH_PATHS = $(inherited) "$(SRCROOT)/.cubism/$(PLATFORM_NAME)"
XCCONFIG
