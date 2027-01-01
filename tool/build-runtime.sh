#!/bin/sh
# Run flutter pub get first. Build from the pinned meshine_runtime checkout.
set -eu
cd "$(dirname "$0")/.."
crate=$(python3 - <<'PY'
from pathlib import Path
from urllib.parse import urljoin, urlparse, unquote
import json
config = Path(".dart_tool/package_config.json").resolve()
package = next(p for p in json.loads(config.read_text())["packages"] if p["name"] == "meshine_runtime")
root = Path(unquote(urlparse(urljoin(config.as_uri(), package["rootUri"])).path))
print(root.parents[1] / "runtime/Cargo.toml")
PY
)
export CARGO_TARGET_DIR="$PWD/build/meshine-runtime"
case "${1:-}" in
  android)
    case "$(uname -s)" in
      Darwin) host=darwin-x86_64 ;;
      Linux) host=linux-x86_64 ;;
      *) echo 'Build on Linux or macOS.' >&2; exit 1 ;;
    esac
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/$host/bin/aarch64-linux-android24-clang"
    cargo build --locked --release --manifest-path "$crate" --target aarch64-linux-android
    dest="$CARGO_TARGET_DIR/jniLibs/arm64-v8a"
    mkdir -p "$dest"
    cp "$CARGO_TARGET_DIR/aarch64-linux-android/release/libmeshine_runtime.so" "$dest/"
    ;;
  ios)
    cargo rustc --locked --release --manifest-path "$crate" --target aarch64-apple-ios --crate-type staticlib
    cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libmeshine_runtime.a" ios/Flutter/
    if [ -z "${XCODE_VERSION_ACTUAL:-}" ]; then
      echo 'OTHER_LDFLAGS = $(inherited) -Wl,-u,_meshine_new,-u,_meshine_send,-u,_meshine_free,-u,_meshine_free_string -Wl,-export_dynamic "$(SRCROOT)/Flutter/libmeshine_runtime.a"' > ios/Flutter/Runtime.xcconfig
    fi
    ;;
  test)
    cargo build --locked --manifest-path "$crate"
    ;;
  *) echo 'Usage: sh tool/build-runtime.sh android|ios|test' >&2; exit 1 ;;
esac
