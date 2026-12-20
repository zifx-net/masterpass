<p align="center">
  <img src="./.github/assets/icon.svg" alt="MasterPass" width="112" height="112">
</p>

<h1 align="center">MasterPass</h1>

<p align="center">
  <strong>English</strong> ·
  <a href="./README.zh-CN.md">简体中文</a> ·
  <a href="./README.zh-TW.md">繁體中文</a> ·
  <a href="./README.ja.md">日本語</a> ·
  <a href="./README.ko.md">한국어</a>
</p>

> **License: GNU General Public License v3.0 (GPLv3)**
>
> MasterPass is **open-source software** licensed under the [GNU GPLv3](./LICENSE) so anyone can audit the code, compile it locally, and verify that official App Store releases match this public source code with no hidden functionality or backdoors.
>
> - **Official App Store Builds**: As the sole copyright holder (`Copyright (c) 2026 zoxzng (zifx.net)`), the author publishes official signed builds on the Apple App Store to fund ongoing development and maintenance.
> - **Copyleft Notice**: Any redistribution or derivative work of the source code must comply with [GPLv3](./LICENSE) (including disclosing complete corresponding source code under GPLv3). Third parties may **not** publish GPLv3 builds to the Apple App Store without separate authorization from the author.
> - **Contact**: `zox@zifx.net`

---

## About MasterPass

MasterPass is a **completely offline** password and digital-asset vault for iOS:

- **No Cloud Account / Zero Telemetry**: All data stays locally in `vault.mpdb` and the iOS Keychain. Network access is never requested unless you explicitly enable one-way encrypted backup or restore via iCloud Drive / WebDAV.
- **Strong Cryptography**: Argon2id + Secret Key two-factor key derivation, HKDF domain-separated subkeys, AES-256-GCM authenticated encryption, fixed-size 540 B HMAC-blinded chunks with decoy blocks (hiding SQLite payload sizes and metadata fingerprints).
- **Core Features**: Password manager, TOTP 2FA authenticator, multi-chain crypto wallet (HD mnemonic / private key / watch address), encrypted notes, password generator, and timestamped encrypted backup/restore.

---

## Brand & Asset Copyright Notice

All copyright, trademark, and brand rights to the following assets are **exclusively reserved by the author** and are **NOT** licensed with the source code:

- The App Icon (`AppIcon`) and shield-keyhole brand mark (`BrandMark`)
- The **MasterPass** name and associated branding
- Promotional copy, App Store screenshots, showcase graphics, and marketing materials

Even when compiling or redistributing modified source code under GPLv3, you may not redistribute anything using the MasterPass name, icon, or brand assets.

---

## Repository Policy (No Pull Requests)

- **Pull Requests Disabled**: To keep every release strictly audited, traceable to official App Store builds, and maintained under sole copyright ownership, this repository does **not** accept external Pull Requests. See [CONTRIBUTING.md](./CONTRIBUTING.md).
- **Issues Welcome**: Bug reports, security feedback, and feature suggestions are welcome via GitHub Issues.

---

## Transparent CI Builds & Verification

Every official App Store release is built, tested, attested, and uploaded directly to App Store Connect by public **GitHub Actions** ([`.github/workflows/release.yml`](./.github/workflows/release.yml)) from an immutable release tag—with no manual binary handling in between.

1. **Inspect Public CI & SLSA Attestation**: Review the GitHub Actions run log for the release tag and verify its cryptographically signed build provenance under the repository's **Attestations** tab (or via `gh attestation verify`) against the pre-upload `.ipa` SHA-256 published in the GitHub Release.
2. **In-App Build Provenance**: Open MasterPass → **Settings** → **About** to confirm the marketing version, Build number, compile-time injected Git Commit hash (tap to copy), and matching Git Tag / Release link.
