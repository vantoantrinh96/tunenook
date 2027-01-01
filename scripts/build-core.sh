#!/usr/bin/env bash
# Builds the Rust core and its Swift bindings into core/generated.
# Usage: scripts/build-core.sh [debug|release]
# Without an argument it follows Xcode's CONFIGURATION, or builds release outside Xcode.
# Files whose content is the same are left alone, so Xcode doesn't rebuild Swift for nothing.
set -euo pipefail

# Xcode's build phases don't get the shell's PATH.
export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=14.0

profile="${1:-}"
if [[ -z "$profile" ]]; then
  case "${CONFIGURATION:-Release}" in
    Debug*) profile=debug ;;
    *) profile=release ;;
  esac
fi
case "$profile" in
  debug) cargo_profile=dev ;;
  release) cargo_profile=release ;;
  *)
    echo "error: usage: scripts/build-core.sh [debug|release]" >&2
    exit 2
    ;;
esac

if ! command -v cargo >/dev/null; then
  echo "error: cargo not found; install Rust with rustup (https://rustup.rs)" >&2
  exit 1
fi

# rustup reads core/rust-toolchain.toml only from inside core/.
cd "$(dirname "${BASH_SOURCE[0]}")/../core"

target=aarch64-apple-darwin
library="target/$target/$profile/libtunenook_ffi.a"
cargo build --locked -p tunenook-ffi --lib --target "$target" --profile "$cargo_profile"

mkdir -p generated/Swift
work="$(mktemp -d generated/.work.XXXXXX)"
trap 'rm -rf "$work"' EXIT

# The generator runs on this Mac only, so it is always the same build of it.
cargo run --locked --quiet --release -p tunenook-ffi --features cli --bin uniffi-bindgen -- \
  generate --library "$library" --language swift --no-format --out-dir "$work/bindings"

swift=generated/Swift/tunenook_ffi.swift
if ! cmp -s "$work/bindings/tunenook_ffi.swift" "$swift"; then
  mv "$work/bindings/tunenook_ffi.swift" "$swift"
fi

mkdir "$work/Headers"
mv "$work/bindings/tunenook_ffiFFI.h" "$work/Headers/"
mv "$work/bindings/tunenook_ffiFFI.modulemap" "$work/Headers/module.modulemap"

xcframework=generated/TuneNookCoreFFI.xcframework
slice="$xcframework/macos-arm64"
if [[ ! -f "$xcframework/Info.plist" ]] ||
  ! cmp -s "$library" "$slice/libtunenook_ffi.a" ||
  ! diff -rq "$work/Headers" "$slice/Headers" >/dev/null; then
  xcodebuild -create-xcframework -library "$library" -headers "$work/Headers" \
    -output "$work/TuneNookCoreFFI.xcframework" >/dev/null
  rm -rf "$xcframework"
  mv "$work/TuneNookCoreFFI.xcframework" "$xcframework"
fi
