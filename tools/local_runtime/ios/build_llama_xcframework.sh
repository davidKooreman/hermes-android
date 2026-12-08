#!/usr/bin/env bash
# Build AresLlama.xcframework (ios-arm64 + ios-arm64-simulator) from the pinned
# llama.cpp source tree and Ares' C-ABI shim (tools/local_runtime/ios/llama/).
#
# Usage:
#   tools/local_runtime/ios/build_llama_xcframework.sh [CACHE_DIR]
#
# Defaults:
#   CACHE_DIR=/Volumes/Storage/Hermes/workspace/ares-ios-local-cache
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_SHIM_DIR="${SCRIPT_DIR}/llama"

CACHE_DIR="${1:-${ARES_IOS_LOCAL_CACHE:-/Volumes/Storage/Hermes/workspace/ares-ios-local-cache}}"
LLAMA_COMMIT="1579b02545274244eb159d204218d8dfab37baf0"
LLAMA_SRC_DIR="${CACHE_DIR}/llama/src/llama.cpp-${LLAMA_COMMIT}"
BUILD_ROOT="${CACHE_DIR}/llama/build"
OUT_XCFRAMEWORK="${CACHE_DIR}/llama/AresLlama.xcframework"
IOS_MIN_OS="16.4"
JOBS="$(sysctl -n hw.logicalcpu)"

if [[ ! -f "${LLAMA_SRC_DIR}/CMakeLists.txt" ]]; then
  echo "ERROR: Pinned llama.cpp source missing at ${LLAMA_SRC_DIR}" >&2
  exit 1
fi

build_slice() {
  local slice_name="$1"   # ios-sim | ios-device
  local sdk="$2"          # iphonesimulator | iphoneos
  local platform_name="$3" # iPhoneSimulator | iPhoneOS
  local build_dir="${BUILD_ROOT}/${slice_name}"
  local fw_dir="${build_dir}/AresLlama.framework"
  local sdk_path
  sdk_path="$(xcrun --sdk "${sdk}" --show-sdk-path)"

  echo "==> Configuring AresLlama (${slice_name}, sdk=${sdk}, Metal=ON)..."
  cmake -S "${LLAMA_SHIM_DIR}" -B "${build_dir}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="${sdk_path}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_MIN_OS}" \
    -DARES_LLAMA_SRC_DIR="${LLAMA_SRC_DIR}" \
    -DARES_LLAMA_OUTPUT=framework \
    -DARES_LLAMA_COMMIT="${LLAMA_COMMIT}" \
    -DARES_LLAMA_METAL=ON \
    -DGGML_METAL_TARGET_OS=ios \
    -DCMAKE_C_FLAGS="-Wno-macro-redefined -Wno-shorten-64-to-32 -Wno-unused-command-line-argument" \
    -DCMAKE_CXX_FLAGS="-Wno-macro-redefined -Wno-shorten-64-to-32 -Wno-unused-command-line-argument"

  echo "==> Building AresLlama (${slice_name}, -j${JOBS})..."
  cmake --build "${build_dir}" --target ares_llama -j "${JOBS}"

  local bin="${build_dir}/AresLlama"
  if [[ ! -f "${bin}" ]]; then
    echo "ERROR: Expected built binary at ${bin}" >&2
    exit 1
  fi

  rm -rf "${fw_dir}"
  mkdir -p "${fw_dir}/Headers" "${fw_dir}/Modules"
  cp "${bin}" "${fw_dir}/AresLlama"
  xcrun strip -x "${fw_dir}/AresLlama"
  cp "${LLAMA_SHIM_DIR}/ares_llama.h" "${fw_dir}/Headers/ares_llama.h"

  cat > "${fw_dir}/Modules/module.modulemap" << 'EOF'
framework module AresLlama {
    header "ares_llama.h"
    export *
}
EOF

  cat > "${fw_dir}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AresLlama</string>
    <key>CFBundleIdentifier</key>
    <string>com.hermesagent.ares.AresLlama</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AresLlama</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>${IOS_MIN_OS}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>${platform_name}</string>
    </array>
    <key>UIDeviceFamily</key>
    <array>
        <integer>1</integer>
        <integer>2</integer>
    </array>
</dict>
</plist>
EOF

  echo "==> Verifying ${fw_dir}/AresLlama:"
  file "${fw_dir}/AresLlama"
  otool -L "${fw_dir}/AresLlama"
  nm -gU "${fw_dir}/AresLlama"
}

build_slice "ios-sim-arm64" "iphonesimulator" "iPhoneSimulator"
build_slice "ios-device-arm64" "iphoneos" "iPhoneOS"

echo "==> Packaging ${OUT_XCFRAMEWORK}..."
rm -rf "${OUT_XCFRAMEWORK}"
xcodebuild -create-xcframework \
  -framework "${BUILD_ROOT}/ios-sim-arm64/AresLlama.framework" \
  -framework "${BUILD_ROOT}/ios-device-arm64/AresLlama.framework" \
  -output "${OUT_XCFRAMEWORK}"

echo "==> Built ${OUT_XCFRAMEWORK}"
du -sh "${OUT_XCFRAMEWORK}"
