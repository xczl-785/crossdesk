#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
probe_dir="$project_root/build/cgdisplaystream-probe"
mkdir -p "$probe_dir/tmp" "$probe_dir/module-cache"
export TMPDIR="$probe_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$probe_dir/module-cache"

# A macOS 14 deployment target permits studying this obsolete API on newer OSes.
compiler="$(xcrun --find clang++)"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
"$compiler" -std=c++17 -fblocks -fobjc-arc -mmacosx-version-min=14.0 \
    -isysroot "$sdk_path" \
    -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" \
    -framework CoreGraphics -framework CoreVideo -framework IOSurface \
    "$project_root/apps/desktop/tests/cgdisplaystreamprobe.mm" \
    -o "$probe_dir/cgdisplaystreamprobe"

exec "$probe_dir/cgdisplaystreamprobe" "$@"
