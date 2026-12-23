#!/usr/bin/env bash
set -euo pipefail

ipa="${1:-}"
if [[ -z "$ipa" || ! -f "$ipa" ]]; then
  printf 'Usage: %s <path-to-unsigned.ipa>\n' "$0" >&2
  exit 1
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/xmplus-ipa-audit.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

unzip -tq "$ipa" >/dev/null
unzip -q "$ipa" -d "$stage"

app="$stage/Payload/Runner.app"
plist="$app/Info.plist"
if [[ ! -d "$app" || ! -f "$plist" ]]; then
  printf 'FAIL missing Payload/Runner.app or Info.plist in %s\n' "$ipa" >&2
  exit 1
fi

executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
if [[ ! -f "$app/$executable" ]]; then
  printf 'FAIL missing bundle executable %s\n' "$executable" >&2
  exit 1
fi

unexpected=$(find "$app" -name '*.framework' \( -iname '*media_kit*' -o -iname 'Mpv.framework' -o -iname 'Avcodec.framework' -o -iname 'Avfilter.framework' -o -iname 'Avformat.framework' -o -iname 'Avutil.framework' -o -iname 'Swresample.framework' -o -iname 'Swscale.framework' \))
if [[ -n "$unexpected" ]]; then
  printf 'FAIL unexpected media_kit/FFmpeg framework bundled in %s:\n%s\n' "$ipa" "$unexpected" >&2
  exit 1
fi

unexpected_fonts=$(find "$app" -iname 'HarmonyOS_Sans_SC*.ttf')
if [[ -n "$unexpected_fonts" ]]; then
  printf 'FAIL unexpected bundled HarmonyOS font in %s:\n%s\n' "$ipa" "$unexpected_fonts" >&2
  exit 1
fi

checked=0
while IFS= read -r -d '' binary; do
  description=$(/usr/bin/file -b "$binary")
  if [[ "$description" != *Mach-O* ]]; then
    continue
  fi
  archs=$(xcrun lipo -archs "$binary")
  if [[ "$archs" != "arm64" ]]; then
    printf 'FAIL non-arm64 Mach-O (%s): %s\n' "$archs" "$binary" >&2
    exit 1
  fi
  metadata=$(xcrun vtool -show-build "$binary")
  if ! grep -Eq '(platform +IOS$|cmd LC_VERSION_MIN_IPHONEOS$)' <<<"$metadata"; then
    printf 'FAIL unexpected platform in Mach-O: %s\n%s\n' "$binary" "$metadata" >&2
    exit 1
  fi
  sign_info=$(codesign -dvv "$binary" 2>&1 || true)
  if grep -Eq '^Authority=' <<<"$sign_info" || { grep -Eq '^TeamIdentifier=' <<<"$sign_info" && ! grep -Eq '^TeamIdentifier=not set$' <<<"$sign_info"; }; then
    printf 'FAIL embedded signing identity in Mach-O: %s\n%s\n' "$binary" "$sign_info" >&2
    exit 1
  fi
  checked=$((checked + 1))
done < <(find "$app" -type f -print0)

if [[ "$checked" -eq 0 ]]; then
  printf 'FAIL no Mach-O binaries found in %s\n' "$app" >&2
  exit 1
fi

printf 'PASS audited %d arm64 iOS Mach-O binaries (no embedded signing identity)\n' "$checked"
