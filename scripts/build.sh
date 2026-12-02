#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
if [[ "$#" -gt 1 || "$configuration" != debug && "$configuration" != release ]]; then
    echo "Usage: $0 [debug|release]" >&2
    exit 2
fi

signer="${SPEAKAS_SIGN_IDENTITY:--}"
log_dictation="${SPEAKAS_LOG_DICTATION:-0}"
if [[ "$log_dictation" == 1 && "$signer" == "-" ]]; then
    echo "Dictation logging requires a development signing identity." >&2
    exit 2
fi
output_dir="$PWD/dist"
if [[ "$signer" != "-" ]]; then
    output_dir="$output_dir/development"
fi
app="$output_dir/SpeakAs.app"

swift build -c "$configuration"
bin_dir="$(swift build -c "$configuration" --show-bin-path)"
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.speakas-stage.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
staged_app="$staging/SpeakAs.app"
mkdir -p "$staged_app/Contents/MacOS"
cp "$bin_dir/SpeakAs" "$staged_app/Contents/MacOS/SpeakAs"
cp Info.plist "$staged_app/Contents/Info.plist"
if [[ "$log_dictation" == 1 ]]; then
    /usr/libexec/PlistBuddy -c 'Add :SpeakAsLogDictation bool true' "$staged_app/Contents/Info.plist"
fi
codesign --force --sign "$signer" "$staged_app"
codesign --verify --deep --strict "$staged_app"

# Leave the previous build available until the replacement has signed successfully.
rm -rf -- "$app"
mv "$staged_app" "$app"
echo "Built $app"
