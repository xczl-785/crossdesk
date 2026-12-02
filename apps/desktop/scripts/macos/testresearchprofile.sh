#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
test_dir="$project_root/build/research-profile-test"
mkdir -p "$test_dir/tmp" "$test_dir/module-cache"
export TMPDIR="$test_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$test_dir/module-cache"
compiler="$(xcrun --find clang++)"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
sources=(
    "$project_root/apps/desktop/tests/researchprofiletest.cpp"
    "$project_root/apps/desktop/src/path_manager/path_manager.cpp"
    "$project_root/apps/desktop/src/platform/macos/path_backend.cpp"
    "$project_root/apps/desktop/src/platform/common/posix_single_instance.cpp"
    "$project_root/apps/desktop/src/platform/common/posix_instance_activation.cpp"
    "$project_root/apps/desktop/src/platform/macos/autostart.mm"
)
common=(-std=c++17 -fobjc-arc -isysroot "$sdk_path"
    -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH"
    -I "$project_root/apps/desktop/src"
    -I "$project_root/apps/desktop/src/path_manager"
    -framework Foundation)

"$compiler" "${common[@]}" "${sources[@]}" -o "$test_dir/defaultprofiletest"
"$test_dir/defaultprofiletest"
"$compiler" "${common[@]}" -DCROSSDESK_RESEARCH_BUILD=1 \
    "-DCROSSDESK_RESEARCH_DATA_ROOT=\"$test_dir/profile\"" \
    "${sources[@]}" -o "$test_dir/researchprofiletest"
"$test_dir/researchprofiletest"
