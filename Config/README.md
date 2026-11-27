# Config

- `Info.plist`: extra Info.plist keys merged with the generated ones (`NSUbiquitousContainers` for iCloud Drive).
- `masterpass.entitlements`: iCloud Drive (`CloudDocuments`) entitlement for container `iCloud.net.zifx.masterpass`,
  wired into the `masterpass` target via `CODE_SIGN_ENTITLEMENTS` in `masterpass.xcodeproj/project.xcproj`.

Requirements for signing with iCloud Drive enabled:

1. Use a paid Apple Developer Program account (`DEVELOPMENT_TEAM`).
2. In the Apple Developer portal, enable **iCloud** for App ID `net.zifx.masterpass` and associate the
   iCloud container `iCloud.net.zifx.masterpass`.

If building with a free (Personal Team) account that cannot sign iCloud capabilities, remove
`CODE_SIGN_ENTITLEMENTS` from `masterpass.xcodeproj/project.xcproj`; WebDAV backup and local export
remain unaffected.
