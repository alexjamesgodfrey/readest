# Alex's Readest fork (personal TestFlight builds)

Branch `alex-testflight`, based on upstream release v0.12.26. Changes, iOS only:

- App ID `com.alexgodfrey.readest` (+ `.ShareExtension`, `.ReadestWidget`), team `9F8XR7QHYM`,
  app group `group.com.alexgodfrey.readest` (entitlements and the two Swift `suiteName`s).
- Entitlements reduced to the app group: Sign in with Apple, iCloud, CarPlay and the
  `web.readest.com` associated domain belong to upstream's team and accounts. This copy is
  used with a self-hosted OPDS catalog and KOReader sync.
- `ITSAppUsesNonExemptEncryption = false` (only standard HTTPS), so TestFlight builds don't ask.
- `Readest.xcodeproj/project.pbxproj` carries the same IDs (upstream's build uses the committed
  pbxproj as-is; Tauri doesn't re-run xcodegen). `scripts/{fix,verify}-ios-appstore-*.sh` use the
  fork's App Group.
- `src-tauri/tauri.ios.conf.json` drops the `https://web.readest.com` app link from the deep-link
  config, since the plugin would otherwise add `applinks:web.readest.com` to the entitlements at build time.

Build and upload: `scripts/testflight-readest.sh`, installed on the Mac mini as
`~/bin/testflight-readest.sh` (checkout `~/src/readest`). It needs an App Store Connect API key
(`~/.appstoreconnect/asc.env` with `ASC_KEY_ID`/`ASC_ISSUER_ID`, and
`~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8`); without it it exits 2. Flow: unsigned
Release archive via `tauri ios build --no-sign --archive-only` (build number = UTC `yyyymmdd.HHMM`),
ad-hoc signing with the entitlement files so the App Group survives, `xcodebuild -exportArchive`
with cloud signing through the API key, IPA checks, then `xcrun altool --upload-app`. Nothing is
signed with local identities because the login keychain is locked over SSH.

Upstream: https://github.com/readest/readest (AGPL-3.0).
