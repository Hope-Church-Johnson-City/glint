#!/bin/zsh
# Builds build/Glint.app. Signed with the Hope Church Developer ID when this
# Mac has it, so macOS keeps the Screen Recording permission across rebuilds;
# ad hoc otherwise. Override with SIGN_IDENTITY=…
#
#   scripts/build-app.sh             # build
#   scripts/build-app.sh --install   # and copy to /Applications, then open it
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Glint.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-macos27.0 \
  Sources/*.swift -o "$APP/Contents/MacOS/Glint"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

DEVELOPER_ID="Developer ID Application: Hope Church JC (TCAQTA64TB)"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning | grep -q "$DEVELOPER_ID"; then
    SIGN_IDENTITY=$DEVELOPER_ID
  else
    SIGN_IDENTITY=-
  fi
fi
SIGN=(codesign -f -s "$SIGN_IDENTITY")
[[ "$SIGN_IDENTITY" != "-" ]] && SIGN+=(--options runtime --timestamp)
"${SIGN[@]}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (signed: $SIGN_IDENTITY)"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'quit app "Glint"' 2>/dev/null || true
  rm -rf /Applications/Glint.app
  cp -R "$APP" /Applications/
  open /Applications/Glint.app
  echo "Installed to /Applications/Glint.app"
fi
