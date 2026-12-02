#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
test_dir="$project_root/build/macos-capture-selection-test"
mkdir -p "$test_dir/tmp" "$test_dir/module-cache"
export TMPDIR="$test_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"

compiler="$(xcrun --find clang++)"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
for profile in standard research; do
    profile_flags=()
    if [[ "$profile" == research ]]; then
        profile_flags+=(-DCROSSDESK_RESEARCH_BUILD=1)
    fi
    "$compiler" -std=c++17 -pthread -isysroot "$sdk_path" \
        -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" \
        ${profile_flags[@]+"${profile_flags[@]}"} \
        -I "$project_root/apps/desktop/src/platform/macos/screen_capturer" \
        "$project_root/apps/desktop/tests/macoscapturebackendtest.cpp" \
        -o "$test_dir/macoscapturebackendtest-$profile"
    for scenario in unset empty sck cgdisplaystream unknown; do
        "$test_dir/macoscapturebackendtest-$profile" "$scenario"
    done
done
