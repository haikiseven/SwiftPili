#!/usr/bin/env bash
set -euo pipefail

# Local zero-Actions publisher for SwiftPili unsigned Release IPA + altsource.json.
# Usage:
#   ./scripts/publish-nightly-local.sh [nightly|nightly-develop|vX.Y.Z]

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

RELEASE_TAG="${1:-nightly}"
REPO_SLUG="${REPO_SLUG:-haikiseven/SwiftPili}"
BUILD_CONFIG="${BUILD_CONFIG:-Release}"

if [[ "$RELEASE_TAG" == "nightly" ]]; then
  IPA_NAME="SwiftPili.ipa"
elif [[ "$RELEASE_TAG" == "nightly-develop" ]]; then
  IPA_NAME="SwiftPili-nightly-develop.ipa"
else
  IPA_NAME="SwiftPili-${RELEASE_TAG}.ipa"
fi

echo "==> Generating Xcode project via xcodegen..."
xcodegen generate

echo "==> Archiving unsigned ${BUILD_CONFIG} iOS build..."
rm -rf build/SwiftPili.xcarchive build/Payload "build/${IPA_NAME}" "build/${IPA_NAME}.sha256" build/altsource.json
xcodebuild archive \
  -project SwiftPili.xcodeproj \
  -scheme SwiftPili \
  -configuration "$BUILD_CONFIG" \
  -derivedDataPath "build/DerivedData-${BUILD_CONFIG}" \
  -archivePath build/SwiftPili.xcarchive \
  -destination 'generic/platform=iOS' \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM="" \
  VALIDATE_PRODUCT=NO \
  -quiet

echo "==> Normalizing embedded framework CFBundleIdentifiers..."
find build/SwiftPili.xcarchive -name "*.framework" -type d | while IFS= read -r fw; do
  plist="${fw}/Info.plist"
  [ -f "$plist" ] || continue
  bid=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist" 2>/dev/null || true)
  [ -n "$bid" ] || continue
  fixed=$(echo "$bid" | tr '_' '-')
  if [ "$bid" != "$fixed" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $fixed" "$plist"
  fi
done

APP_BUNDLE="build/SwiftPili.xcarchive/Products/Applications/SwiftPili.app"
mkdir -p build/Payload
cp -R "$APP_BUNDLE" build/Payload/
(cd build && /usr/bin/zip -qry "$IPA_NAME" Payload && shasum -a 256 "$IPA_NAME" > "${IPA_NAME}.sha256")
rm -rf build/Payload

FULL_SHA="$(git rev-parse HEAD)"
SHORT_SHA="$(git rev-parse --short HEAD)"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Info.plist" 2>/dev/null || echo '1.0.0')"
BUILD_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
XCODE_VER="$(xcodebuild -version | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
IPA_SIZE="$(du -sh "build/${IPA_NAME}" | awk '{print $1}')"
IPA_BYTES="$(wc -c < "build/${IPA_NAME}" | tr -d ' ')"
IPA_SHA256="$(awk '{print $1}' "build/${IPA_NAME}.sha256")"

RECENT_LOG="$(git log -n 8 --pretty=format:'- %h %s')"
python3 ./scripts/generate-altsource.py \
  --output build/altsource.json \
  --repo "$REPO_SLUG" \
  --version "$APP_VERSION" \
  --build-version "$(git rev-list --count HEAD)" \
  --commit "$SHORT_SHA" \
  --download-url "https://github.com/${REPO_SLUG}/releases/download/${RELEASE_TAG}/${IPA_NAME}" \
  --size "$IPA_BYTES" \
  --sha256 "$IPA_SHA256" \
  --date "$BUILD_DATE" \
  --changelog "$RECENT_LOG" \
  --source-url "https://github.com/${REPO_SLUG}/releases/download/nightly/altsource.json"

{
  echo "### Build Info"
  echo "- **Version**: \`${APP_VERSION}\`"
  echo "- **Configuration**: \`${BUILD_CONFIG}\`"
  echo "- **Commit**: \`${SHORT_SHA}\` (\`${FULL_SHA}\`)"
  echo "- **Built at**: \`${BUILD_DATE}\`"
  echo "- **Toolchain**: \`${XCODE_VER}\`"
  echo "- **Size**: \`${IPA_SIZE}\`"
  echo "- **SHA-256** (\`${IPA_NAME}\`): \`${IPA_SHA256}\`"
  echo ""
  echo "> Unsigned ${BUILD_CONFIG} IPA for sideloading (TrollStore, SideStore, AltStore, Feather, Sideloadly)."
  echo ""
  echo "### Recent Commits"
  git log -n 12 --pretty=format:'- `%h` %s'
  echo ""
} > build/release-notes.md

echo "==> Publishing ${RELEASE_TAG} to ${REPO_SLUG}..."
if [[ "$RELEASE_TAG" == "nightly" || "$RELEASE_TAG" == "nightly-develop" ]]; then
  if gh release view "$RELEASE_TAG" -R "$REPO_SLUG" >/dev/null 2>&1; then
    gh release delete "$RELEASE_TAG" -R "$REPO_SLUG" --yes --cleanup-tag
  else
    gh api -X DELETE "repos/${REPO_SLUG}/git/refs/tags/${RELEASE_TAG}" >/dev/null 2>&1 || true
  fi
  TITLE="SwiftPili Nightly (${SHORT_SHA})"
  if [[ "$RELEASE_TAG" == "nightly-develop" ]]; then
    TITLE="SwiftPili Test Nightly (${SHORT_SHA} / ${BUILD_CONFIG})"
  fi
  gh release create "$RELEASE_TAG" "build/${IPA_NAME}" "build/${IPA_NAME}.sha256" build/altsource.json \
    -R "$REPO_SLUG" \
    --target "$FULL_SHA" \
    --title "$TITLE" \
    --notes-file build/release-notes.md \
    --prerelease \
    --latest=false
else
  gh release create "$RELEASE_TAG" "build/${IPA_NAME}" "build/${IPA_NAME}.sha256" build/altsource.json \
    -R "$REPO_SLUG" \
    --target "$FULL_SHA" \
    --title "SwiftPili ${RELEASE_TAG}" \
    --notes-file build/release-notes.md \
    --latest
fi

echo "==> Published ${RELEASE_TAG} (${IPA_SIZE}, sha256=${IPA_SHA256})"
