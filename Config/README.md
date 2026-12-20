# Config

MasterPass supports two independent app channels from the same codebase via Xcode Build Configurations (`Debug` / `Release` for production, `BetaDebug` / `BetaRelease` for Beta):

- **Production (scheme `masterpass`, tag `vX.Y.Z` on `main`)**
  - Bundle ID: `net.zifx.masterpass`
  - Display Name: `MasterPass`
  - `Info.plist`: extra Info.plist keys (`NSUbiquitousContainers` → `iCloud.net.zifx.masterpass` shown as `MasterPass`)
  - `masterpass.entitlements`: iCloud Drive (`CloudDocuments`) entitlement for `iCloud.net.zifx.masterpass`

- **Beta (scheme `masterpass-beta`, tag `vX.Y.Z-beta.N` on `main`)**
  - Bundle ID: `net.zifx.masterpass.beta`
  - Display Name: `MasterPass Beta`
  - `Info-Beta.plist`: extra Info.plist keys (`NSUbiquitousContainers` → `iCloud.net.zifx.masterpass.beta` shown as `MasterPass Beta`)
  - `masterpass-beta.entitlements`: iCloud Drive (`CloudDocuments`) entitlement for `iCloud.net.zifx.masterpass.beta`

Requirements for signing with iCloud Drive enabled:

1. Use a paid Apple Developer Program account (`DEVELOPMENT_TEAM`).
2. In the Apple Developer portal, enable **iCloud** for each App ID and associate its matching iCloud container:
   - `net.zifx.masterpass` → `iCloud.net.zifx.masterpass`
   - `net.zifx.masterpass.beta` → `iCloud.net.zifx.masterpass.beta`

If building with a free (Personal Team) account that cannot sign iCloud capabilities, remove
`CODE_SIGN_ENTITLEMENTS` from `masterpass.xcodeproj/project.xcproj`; WebDAV backup and local export
remain unaffected.
