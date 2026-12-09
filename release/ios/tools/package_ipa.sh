#!/bin/zsh
# -=S=-: package a built iPad app as an unsigned .ipa for sideloading.
#
# Usage: release/ios/tools/package_ipa.sh <path/to/Blender.app> <out.ipa>
#
# The result carries no signature, no provisioning profile and no signer's name: whoever installs
# it signs it with their own Apple ID (Sideloadly, AltStore, SideStore, or Xcode's codesign).
# Every Mach-O file in the bundle (the app, its dylibs and Python's extension modules) is left
# unsigned, so the signing tool must sign all of them; see docs/INSTALL_IPAD.md.
set -euo pipefail

APP_IN=${1:?usage: package_ipa.sh <Blender.app> <out.ipa>}
OUT=${2:?usage: package_ipa.sh <Blender.app> <out.ipa>}
[[ -d "$APP_IN" && -f "$APP_IN/Info.plist" ]] || { echo "not an app bundle: $APP_IN" >&2; exit 2; }

STAGE=$(mktemp -d -t s-ipa)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP_IN" "$STAGE/Payload/$(basename "$APP_IN")"
APP="$STAGE/Payload/$(basename "$APP_IN")"

# The builder's profile names their team and devices: it never ships.
rm -f "$APP/embedded.mobileprovision"

# Signatures name the signer's certificate (and so their Apple ID): remove every one.
echo "==> Removing signatures"
find "$APP" -type d -name _CodeSignature -prune -exec rm -rf {} +
find "$APP" -type f -print0 | while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O' || continue
  codesign --remove-signature "$f" 2>/dev/null || true
done

# Anything left that names a signer is a fault: stop rather than publish it.
if find "$APP" -name embedded.mobileprovision -o -name _CodeSignature | grep -q .; then
  echo "a profile or signature folder is still in the bundle" >&2; exit 3
fi
left=0
while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O' || continue
  if codesign -d "$f" > /dev/null 2>&1; then echo "still signed: ${f#$STAGE/}" >&2; left=1; fi
done < <(find "$APP" -type f -print0)
(( left == 0 )) || exit 3

echo "==> Zipping"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
(cd "$STAGE" && zip -qry -X "$OUT:A" Payload)
echo "ipa: $OUT ($(du -h "$OUT" | cut -f1))"
