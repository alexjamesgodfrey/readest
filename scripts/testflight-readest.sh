#!/usr/bin/env bash
# Build Alex's Readest fork as a signed App Store IPA and upload it to TestFlight.
#
# Runs on the Mac mini (installed as ~/bin/testflight-readest.sh; the copy in the
# fork at scripts/testflight-readest.sh is the source of truth).
#
# Usage: testflight-readest.sh [--no-pull] [--no-upload] [--build-number N]
#   --no-pull          build the checkout as it is (don't reset it to origin/alex-testflight)
#   --no-upload        stop after the signed IPA is exported and verified
#   --build-number N   CFBundleVersion to use (default: UTC yyyymmdd.HHMM, e.g. 20261213.2359)
#
# Needs an App Store Connect API key (Admin, or App Manager with access to
# cloud-managed distribution certificates):
#   ~/.appstoreconnect/asc.env                         ASC_KEY_ID=... and ASC_ISSUER_ID=...
#   ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8
#
# How signing works: the login keychain is locked in SSH sessions, so nothing is
# signed with local identities. Tauri builds an unsigned Release archive
# (aarch64-apple-ios), the app and its two extensions are ad-hoc signed with
# their entitlement files (so the App Store re-sign keeps the App Group), and
# `xcodebuild -exportArchive` signs it with cloud-managed distribution signing
# through the API key (-allowProvisioningUpdates). The IPA is checked (bundle
# IDs, versions, App Group on all three binaries) and then uploaded with altool.
#
# Exit codes: 0 ok, 2 API key missing, 3 checkout/setup problem, 4 build failed,
# 5 export (signing) failed, 6 IPA verification failed, 7 upload failed.
set -euo pipefail

BRANCH=alex-testflight
REPO="${READEST_REPO:-$HOME/src/readest}"
APP_DIR="$REPO/apps/readest-app"
APPLE_DIR="$APP_DIR/src-tauri/gen/apple"
OUT_ROOT="${READEST_OUT:-$HOME/src/readest-builds}"
ASC_DIR="${READEST_ASC_DIR:-$HOME/.appstoreconnect}"
ASC_ENV="$ASC_DIR/asc.env"
TEAM_ID=9F8XR7QHYM
BUNDLE_ID=com.alexgodfrey.readest
APP_GROUP=group.com.alexgodfrey.readest
XCODEGEN_BIN="$HOME/tools/xcodegen-dist/xcodegen/bin"
INIT_SHIMS="$HOME/tools/init-shims"

export PATH="$HOME/.local/share/vite-plus/bin:$HOME/.cargo/bin:$XCODEGEN_BIN:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
export CARGO_NET_GIT_FETCH_WITH_CLI=true CI=true
unset FORCE_COLOR

PULL=1 UPLOAD=1 BUILD_NUMBER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --no-pull) PULL=0 ;;
    --no-upload) UPLOAD=0 ;;
    --build-number) BUILD_NUMBER="${2:?--build-number needs a value}"; shift ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 64 ;;
  esac
  shift
done

say() { printf '\n==> %s\n' "$*"; }
die() { local code="$1"; shift; printf '\nERROR: %s\n' "$*" >&2; exit "$code"; }

# --- 1. API key -------------------------------------------------------------
say "Checking App Store Connect API key"
if [ ! -f "$ASC_ENV" ]; then
  die 2 "App Store Connect API key not set up: $ASC_ENV does not exist.
Create an API key in App Store Connect (Users and Access > Integrations > App Store
Connect API, role Admin), then on this Mac:
  mkdir -p ~/.appstoreconnect/private_keys
  mv AuthKey_<KEYID>.p8 ~/.appstoreconnect/private_keys/ && chmod 600 ~/.appstoreconnect/private_keys/AuthKey_<KEYID>.p8
  printf 'ASC_KEY_ID=<KEYID>\nASC_ISSUER_ID=<ISSUER-UUID>\n' > ~/.appstoreconnect/asc.env && chmod 600 ~/.appstoreconnect/asc.env"
fi
ASC_KEY_ID="$(sed -n 's/^[[:space:]]*\(export[[:space:]]*\)\{0,1\}ASC_KEY_ID=["'\'']\{0,1\}\([^"'\'' ]*\).*/\2/p' "$ASC_ENV" | tail -1)"
ASC_ISSUER_ID="$(sed -n 's/^[[:space:]]*\(export[[:space:]]*\)\{0,1\}ASC_ISSUER_ID=["'\'']\{0,1\}\([^"'\'' ]*\).*/\2/p' "$ASC_ENV" | tail -1)"
[ -n "$ASC_KEY_ID" ] || die 2 "ASC_KEY_ID is not set in $ASC_ENV"
[ -n "$ASC_ISSUER_ID" ] || die 2 "ASC_ISSUER_ID is not set in $ASC_ENV"
KEY_PATH="$ASC_DIR/private_keys/AuthKey_${ASC_KEY_ID}.p8"
[ -f "$KEY_PATH" ] || die 2 "API key file missing: $KEY_PATH (ASC_KEY_ID from $ASC_ENV)"
grep -q 'BEGIN PRIVATE KEY' "$KEY_PATH" || die 2 "$KEY_PATH does not look like a .p8 private key"
echo "key id $ASC_KEY_ID, key file present"

# --- 2. Checkout ------------------------------------------------------------
LOCK="$OUT_ROOT/.lock"
mkdir -p "$OUT_ROOT"
if ! mkdir "$LOCK" 2>/dev/null; then
  die 3 "another run holds $LOCK (remove it if no build is running)"
fi
restore_tracked() {
  # tauri's agvtool step rewrites tracked files (pbxproj, ShareExtension/Info.plist)
  git -C "$REPO" checkout -q -- apps/readest-app/src-tauri/gen/apple 2>/dev/null || true
}
cleanup() { restore_tracked; rmdir "$LOCK" 2>/dev/null || true; }
trap cleanup EXIT

[ -d "$REPO/.git" ] || die 3 "no checkout at $REPO (git clone -b $BRANCH https://github.com/alexjamesgodfrey/readest.git $REPO)"
cd "$REPO"
if [ "$PULL" = 1 ]; then
  say "Updating $REPO to origin/$BRANCH"
  git fetch -q origin "$BRANCH" || die 3 "git fetch failed"
  git checkout -q "$BRANCH" 2>/dev/null || git checkout -q -b "$BRANCH" "origin/$BRANCH"
  git reset -q --hard "origin/$BRANCH"
  git -c submodule.apps/readest-app/.claude/skills/gstack.update=none \
    submodule update -q --init --depth 50 || die 3 "submodule update failed"
fi
restore_tracked
echo "commit $(git log -1 --format='%h %s')"
if grep -q 'bilingify\|J5W48D69VR' "$APPLE_DIR/Readest.xcodeproj/project.pbxproj"; then
  die 3 "Readest.xcodeproj still has upstream bundle IDs/team; the fork's pbxproj is stale"
fi

say "Installing JS dependencies and vendor files"
cd "$APP_DIR"
pnpm install --frozen-lockfile --reporter=silent || die 3 "pnpm install failed"
[ -f public/vendor/pdfjs/pdf.worker.min.mjs ] || pnpm -s setup-vendors >/dev/null || die 3 "pnpm setup-vendors failed"
rustup target list --installed | grep -q '^aarch64-apple-ios$' || rustup target add aarch64-apple-ios

# Files `tauri ios init` generates (git-ignored): Sources/, Assets.xcassets, LaunchScreen,
# ReadestWidget/Info.plist. init also regenerates the pbxproj from project.yml without
# Externals/, so the committed pbxproj is restored afterwards. The shims stand in for
# libimobiledevice/cocoapods, which init insists on but the build doesn't use.
if [ ! -d "$APPLE_DIR/Sources/Readest" ] || [ ! -d "$APPLE_DIR/Assets.xcassets" ] || [ ! -f "$APPLE_DIR/ReadestWidget/Info.plist" ]; then
  say "Generating git-ignored Xcode files (tauri ios init)"
  command -v xcodegen >/dev/null || die 3 "xcodegen not found (expected in $XCODEGEN_BIN)"
  PATH="$INIT_SHIMS:$PATH" pnpm -s tauri ios init --ci || die 3 "tauri ios init failed"
  restore_tracked
fi
# Base app Info.plist (git-ignored; tauri merges src-tauri/Info-ios.plist into it and
# agvtool sets the versions). Rewritten every run so it never carries stale values.
cat > "$APPLE_DIR/Readest_iOS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$(PRODUCT_NAME)</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.0.0</string>
	<key>CFBundleVersion</key>
	<string>0</string>
	<key>LSRequiresIPhoneOS</key>
	<true/>
	<key>UILaunchStoryboardName</key>
	<string>LaunchScreen</string>
	<key>UIRequiredDeviceCapabilities</key>
	<array>
		<string>arm64</string>
		<string>metal</string>
	</array>
	<key>UISupportedInterfaceOrientations</key>
	<array>
		<string>UIInterfaceOrientationPortrait</string>
		<string>UIInterfaceOrientationLandscapeLeft</string>
		<string>UIInterfaceOrientationLandscapeRight</string>
	</array>
	<key>UISupportedInterfaceOrientations~ipad</key>
	<array>
		<string>UIInterfaceOrientationPortrait</string>
		<string>UIInterfaceOrientationPortraitUpsideDown</string>
		<string>UIInterfaceOrientationLandscapeLeft</string>
		<string>UIInterfaceOrientationLandscapeRight</string>
	</array>
</dict>
</plist>
PLIST

# --- 3. Build (unsigned Release archive) -------------------------------------
if [ -z "$BUILD_NUMBER" ]; then
  # yyyymmdd.HHMM (UTC): increases every minute, and keeps each component a small
  # integer (CFBundleVersion is up to three period-separated integers).
  BUILD_NUMBER="$(date -u +%Y%m%d).$((10#$(date -u +%H%M)))"
fi
VERSION="$(node -p "require('./package.json').version")"
# Extensions must carry the app's marketing version (they ship with 1.0).
for plist in "$APPLE_DIR/ShareExtension/Info.plist" "$APPLE_DIR/ReadestWidget/Info.plist"; do
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$plist"
done
OUT="$OUT_ROOT/$VERSION-$BUILD_NUMBER"
mkdir -p "$OUT"
LOG="$OUT/build.log"
say "Building Readest $VERSION ($BUILD_NUMBER) for aarch64-apple-ios, log: $LOG"
ARCHIVE="$APPLE_DIR/build/Readest_iOS.xcarchive"
rm -rf "$ARCHIVE"
# No APPLE_API_* in the environment: tauri would switch to its own signing path.
env -u APPLE_API_KEY -u APPLE_API_ISSUER -u APPLE_API_KEY_PATH \
  pnpm tauri ios build --target aarch64 --no-sign --archive-only \
    --config "{\"bundle\":{\"iOS\":{\"bundleVersion\":\"$BUILD_NUMBER\"}}}" >"$LOG" 2>&1 \
  || { tail -40 "$LOG" >&2; die 4 "tauri ios build failed (full log: $LOG)"; }
[ -d "$ARCHIVE" ] || die 4 "archive not found at $ARCHIVE"
mv "$ARCHIVE" "$OUT/Readest.xcarchive"
ARCHIVE="$OUT/Readest.xcarchive"
APP="$ARCHIVE/Products/Applications/Readest.app"

# Ad-hoc sign with the entitlement files so the export re-sign keeps the App Group
# (unsigned binaries get a minimal entitlement set without it). Extensions first,
# then the app, so its seal covers them.
say "Attaching entitlements (ad-hoc) before export"
adhoc() { codesign --force --sign - --timestamp=none --generate-entitlement-der --entitlements "$2" "$1" >/dev/null 2>&1 || die 4 "ad-hoc signing $1 failed"; }
adhoc "$APP/PlugIns/ShareExtension.appex" "$APPLE_DIR/ShareExtension/ShareExtension.entitlements"
adhoc "$APP/PlugIns/ReadestWidget.appex" "$APPLE_DIR/ReadestWidget/ReadestWidget.entitlements"
adhoc "$APP" "$APPLE_DIR/Readest_iOS/Readest_iOS.entitlements"

# --- 4. Export signed IPA ----------------------------------------------------
say "Exporting signed App Store IPA (cloud signing via API key)"
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>teamID</key><string>$TEAM_ID</string>
	<key>signingStyle</key><string>automatic</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" >"$OUT/export.log" 2>&1 \
  || { grep -E 'error|Error|failed' "$OUT/export.log" | tail -20 >&2; die 5 "xcodebuild -exportArchive failed (full log: $OUT/export.log)"; }
IPA="$(ls "$OUT"/export/*.ipa 2>/dev/null | head -1)"
[ -n "$IPA" ] || die 5 "export produced no .ipa (see $OUT/export.log)"

# --- 5. Verify ---------------------------------------------------------------
say "Verifying $IPA"
V="$(mktemp -d)"
unzip -q "$IPA" -d "$V"
VAPP="$V/Payload/Readest.app"
bad=0
check() { # path expected-bundle-id
  local bin="$1" want="$2" id ver short ent
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bin/Info.plist")"
  ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bin/Info.plist")"
  short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bin/Info.plist")"
  ent="$(codesign -d --entitlements - --xml "$bin" 2>/dev/null || true)"
  printf '  %-45s %s (%s)' "$id" "$short" "$ver"
  [ "$id" = "$want" ] || { printf '  WRONG bundle id, expected %s' "$want"; bad=1; }
  [ "$ver" = "$BUILD_NUMBER" ] || { printf '  WRONG build number'; bad=1; }
  if printf '%s' "$ent" | grep -q "$APP_GROUP"; then printf '  app group ok'; else printf '  MISSING %s' "$APP_GROUP"; bad=1; fi
  printf '%s' "$ent" | grep -A1 'get-task-allow' | grep -q '<true/>' && { printf '  get-task-allow=true (not a distribution signature)'; bad=1; }
  printf '%s' "$ent" | grep -q 'associated-domains' && { printf '  has associated-domains (upstream web.readest.com app link)'; bad=1; }
  [ "$short" = "$VERSION" ] || { printf '  WRONG marketing version'; bad=1; }
  echo
}
check "$VAPP" "$BUNDLE_ID"
check "$VAPP/PlugIns/ShareExtension.appex" "$BUNDLE_ID.ShareExtension"
check "$VAPP/PlugIns/ReadestWidget.appex" "$BUNDLE_ID.ReadestWidget"
codesign -dvv "$VAPP" 2>&1 | grep -E '^Authority=|^TeamIdentifier=' | head -2 | sed 's/^/  /'
codesign --verify --deep --strict "$VAPP" || bad=1
rm -rf "$V"
[ "$bad" = 0 ] || die 6 "IPA verification failed; not uploading ($IPA)"

# Keep the IPA and logs; drop the archive and older builds to save disk.
rm -rf "$ARCHIVE"
ls -1dt "$OUT_ROOT"/*/ 2>/dev/null | tail -n +4 | while read -r d; do rm -rf "$d"; done

if [ "$UPLOAD" = 0 ]; then
  say "Done (no upload): $IPA"
  exit 0
fi

# --- 6. Upload ---------------------------------------------------------------
say "Uploading to App Store Connect"
set +e
xcrun altool --upload-app -f "$IPA" --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID" \
  --p8-file-path "$KEY_PATH" --output-format normal --show-progress 2>&1 | tee "$OUT/upload.log"
rc=${PIPESTATUS[0]}
set -e
[ "$rc" = 0 ] || die 7 "altool upload failed (exit $rc, log: $OUT/upload.log)"
say "Uploaded Readest $VERSION ($BUILD_NUMBER). It appears in TestFlight after Apple finishes processing."
