#!/bin/bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cache="${CREATIVEROOM_BUILD_CACHE:-$HOME/Library/Caches/CreativeRoom-build}"
if ! command -v cargo >/dev/null; then
    if [[ -x "$cache/cargo/bin/cargo" ]]; then
        export CARGO_HOME="$cache/cargo" RUSTUP_HOME="$cache/rustup" PATH="$cache/cargo/bin:$PATH"
    else export PATH="$HOME/.cargo/bin:$PATH"; fi
fi
command -v cargo >/dev/null || { echo 'Install Rust with rustup to build the collaboration transport.' >&2; exit 1; }
export CARGO_TARGET_DIR="$cache/target" MACOSX_DEPLOYMENT_TARGET=15.0
bins=()
for arch in ${ARCHS:-$(uname -m)}; do
    case "$arch" in arm64) target=aarch64-apple-darwin;; x86_64) target=x86_64-apple-darwin;; *) exit 1;; esac
    cargo build --locked --manifest-path "$repo/Peer/Cargo.toml" --release --target "$target"
    bins+=("$CARGO_TARGET_DIR/$target/release/creativeroom-peer")
done
out="$1"
mkdir -p "$(dirname "$out")"
lipo -create "${bins[@]}" -output "$out"
/usr/bin/strip -S -x "$out"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$out"
