#!/bin/bash
# Tests, builds and publishes the version in project.yml as a GitHub release with a DMG.
# Usage:
#   scripts/release.sh NOTES.md [--dry-run|--draft|--package-only]
#   scripts/release.sh --publish-prepared [--draft]
#   scripts/release.sh --validate-only
#
# NOTES.md carries only the changes, Chinese first, then English.
# --package-only (also --prepare): test, sign and notarize; leave the release
#   package and its manifest in build/dist. A clean local commit can be prepared
#   before it is pushed. This mode does not create a tag or release.
# --publish-prepared: verify and publish that exact package without rebuilding,
#   signing or notarizing it again. --draft retains the draft behavior.
# --validate-only: unsigned universal build and build-for-testing only; it
#   neither launches the XCTest host nor accesses any signing credentials.
# --dry-run: sign and package into build/dry-run, without notarizing or publishing.
# Signing reads scripts/release.local.env (not committed), or the same variables
# from the environment: DEVELOPER_ID_P12, DEVELOPER_ID_P12_PASSWORD_ITEM
# (keychain service, defaults to TinySnip-p12), and for notarization NOTARY_KEY,
# NOTARY_KEY_ID, NOTARY_ISSUER (App Store Connect API key).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO_ROOT="$PWD"
fail() { echo "$*" >&2; exit 1; }
usage() {
  fail "usage: scripts/release.sh NOTES.md [--dry-run|--draft|--package-only] | --publish-prepared [--draft] | --validate-only"
}

NOTES=""
DRAFT=no
case "${1:-}" in
  --validate-only)
    [ "$#" -eq 1 ] || usage
    MODE=validate
    ;;
  --publish-prepared)
    [ "$#" -le 2 ] || usage
    case "${2:-}" in ""|--draft) ;; *) usage ;; esac
    MODE=publish-prepared
    [ "${2:-}" != --draft ] || DRAFT=yes
    ;;
  *)
    [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
    NOTES="$1"
    [ -f "$NOTES" ] || usage
    case "${2:-}" in
      "") MODE=release ;;
      --draft) MODE=release; DRAFT=yes ;;
      --prepare|--package-only) MODE=package ;;
      --dry-run) MODE=dry-run ;;
      *) usage ;;
    esac
    ;;
esac

[ -z "$(git status --porcelain)" ] || fail "uncommitted changes; commit them first"
BUILD_COMMIT="$(git rev-parse --verify 'HEAD^{commit}')"
VERSION="$(git show "$BUILD_COMMIT:project.yml" | sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p')"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "invalid MARKETING_VERSION in pinned project.yml"
TAG="v$VERSION"
BUILD_ROOT="$REPO_ROOT/build"
DIST="$BUILD_ROOT/dist"
[ "$MODE" != dry-run ] || DIST="$BUILD_ROOT/dry-run"
DMG="$DIST/TinySnip-$VERSION.dmg"
FINAL="$DIST/notes-$VERSION.md"
MANIFEST="$DIST/release-$VERSION.manifest"
hash_file() { shasum -a 256 "$1" | cut -d' ' -f1; }

require_publishable_commit() {
  [ -z "$(git status --porcelain)" ] || fail "uncommitted changes; commit them first"
  [ "$(git rev-parse --verify 'HEAD^{commit}')" = "$BUILD_COMMIT" ] ||
    fail "local HEAD has changed since selecting the build commit"
  local remote_main remote_tag origin
  origin="$(git remote get-url origin)" || fail "no origin remote"
  case "$origin" in
    https://github.com/*) origin="${origin#https://github.com/}" ;;
    git@github.com:*) origin="${origin#git@github.com:}" ;;
    ssh://git@github.com/*) origin="${origin#ssh://git@github.com/}" ;;
    *) fail "origin is not a supported GitHub remote" ;;
  esac
  GITHUB_REPO="${origin%.git}"
  [[ "$GITHUB_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
    fail "could not identify the GitHub repository for origin"
  remote_main="$(git ls-remote --exit-code origin refs/heads/main)" ||
    fail "could not verify origin/main"
  [ "$(printf '%s\n' "$remote_main" | awk '{print $1}')" = "$BUILD_COMMIT" ] ||
    fail "origin/main is not the tested commit $BUILD_COMMIT; no release created"
  remote_tag="$(git ls-remote --tags origin "refs/tags/$TAG")" ||
    fail "could not check origin for $TAG"
  if [ -n "$remote_tag" ] || gh release view "$TAG" --repo "$GITHUB_REPO" >/dev/null 2>&1; then
    fail "$TAG is already released; bump MARKETING_VERSION in project.yml"
  fi
}

publish_package() {
  local version commit dmg_hash notes_hash extra
  [ -f "$MANIFEST" ] && [ -f "$DMG" ] && [ -f "$FINAL" ] ||
    fail "no prepared $TAG package in $DIST; run --package-only first"
  [ "$(awk 'END {print NR}' "$MANIFEST")" = 1 ] || fail "invalid release manifest"
  IFS=$'\t' read -r version commit dmg_hash notes_hash extra < "$MANIFEST" ||
    fail "invalid release manifest"
  [[ "$version" = "$VERSION" && "$commit" = "$BUILD_COMMIT" && -z "$extra" &&
     "$dmg_hash" =~ ^[0-9a-f]{64}$ && "$notes_hash" =~ ^[0-9a-f]{64}$ ]] ||
    fail "prepared package does not match $TAG at $BUILD_COMMIT"
  [ "$(hash_file "$DMG")" = "$dmg_hash" ] || fail "prepared DMG checksum mismatch"
  [ "$(hash_file "$FINAL")" = "$notes_hash" ] || fail "prepared notes checksum mismatch"
  xcrun stapler validate "$DMG" >/dev/null || fail "prepared DMG has no valid stapled ticket"
  spctl --assess --type open --context context:primary-signature "$DMG" ||
    fail "Gatekeeper rejects the prepared DMG"

  # Recheck after the long preparation phase. Even if main moves just after
  # this check, the new release tag targets the immutable tested commit.
  require_publishable_commit
  if [ "$DRAFT" = yes ]; then
    gh release create "$TAG" "$DMG" --repo "$GITHUB_REPO" --target "$BUILD_COMMIT" --title "TinySnip $VERSION" --notes-file "$FINAL" --draft
  else
    gh release create "$TAG" "$DMG" --repo "$GITHUB_REPO" --target "$BUILD_COMMIT" --title "TinySnip $VERSION" --notes-file "$FINAL"
  fi
}

mkdir -p "$BUILD_ROOT"
LOCK="$BUILD_ROOT/.release-in-progress"
mkdir "$LOCK" || fail "another release operation is using $BUILD_ROOT"
RUN=""
KEYCHAIN=""
MOUNTED=no
VOLUME=""
cleanup() {
  if [ "$MOUNTED" = yes ] && ! hdiutil detach "$VOLUME" -quiet; then
    echo "Could not unmount $VOLUME; temporary files were preserved." >&2
    RUN=""
  fi
  if [ -n "$KEYCHAIN" ]; then security delete-keychain "$KEYCHAIN" 2>/dev/null || true; fi
  if [ -n "$RUN" ]; then rm -rf "$RUN"; fi
  rmdir "$LOCK"
}
trap cleanup EXIT

if [ "$MODE" = publish-prepared ]; then
  publish_package
  exit 0
fi

# Check early to avoid doing an entire release for the wrong branch/version.
# Packaging alone deliberately needs neither a push nor GitHub credentials.
if [ "$MODE" = release ]; then require_publishable_commit; fi

RUN="$(mktemp -d "$BUILD_ROOT/release-run.XXXXXX")"
SOURCE="$RUN/source"
mkdir -p "$SOURCE"
git archive "$BUILD_COMMIT" | tar -x -C "$SOURCE"
(cd "$SOURCE" && xcodegen generate >/dev/null)
PROJECT="$SOURCE/TinySnip.xcodeproj"
echo "Source: $BUILD_COMMIT ($TAG)"

if [ "$MODE" = validate ]; then
  xcodebuild -project "$PROJECT" -scheme TinySnip -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath "$RUN/test-build" CODE_SIGNING_ALLOWED=NO REGISTER_PRODUCT_WITH_LAUNCH_SERVICES=NO \
    build-for-testing >"$BUILD_ROOT/validate-test-build.log" 2>&1 ||
    { tail -40 "$BUILD_ROOT/validate-test-build.log"; fail "test compilation failed"; }
  xcodebuild -project "$PROJECT" -scheme TinySnip -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$RUN/unsigned" ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    REGISTER_PRODUCT_WITH_LAUNCH_SERVICES=NO build >"$BUILD_ROOT/validate-release.log" 2>&1 ||
    { tail -40 "$BUILD_ROOT/validate-release.log"; fail "unsigned Release build failed"; }
  archs="$(lipo -archs "$RUN/unsigned/Build/Products/Release/TinySnip.app/Contents/MacOS/TinySnip")"
  [ "$(printf '%s\n' "$archs" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] ||
    fail "unsigned build is not universal"
  echo "Universal unsigned app and XCTest bundle compiled; no tests were run."
  exit 0
fi

echo "Testing…"
xcodebuild -project "$PROJECT" -scheme TinySnip -derivedDataPath "$RUN/test-build" \
  -resultBundlePath "$RUN/tests.xcresult" -parallel-testing-enabled NO test \
  >"$BUILD_ROOT/release-test.log" 2>&1 ||
  { tail -40 "$BUILD_ROOT/release-test.log"; fail "tests failed (build/release-test.log)"; }
xcrun xcresulttool get test-results summary --path "$RUN/tests.xcresult" --compact \
  >"$BUILD_ROOT/release-test-summary.json"
PASSED="$(plutil -extract passedTests raw -o - "$BUILD_ROOT/release-test-summary.json")"
FAILED="$(plutil -extract failedTests raw -o - "$BUILD_ROOT/release-test-summary.json")"
SKIPPED="$(plutil -extract skippedTests raw -o - "$BUILD_ROOT/release-test-summary.json")"
[ "$PASSED" -gt 0 ] && [ "$FAILED" -eq 0 ] && [ "$SKIPPED" -eq 0 ] ||
  fail "expected a nonempty passing, unskipped test suite; see build/release-test-summary.json"
echo "Executed $PASSED tests, $FAILED failed, $SKIPPED skipped."

# Validation and the full test gate can fail without ever reading signing credentials.
[ ! -f scripts/release.local.env ] || source scripts/release.local.env
: "${DEVELOPER_ID_P12:?set DEVELOPER_ID_P12 (see the top of this script)}"
if [ "$MODE" != dry-run ]; then
  : "${NOTARY_KEY:?set NOTARY_KEY}" "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}" "${NOTARY_ISSUER:?set NOTARY_ISSUER}"
fi
materialize() {
  [ -f "$1" ] || fail "missing $1"
  brctl download "$1" >/dev/null 2>&1 || true
  for _ in $(seq 30); do head -c1 "$1" >/dev/null 2>&1 && return; sleep 1; done
  fail "could not read $1"
}
materialize "$DEVELOPER_ID_P12"
if [ "$MODE" != dry-run ]; then materialize "$NOTARY_KEY"; fi
P12_PASSWORD="$(security find-generic-password -s "${DEVELOPER_ID_P12_PASSWORD_ITEM:-TinySnip-p12}" -a "$USER" -w)" \
  || fail "no keychain password item ${DEVELOPER_ID_P12_PASSWORD_ITEM:-TinySnip-p12}"
# The temporary keychain is not added to the user's keychain search list.
KEYCHAIN="$RUN/release-signing.keychain-db"
KEYCHAIN_PASSWORD="$(uuidgen)"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$DEVELOPER_ID_P12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null || fail "could not import signing identity"
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
unset P12_PASSWORD
IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" | awk '/"Developer ID Application:/ {print $2; exit}')"
[ -n "$IDENTITY" ] || fail "no Developer ID Application identity in $DEVELOPER_ID_P12"
sign() { codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp "$@"; }
notarize() {
  local log="$2" id
  xcrun notarytool submit "$1" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" \
    --wait --timeout 30m --output-format json >"$log" 2>&1 || true
  if ! grep -q '"status" *: *"Accepted"' "$log"; then
    cat "$log" >&2
    id="$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' "$log" | head -1)"
    [ -z "$id" ] || xcrun notarytool log "$id" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" >&2 || true
    fail "notarization of $1 was not accepted"
  fi
}
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
echo "Building $VERSION ($BUILD_NUMBER)…"
xcodebuild -project "$PROJECT" -scheme TinySnip -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$RUN/release" ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGNING_ALLOWED=NO REGISTER_PRODUCT_WITH_LAUNCH_SERVICES=NO \
  build >"$BUILD_ROOT/release-build.log" 2>&1 ||
  { tail -40 "$BUILD_ROOT/release-build.log"; fail "build failed (build/release-build.log)"; }
APP="$RUN/release/Build/Products/Release/TinySnip.app"
ENTITLEMENTS="$SOURCE/TinySnip/TinySnip.entitlements"
sign --options runtime --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict "$APP"
[ "$(lipo -archs "$APP/Contents/MacOS/TinySnip" | tr " " "\n" | sort | xargs)" = "arm64 x86_64" ] ||
  fail "binary is not universal (arm64 + x86_64)"
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] ||
  fail "Info.plist version is not $VERSION"
# The signed entitlements must be exactly the checked-in ones.
diff <(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -p - | sort) \
     <(plutil -p "$ENTITLEMENTS" | sort) >/dev/null || fail "signed entitlements differ from TinySnip.entitlements"

if [ "$MODE" != dry-run ]; then
  echo "Notarizing the app…"
  ditto -c -k --keepParent "$APP" "$RUN/notary-app.zip"
  notarize "$RUN/notary-app.zip" "$BUILD_ROOT/notary-app.json"
  xcrun stapler staple "$APP" >/dev/null
  spctl --assess --type execute "$APP" || fail "Gatekeeper rejects the app"
fi

echo "Packaging…"
# An explicit, per-run mountpoint cannot resolve to another TinySnip volume.
VOLUME="$RUN/TinySnip"
mkdir -p "$RUN/stage/.background" "$RUN/swift-module-cache" "$VOLUME"
ditto "$APP" "$RUN/stage/TinySnip.app"
ln -s /Applications "$RUN/stage/Applications"
for scale in 1 2; do
  swift -module-cache-path "$RUN/swift-module-cache" "$SOURCE/scripts/dmg_background.swift" "$RUN/background-$scale.png" "$scale"
done
tiffutil -cathidpicheck "$RUN/background-1.png" "$RUN/background-2.png" -out "$RUN/stage/.background/background.tiff" 2>/dev/null
hdiutil create -volname TinySnip -srcfolder "$RUN/stage" -fs HFS+ -format UDRW -ov "$RUN/rw.dmg" >/dev/null 2>&1
hdiutil attach -readwrite -noverify -noautoopen -nobrowse -mountpoint "$VOLUME" "$RUN/rw.dmg" >/dev/null 2>&1
MOUNTED=yes
[ -f "$VOLUME/.background/background.tiff" ] || fail "could not mount the DMG"
swift -module-cache-path "$RUN/swift-module-cache" "$SOURCE/scripts/dmg_dsstore.swift" "$VOLUME" ||
  fail "could not write the DMG layout"
hdiutil detach "$VOLUME" -quiet
MOUNTED=no
STAGED_DMG="$RUN/TinySnip-$VERSION.dmg"
hdiutil convert "$RUN/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$STAGED_DMG" >/dev/null 2>&1
[ -f "$STAGED_DMG" ] || fail "DMG was not created"
sign "$STAGED_DMG"
hdiutil verify "$STAGED_DMG" >/dev/null 2>&1 || fail "DMG verification failed"
if [ "$MODE" != dry-run ]; then
  echo "Notarizing the DMG…"
  notarize "$STAGED_DMG" "$BUILD_ROOT/notary-dmg.json"
  xcrun stapler staple "$STAGED_DMG" >/dev/null
  spctl --assess --type open --context context:primary-signature "$STAGED_DMG" || fail "Gatekeeper rejects the DMG"
fi

DMG_HASH="$(hash_file "$STAGED_DMG")"
STAGED_NOTES="$RUN/notes.md"
{
  cat "$NOTES"
  cat <<EOF

---

### 安装 / Install

需要 macOS 14 或更高版本，支持 Apple 芯片（M 系列）和 Intel Mac。下载 \`$(basename "$DMG")\`，打开后将 TinySnip 拖到“应用程序”文件夹。

Requires macOS 14 or later, on an Apple silicon (M-series) or Intel Mac. Download \`$(basename "$DMG")\`, open it and drag TinySnip into the Applications folder.
EOF
  if [ "$MODE" = dry-run ]; then
    printf '\n仅供验证：此版本已签名但未公证。 / Validation only: signed, but not notarized.\n'
  else
    printf '\n此版本已使用 Developer ID 签名并经过 Apple 公证。 / Developer ID signed and notarized by Apple.\n'
  fi
  printf '\nSource commit: `%s`\n\nSHA-256 (`%s`):\n`%s`\n' "$BUILD_COMMIT" "$(basename "$DMG")" "$DMG_HASH"
} >"$STAGED_NOTES"

# The manifest is data, never sourced. Write it last so a failed package cannot
# authorize uploading a new DMG or notes with an old release identity.
mkdir -p "$DIST"
rm -f "$MANIFEST"
mv -f "$STAGED_DMG" "$DMG"
mv -f "$STAGED_NOTES" "$FINAL"
if [ "$MODE" = dry-run ]; then
  echo "Dry run: $DMG"
  echo "Notes:   $FINAL"
  exit 0
fi
printf '%s\t%s\t%s\t%s\n' "$VERSION" "$BUILD_COMMIT" "$DMG_HASH" "$(hash_file "$FINAL")" >"$RUN/release.manifest"
mv -f "$RUN/release.manifest" "$MANIFEST"
echo "Prepared: $DMG"
echo "Manifest: $MANIFEST"
if [ "$MODE" = package ]; then exit 0; fi
publish_package
