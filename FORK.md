# Alex's Readest fork (personal TestFlight builds)

Branch `alex-testflight`, based on upstream release v0.12.26. Changes, iOS only:

- App ID `com.alexgodfrey.readest` (+ `.ShareExtension`, `.ReadestWidget`), team `9F8XR7QHYM`,
  app group `group.com.alexgodfrey.readest` (entitlements and the two Swift `suiteName`s).
- Entitlements reduced to the app group: Sign in with Apple, iCloud, CarPlay and the
  `web.readest.com` associated domain belong to upstream's team and accounts. This copy is
  used with a self-hosted OPDS catalog and KOReader sync.
- `ITSAppUsesNonExemptEncryption = false` (only standard HTTPS), so TestFlight builds don't ask.

Build and upload: `scripts/testflight-readest.sh` on the Mac mini (see books stack README on wink).
Upstream: https://github.com/readest/readest (AGPL-3.0).
