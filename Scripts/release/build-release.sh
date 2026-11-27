#!/usr/bin/env bash
# Builds a Release Pilothouse.app locally, zips it for GitHub Releases and writes the Homebrew cask.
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

SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
sed -e "s/{{VERSION}}/$VERSION/g" -e "s/{{SHA256}}/$SHA/g" Scripts/release/pilothouse.rb.template > "$OUT/pilothouse.rb"

echo "▸ $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "  sha256 $SHA"
echo "▸ Cask written to $OUT/pilothouse.rb (copy it to the tap's Casks/ folder)"
