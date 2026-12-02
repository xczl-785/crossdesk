#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
test_dir="$project_root/build/cgdisplayframe-test"
mkdir -p "$test_dir/tmp" "$test_dir/module-cache"
export TMPDIR="$test_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"

compiler="$(xcrun --find clang++)"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
"$compiler" -std=c++17 -fblocks -fobjc-arc -isysroot "$sdk_path" \
    -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" \
    -I "$project_root/apps/desktop/src/platform/macos/screen_capturer" \
    -I "$project_root/deps/submodules/minirtc/src/api" \
    -I "$project_root/deps/submodules/minirtc/src/shared" \
    -framework Foundation -framework CoreVideo -framework IOSurface \
    "$project_root/apps/desktop/src/platform/macos/screen_capturer/cgdisplayframe.mm" \
    "$project_root/apps/desktop/tests/cgdisplayframetest.mm" \
    -o "$test_dir/cgdisplayframetest"

exec "$test_dir/cgdisplayframetest"
