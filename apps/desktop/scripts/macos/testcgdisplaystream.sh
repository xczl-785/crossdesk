#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
build_dir="$project_root/build/cgdisplaystream-test"
spdlog_include="${SPDLOG_INCLUDE_DIR:-$project_root/build/research-env/deps/spdlog-1.14.1/include}"
mkdir -p "$build_dir/tmp" "$build_dir/module-cache"
export TMPDIR="$build_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$build_dir/module-cache"

if [[ ! -f "$project_root/deps/submodules/minirtc/src/api/minirtc.h" ]]; then
    echo "Initialize the pinned MiniRTC submodule before running this test." >&2
    exit 2
fi
if [[ ! -f "$spdlog_include/spdlog/spdlog.h" ]]; then
    echo "Set SPDLOG_INCLUDE_DIR to the real spdlog 1.14.1 include directory." >&2
    exit 2
fi

compiler="$(xcrun --find clang++)"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
"$compiler" -std=c++17 -fblocks -fobjc-arc -mmacosx-version-min=14.0 \
    -isysroot "$sdk_path" -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" \
    -I"$project_root/apps/desktop/src/platform/macos/screen_capturer" \
    -I"$project_root/apps/desktop/src/screen_capturer" \
    -I"$project_root/apps/desktop/src/common" \
    -I"$project_root/apps/desktop/src/privacy" \
    -I"$project_root/apps/desktop/src/log" \
    -I"$project_root/deps/submodules/minirtc/src/api" \
    -I"$project_root/deps/submodules/minirtc/src/shared" \
    -I"$project_root/deps/submodules/minirtc/src/media/resolution_adapter" \
    -I"$project_root/libs/wire/include" -I"$spdlog_include" \
    "$project_root/apps/desktop/tests/cgdisplaystreamtest.mm" \
    "$project_root/apps/desktop/src/platform/macos/screen_capturer/screencapturercgdisplaystream.mm" \
    "$project_root/apps/desktop/src/platform/macos/screen_capturer/cgdisplayframe.mm" \
    -framework Cocoa -framework CoreGraphics -framework CoreVideo -framework CoreMedia \
    -framework IOSurface -framework VideoToolbox -framework IOKit \
    -o "$build_dir/cgdisplaystreamtest" 2> "$build_dir/compiler.log"

# Bound the whole process as well as individual first-frame waits, so a stuck
# system call or lifecycle regression cannot leave a test capture running.
python3 - "$build_dir/cgdisplaystreamtest" "$@" <<'PY'
import subprocess
import sys

try:
    result = subprocess.run(sys.argv[1:], timeout=45)
except subprocess.TimeoutExpired:
    print("FAIL: backend test exceeded its 45-second process deadline", file=sys.stderr)
    raise SystemExit(124)
raise SystemExit(result.returncode)
PY
