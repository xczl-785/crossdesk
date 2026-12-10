#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_dir/../../../.." && pwd)"
binary_dir="${1:-$project_root/build/research-app/build/macosx/arm64/release}"
dist_dir="$project_root/build/research-app/dist"
app_bundle="$dist_dir/CrossDesk Research.app"
executable="$app_bundle/Contents/MacOS/CrossDeskResearch"
library="$app_bundle/Contents/Frameworks/libslint_cpp.dylib"
expected_ui_version="1.7.9-research-20261210"
export TMPDIR="$project_root/build/research-app/tmp/"
mkdir -p "$TMPDIR" "$dist_dir"

# Resolve a local development certificate before replacing any packaged output.
# Never silently fall back to ad-hoc signing or choose between multiple accounts.
sign_identity="$(python3 - "${CROSSDESK_RESEARCH_SIGN_IDENTITY:-}" <<'PY'
import re
import subprocess
import sys

identities = subprocess.check_output(
    ['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
candidates = re.findall(
    r'^\s*\d+\) ([0-9A-F]{40}) "(Apple Development: [^"]+)"',
    identities, re.MULTILINE)
requested = sys.argv[1]
if requested:
    candidates = [(fingerprint, name) for fingerprint, name in candidates
                  if requested.upper() == fingerprint or requested == name]
if len(candidates) != 1:
    raise SystemExit('Select exactly one valid Apple Development identity with '
                     'CROSSDESK_RESEARCH_SIGN_IDENTITY (SHA-1 fingerprint or full name). '
                     'Ad-hoc and distribution signing are not used for this research package.')
print(candidates[0][0])
PY
)"

if [[ ! -f "$binary_dir/crossdesk" || ! -f "$binary_dir/libslint_cpp.dylib" ]]; then
    echo "Build the CROSSDESK_RESEARCH_BUILD profile before packaging." >&2
    exit 2
fi
if ! strings "$binary_dir/crossdesk" | /usr/bin/grep -F 'CrossDeskResearch' >/dev/null; then
    echo "Refusing to package a binary without the isolated research identity." >&2
    exit 2
fi
if ! strings "$binary_dir/crossdesk" | /usr/bin/grep -Fx "$expected_ui_version" >/dev/null; then
    echo "Refusing to package a stale binary; expected UI version: $expected_ui_version" >&2
    echo "Check xmake's configured build directory and pass the matching binary directory." >&2
    exit 2
fi
if [[ -e "$app_bundle" ]]; then
    identifier="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app_bundle/Contents/Info.plist")"
    if [[ "$identifier" != cn.crossdesk.research ]]; then
        echo "Refusing to replace a bundle without the research identifier." >&2
        exit 2
    fi
    rm -rf "$app_bundle"
fi

mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Frameworks" "$app_bundle/Contents/Resources"
install -m 0755 "$binary_dir/crossdesk" "$executable"
install -m 0755 "$binary_dir/libslint_cpp.dylib" "$library"
cp "$project_root/apps/desktop/resources/macos/crossdesk.icns" "$app_bundle/Contents/Resources/research.icns"

python3 - "$app_bundle/Contents/Info.plist" <<'PY'
import plistlib
import sys

info = {
    'CFBundleName': 'CrossDesk Research',
    'CFBundleDisplayName': 'CrossDesk Research',
    'CFBundleIdentifier': 'cn.crossdesk.research',
    'CFBundleExecutable': 'CrossDeskResearch',
    'CFBundlePackageType': 'APPL',
    'CFBundleVersion': '20261210.3',
    'CFBundleShortVersionString': '1.7.9-research',
    'CFBundleIconFile': 'research.icns',
    'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True,
    'NSScreenCaptureUsageDescription': 'CrossDesk Research uses the experimental capture backend for remote desktop testing.',
    'NSMicrophoneUsageDescription': 'CrossDesk Research can capture microphone audio for an authorized remote session.',
    'NSAppleEventsUsageDescription': 'CrossDesk Research needs authorization to control applications during a remote session.',
}
with open(sys.argv[1], 'wb') as output:
    plistlib.dump(info, output)
PY

slint_reference="$(otool -L "$executable" | awk '$1 ~ /libslint_cpp[^\/[:space:]]*\.dylib$/ {print $1; exit}')"
if [[ -z "$slint_reference" ]]; then
    echo "The research executable has no Slint dependency." >&2
    exit 2
fi
install_name_tool -id '@rpath/libslint_cpp.dylib' "$library"
if [[ "$slint_reference" != '@rpath/libslint_cpp.dylib' ]]; then
    install_name_tool -change "$slint_reference" '@rpath/libslint_cpp.dylib' "$executable"
fi
while IFS= read -r runtime_path; do
    if [[ "$runtime_path" == /* && "$runtime_path" != /System/Library/* && "$runtime_path" != /usr/lib/* ]]; then
        install_name_tool -delete_rpath "$runtime_path" "$executable"
    fi
done < <(otool -l "$executable" | awk '
    $1 == "cmd" {rpath = ($2 == "LC_RPATH"); next}
    rpath && $1 == "path" {print $2}')
if ! otool -l "$executable" | awk '
    $1 == "cmd" {rpath = ($2 == "LC_RPATH"); next}
    rpath && $1 == "path" && $2 == "@executable_path/../Frameworks" {found = 1}
    END {exit(found ? 0 : 1)}'; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$executable"
fi

lipo "$executable" -verify_arch arm64
lipo "$library" -verify_arch arm64
python3 - "$executable" "$library" <<'PY'
import pathlib
import subprocess
import sys

frameworks = pathlib.Path(sys.argv[2]).parent
for name in sys.argv[1:]:
    output = subprocess.check_output(['otool', '-L', name], text=True)
    for line in output.splitlines()[1:]:
        dependency = line.strip().split(' (', 1)[0]
        if dependency.startswith(('/System/Library/', '/usr/lib/')):
            continue
        if dependency.startswith('@rpath/') and (frameworks / dependency[7:]).is_file():
            continue
        if dependency.startswith('@loader_path/') and (pathlib.Path(name).parent / dependency[13:]).is_file():
            continue
        raise SystemExit(f'Unbundled dependency: {name}: {dependency}')
PY
codesign --force --sign "$sign_identity" --timestamp=none \
    --identifier cn.crossdesk.research.slint "$library"
codesign --force --sign "$sign_identity" --timestamp=none \
    --identifier cn.crossdesk.research "$app_bundle"
codesign --verify --deep --strict "$app_bundle"
python3 - "$app_bundle" "$library" <<'PY'
import re
import subprocess
import sys

teams = []
for target in sys.argv[1:]:
    result = subprocess.run(['codesign', '-d', '--verbose=4', '-r-', target],
                            check=True, capture_output=True, text=True)
    details = result.stdout + result.stderr
    team = re.search(r'^TeamIdentifier=(\w+)$', details, re.MULTILINE)
    if not team or 'Signature=adhoc' in details or 'cdhash H' in details:
        raise SystemExit('Expected a certificate-based development signature: ' + target)
    teams.append(team.group(1))
if len(set(teams)) != 1:
    raise SystemExit('Research application and Slint must use the same signing team')
print('Apple Development signature verified; application and Slint share one team.')
PY
printf '%s\n' "$app_bundle"
