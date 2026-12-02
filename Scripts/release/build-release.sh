#!/usr/bin/env bash
# Builds a Release Pilothouse.app locally, packages it as a .zip and a .dmg for GitHub Releases, and writes the Homebrew cask.
#
#   Scripts/release/build-release.sh [version]
#
# Without a Developer ID the app is ad-hoc signed (users run the `xattr` step from the README).
# With one, set SIGN_IDENTITY="Developer ID Application: …" and NOTARY_PROFILE=<notarytool keychain profile>
# (created once with `xcrun notarytool store-credentials`) to sign, notarize and staple.
set -euo pipefail
cd "$(dirname "$0")/../.."

VERSION="${1:-$(grep -m1 'MARKETING_VERSION' project.yml | sed -E 's/.*"(.*)".*/\1/')}"
OUT="build/release"
DD="build/release-dd"
APP="$DD/Build/Products/Release/Pilothouse.app"
ZIP="$OUT/Pilothouse-$VERSION.zip"

rm -rf "$OUT" && mkdir -p "$OUT"
command -v xcodegen >/dev/null && xcodegen generate --quiet

SIGN_ARGS=(CODE_SIGN_IDENTITY="${SIGN_IDENTITY:--}" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="${TEAM_ID:-}")
[[ -n "${SIGN_IDENTITY:-}" ]] && SIGN_ARGS+=(OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime")

echo "▸ Building Pilothouse $VERSION (Release)"
xcodebuild -project Pilothouse.xcodeproj -scheme Pilothouse -configuration Release \
  -derivedDataPath "$DD" MARKETING_VERSION="$VERSION" "${SIGN_ARGS[@]}" build | grep -E "error:|BUILD" || true
[[ -d "$APP" ]] || { echo "Build failed"; exit 1; }

codesign --verify --deep --strict "$APP" && echo "▸ Signature OK ($(codesign -dv "$APP" 2>&1 | grep -m1 Authority || echo ad-hoc))"

ditto -c -k --keepParent "$APP" "$ZIP"

if [[ -n "${SIGN_IDENTITY:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  echo "▸ Notarizing"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
fi

# Disk image: the app next to an Applications shortcut, to drag and drop.
DMG="$OUT/Pilothouse-$VERSION.dmg"
STAGE="$OUT/dmg"
rm -rf "$STAGE" && mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Pilothouse.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Pilothouse $VERSION" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" >/dev/null
rm -rf "$STAGE"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
  [[ -n "${NOTARY_PROFILE:-}" ]] && xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait && xcrun stapler staple "$DMG"
fi
echo "▸ $DMG ($(du -h "$DMG" | cut -f1))"

SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -e "s/{{VERSION}}/$VERSION/g" -e "s/{{SHA256}}/$SHA/g" Scripts/release/pilothouse.rb.template > "$OUT/pilothouse.rb"

echo "▸ $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "  sha256 $SHA"
echo "▸ Cask written to $OUT/pilothouse.rb (copy it to the tap's Casks/ folder)"
