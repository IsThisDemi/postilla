#!/bin/zsh
# Builds the Typst bridge for macOS, iPad and the simulator and creates TypstBridge.xcframework.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
export IPHONEOS_DEPLOYMENT_TARGET=16.0 MACOSX_DEPLOYMENT_TARGET=13.0
# Error messages carry source paths: leave out where they are on this computer.
export RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo --remap-path-prefix=$PWD=/TypstBridge"

targets=(aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim)
for t in $targets; do
  cargo build --release --target "$t"
done

out=../Frameworks/TypstBridge.xcframework
rm -rf "$out"
args=()
for t in $targets; do
  args+=(-library "target/$t/release/libtypst_bridge.a" -headers include)
done
xcodebuild -create-xcframework "${args[@]}" -output "$out"
echo "Created $out"
