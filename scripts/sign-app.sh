#!/bin/bash
#
# Signs "HomePod Hospital.app" and, when asked, has Apple notarize it.
# build-app.sh calls this; it also runs by itself on an app that is already built:
#
#   ./scripts/sign-app.sh "dist/HomePod Hospital.app"                 ad-hoc (the default)
#   SIGN_ID=auto ./scripts/sign-app.sh "dist/HomePod Hospital.app"    your Developer ID certificate
#   SIGN_ID=auto NOTARY_PROFILE=homepod-hospital ./scripts/sign-app.sh "dist/HomePod Hospital.app"
#                                                                      ...and notarize and staple
#
#   SIGN_ID   "-" (ad-hoc), "auto" (the "Developer ID Application" certificate in your keychain),
#             or a certificate's full name or its 40-character hash
#   NOTARY_PROFILE   the name you gave `xcrun notarytool store-credentials`. Empty: no notarizing.
#
# One-time set-up of the certificate and the notary profile: docs/signing.md.
#
# What it signs: every .dylib in Contents/Frameworks, every tool in Contents/Resources/bin, then
# the app, each with the hardened runtime and Apple's timestamp when a real certificate is used
# (the notary accepts nothing less). It does not sign anything else, on purpose: the programs in
# ssh-ramdisk-overlay run on the HomePod, not on the Mac, and signing them here would change them.
set -euo pipefail

APP="${1:-}"
[ -n "$APP" ] && [ -d "$APP/Contents/MacOS" ] || { echo "usage: $0 <path to the .app>"; exit 2; }
SIGN_ID="${SIGN_ID:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
SHOWN="$SIGN_ID"
TEAM=""

die() { echo "ERROR: $*" >&2; exit 1; }

# ---- which certificate
if [ "$SIGN_ID" = "auto" ]; then
  FOUND="$(security find-identity -v -p codesigning 2>/dev/null \
            | sed -n 's/^ *[0-9]*) \([0-9A-Fa-f]\{40\}\) "\(Developer ID Application: [^"]*\)".*/\1 \2/p')"
  if [ -z "$FOUND" ]; then
    echo "No \"Developer ID Application\" certificate in your keychain." >&2
    echo "Make one first, on the developer website (developer.apple.com/account > Certificates > + >" >&2
    echo "Developer ID Application): docs/signing.md has the steps. What this keychain has for code signing:" >&2
    security find-identity -v -p codesigning 2>&1 | sed 's/^/    /' >&2 || true
    exit 1
  fi
  [ "$(printf '%s\n' "$FOUND" | wc -l | tr -d ' ')" = "1" ] || {
    echo "Note: more than one Developer ID Application certificate; using the first. Set SIGN_ID to a hash to choose:" >&2
    printf '%s\n' "$FOUND" | sed 's/^/    /' >&2
  }
  SIGN_ID="$(printf '%s\n' "$FOUND" | head -n 1 | cut -d' ' -f1)"
  SHOWN="$(printf '%s\n' "$FOUND" | head -n 1 | cut -d' ' -f2-)"
fi
case "$SHOWN" in *"("*")") TEAM="$(printf '%s' "$SHOWN" | sed 's/.*(\([A-Z0-9]*\))$/\1/')" ;; esac

if [ -n "$NOTARY_PROFILE" ] && [ "$SIGN_ID" = "-" ]; then
  die "NOTARY_PROFILE is set but SIGN_ID is ad-hoc. Apple only notarizes Developer ID signed apps: add SIGN_ID=auto."
fi
case "$SHOWN" in
  "Apple Development:"*|"Mac Developer:"*|"Apple Distribution:"*|"3rd Party Mac Developer"*)
    [ -z "$NOTARY_PROFILE" ] || die "\"$SHOWN\" is not a Developer ID Application certificate; the notary will refuse it." ;;
esac

# ---- sign, inside out
echo "==> Signing ($SHOWN)"
if [ "$SIGN_ID" = "-" ]; then
  NESTED=(--force --timestamp=none -s -)
  OUTER=(--force -s -)
else
  NESTED=(--force --options runtime --timestamp -s "$SIGN_ID")
  OUTER=(--force --options runtime --timestamp -s "$SIGN_ID")
fi
COUNT=0
if [ -d "$APP/Contents/Frameworks" ]; then
  while IFS= read -r f; do
    codesign "${NESTED[@]}" "$f" || die "codesign failed on $f"
    COUNT=$((COUNT + 1))
  done < <(find "$APP/Contents/Frameworks" -type f -name "*.dylib")
fi
if [ -d "$APP/Contents/Resources/bin" ]; then
  while IFS= read -r f; do
    codesign "${NESTED[@]}" "$f" || die "codesign failed on $f"
    COUNT=$((COUNT + 1))
  done < <(find "$APP/Contents/Resources/bin" -type f -perm -u+x)
fi
codesign "${OUTER[@]}" "$APP" || die "codesign failed on the app"
echo "    $COUNT libraries and tools, then the app"

[ "$SIGN_ID" != "-" ] || exit 0

if ! CHECK="$(codesign --verify --deep --strict --verbose=2 "$APP" 2>&1)"; then
  printf '%s\n' "$CHECK" | sed 's/^/    /' >&2
  die "the signature does not verify (codesign --verify --deep --strict)"
fi
if [ -z "$TEAM" ]; then
  TEAM="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p' | head -n 1)"
fi
echo "    verifies. Team $TEAM"

[ -n "$NOTARY_PROFILE" ] || { echo "    Not notarized (no NOTARY_PROFILE): fine on this Mac; a Mac that downloads it will still be warned."; exit 0; }

# ---- before the upload: is every Mach-O in there ours, hardened and timestamped?
# The notary reads every Mach-O file in the bundle, wherever it is, and refuses the lot for one
# it does not like. Finding that out here takes seconds instead of an upload.
echo "==> Checking every program in the bundle before the upload"
BAD=0
while IFS= read -r f; do
  case "$(file -b "$f" 2>/dev/null)" in *Mach-O*) ;; *) continue ;; esac
  INFO="$(codesign -dvv "$f" 2>&1 || true)"
  WHY=""
  printf '%s\n' "$INFO" | grep -q "^TeamIdentifier=$TEAM\$" || WHY="not signed by team $TEAM"
  [ -n "$WHY" ] || printf '%s\n' "$INFO" | grep -q "flags=.*runtime" || WHY="no hardened runtime"
  [ -n "$WHY" ] || printf '%s\n' "$INFO" | grep -q "^Timestamp=" || WHY="no timestamp"
  if [ -n "$WHY" ]; then
    BAD=$((BAD + 1))
    [ "$BAD" -le 12 ] && echo "    ${f#"$APP"/}: $WHY"
  fi
done < <(find "$APP" -type f)
if [ "$BAD" -gt 0 ]; then
  [ "$BAD" -le 12 ] || echo "    ... and $((BAD - 12)) more"
  echo
  echo "$BAD program(s) in the bundle would make Apple's notary refuse it." >&2
  echo "If they are under Resources/ssh-ramdisk-overlay they are the pod-side programs: build with" >&2
  echo "BUNDLE_SSH_OVERLAY=scripts (build-app.sh does that by itself when NOTARY_PROFILE is set) and keep" >&2
  echo "the full overlay in Application Support instead (scripts/install-ssh-overlay.sh)." >&2
  exit 1
fi
echo "    all good"

# ---- notarize, staple, check
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ZIP="$WORK/$(basename "$APP" .app).zip"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "==> Sending it to Apple's notary (profile \"$NOTARY_PROFILE\"; this usually takes a few minutes)"
set +e
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee "$WORK/notary.txt"
RC=${PIPESTATUS[0]}
set -e
ID="$(sed -n 's/^ *id: *//p' "$WORK/notary.txt" | head -n 1)"
STATUS="$(sed -n 's/^ *status: *//p' "$WORK/notary.txt" | tail -n 1)"
if [ "$STATUS" != "Accepted" ]; then
  echo
  echo "The notary did not accept it (status: ${STATUS:-none}, notarytool exit $RC)." >&2
  if [ -n "$ID" ]; then
    echo "Its report:" >&2
    xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" 2>&1 | sed 's/^/    /' >&2 || true
  else
    echo "No submission id came back. If it says the profile was not found, or the credentials are wrong," >&2
    echo "run the store-credentials step in docs/signing.md again." >&2
  fi
  exit 1
fi
xcrun stapler staple "$APP" || die "stapling the ticket to the app failed"
xcrun stapler validate "$APP" >/dev/null || die "the stapled ticket does not validate"
echo "==> Notarized and stapled. Gatekeeper says:"
spctl --assess --type execute -vv "$APP" 2>&1 | sed 's/^/    /' || die "Gatekeeper does not accept the app (spctl)"
exit 0
