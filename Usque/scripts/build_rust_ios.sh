#!/usr/bin/env bash
# Cross-compile the unchanged Rust data plane for iOS devices (arm64).
# Usage: build_rust_ios.sh <upstream-dir> <out-dir>
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
src="$(cd "${1:?upstream dir}" && pwd)"
out="${2:?out dir}"; mkdir -p "$out"; out="$(cd "$out" && pwd)"
# shellcheck disable=SC1091
eval "$(sed 's/#.*//' "$here/upstream.env")"
target=aarch64-apple-ios
cd "$src"
rustup show active-toolchain
rustup target add "$target"
export IPHONEOS_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET"
export CFLAGS_aarch64_apple_ios="-miphoneos-version-min=$IOS_DEPLOYMENT_TARGET"
export CXXFLAGS_aarch64_apple_ios="-miphoneos-version-min=$IOS_DEPLOYMENT_TARGET"
export CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=none
cargo build --locked --release --target "$target" -p usque-macos-runtime
lib="target/$target/release/libusque_macos_runtime.a"
cp "$lib" "$out/"
cp crates/usque-macos-runtime/include/usque_macos_runtime.h "$out/"
ls -lh "$out"
lipo -info "$out/libusque_macos_runtime.a"
