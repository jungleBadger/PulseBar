#!/bin/sh
set -eu
cd "$(dirname "$0")"

# A rustup toolchain can be present even when its command shims are absent.
if ! command -v cargo >/dev/null 2>&1; then
    toolchain_bin="$HOME/.rustup/toolchains/stable-$(uname -m | sed 's/^arm64$/aarch64/')-apple-darwin/bin"
    export PATH="$toolchain_bin:$PATH"
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "Install a stable Rust toolchain to build PulseBar." >&2
    exit 1
fi
export CARGO_HOME="${CARGO_HOME:-$PWD/target/cargo-home}"
export CARGO_TARGET_DIR="$PWD/target"
export MACOSX_DEPLOYMENT_TARGET=11.0
target_triple=aarch64-apple-darwin
cargo build --offline --locked --release --target "$target_triple" --bin pulsebar
app="${1:-$PWD/dist}/PulseBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp macos/Info.plist "$app/Contents/Info.plist"
install -m 755 "$CARGO_TARGET_DIR/$target_triple/release/pulsebar" "$app/Contents/MacOS/pulsebar"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE"
codesign --force --sign - --options runtime --entitlements macos/PulseBar.entitlements "$app"
codesign --verify --strict "$app"
echo "$app"
