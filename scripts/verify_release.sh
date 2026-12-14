#!/bin/zsh
# Verify the disks that would be distributed, not just the source bundles.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="$1"
mode="$2"
[[ "$tag" =~ '^v[0-9]+[.][0-9]+[.][0-9]+$' ]] || exit 2
[[ "$mode" == local || "$mode" == distribution ]] || exit 2
source scripts/version.sh
expected_build=$(clipflow_build_number "${tag#v}")
tmp="$(mktemp -d)"
mount="$tmp/volume"
mkdir "$mount"
mounted=0
cleanup() {
  if (( mounted )); then hdiutil detach "$mount" -quiet || return 1; fi
  rmdir "$mount" "$tmp"
}
trap cleanup EXIT
for suffix in arm64 x86_64 universal; do
  file="dist/release/ClipFlow-$tag-$suffix.dmg"
  actual="$(shasum -a 256 "$file" | awk '{print $1}')"
  [[ "$actual" == "$(awk 'NR==1{print $1}' "$file.sha256")" ]] || { echo "Digest mismatch: $suffix" >&2; exit 1; }
  hdiutil verify "$file" -quiet
  hdiutil attach "$file" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
  mounted=1
  app="$mount/ClipFlow.app"
  bin="$app/Contents/MacOS/ClipFlowApp"
  plist="$app/Contents/Info.plist"
  codesign --verify --strict --verbose=2 "$app"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.clipflow.app ]]
  [[ "v$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$tag" ]]
  actual_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
  [[ "$actual_build" == "$expected_build" ]] || { echo "Build mismatch: $suffix $actual_build != $expected_build" >&2; exit 1; }
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")" == 12.0 ]]
  cmp "$bin" "dist/ClipFlow-$suffix.app/Contents/MacOS/ClipFlowApp"
  if [[ "$suffix" == universal ]]; then
    lipo "$bin" -verify_arch arm64
    lipo "$bin" -verify_arch x86_64
  else
    lipo "$bin" -verify_arch "$suffix"
  fi
  if [[ "$mode" == distribution ]]; then
    details="$(codesign -dv --verbose=4 "$app" 2>&1)"
    grep -q '^Authority=Developer ID Application:' <<< "$details" || {
      echo "Not a Developer ID release: $suffix" >&2
      exit 1
    }
    grep -q 'flags=.*runtime' <<< "$details"
    grep -q '^Timestamp=' <<< "$details"
    xcrun stapler validate "$file"
    spctl --assess --type execute "$app"
  fi
  hdiutil detach "$mount" -quiet
  mounted=0
  echo "$mode OK $suffix $actual"
done
