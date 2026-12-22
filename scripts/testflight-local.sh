#!/usr/bin/env bash
# Build, sign and upload CodeBypass to TestFlight from a Mac (no GitHub).
#   scripts/testflight-local.sh [build-number]
# One-time setup is in MAC-SETUP.md. Needs: Xcode, XcodeGen, the "Apple Distribution" certificate
# in the login keychain, the "Claudette App Store" profile installed, and the App Store Connect
# API key at ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8.
# Settings come from ~/.codebypass-signing (not in the repo):
#   APPLE_TEAM_ID=...   ASC_KEY_ID=...   ASC_ISSUER_ID=...
set -euo pipefail
cd "$(dirname "$0")/.."
source "$HOME/.codebypass-signing"
: "${APPLE_TEAM_ID:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}"
KEY="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
[ -f "$KEY" ] || { echo "Missing $KEY"; exit 1; }

# Build numbers must keep rising. GitHub got to 25, so local builds start at 100 and count up.
COUNTER="$HOME/.codebypass-build-number"
BUILD="${1:-$(( $(cat "$COUNTER" 2>/dev/null || echo 99) + 1 ))}"
OUT="$(mktemp -d)"

xcodegen generate
set -o pipefail
xcodebuild archive -project Claudette.xcodeproj -scheme Claudette -destination 'generic/platform=iOS' \
  -archivePath "$OUT/Claudette.xcarchive" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  CL_PROFILE_APP="Claudette App Store" CL_PROFILE_WIDGET="Claudette Widget App Store" CURRENT_PROJECT_VERSION="$BUILD" \
  | tee "$OUT/archive.log" | grep -E "error|ARCHIVE|\*\*" || true
grep -q "ARCHIVE SUCCEEDED" "$OUT/archive.log" || { echo "Archive failed: see $OUT/archive.log"; exit 1; }

sed "s/TEAM_ID_PLACEHOLDER/${APPLE_TEAM_ID}/" Config-ci/ExportOptions.plist > "$OUT/ExportOptions.plist"
xcodebuild -exportArchive -archivePath "$OUT/Claudette.xcarchive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  | tee "$OUT/upload.log" | grep -E "error|Upload|EXPORT|\*\*" || true
grep -q "EXPORT SUCCEEDED" "$OUT/upload.log" || { echo "Upload failed: see $OUT/upload.log"; exit 1; }
echo "$BUILD" > "$COUNTER"
echo "Uploaded build $BUILD. It shows in TestFlight after Apple finishes processing (5 to 15 minutes)."
