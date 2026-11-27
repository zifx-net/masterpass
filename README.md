# MasterPass

**English** | [简体中文](./README.zh-CN.md)

> **⚠️ Important License Notice (Source-Available · Not Open Source)**
>
> This repository is **Source-Available** software and is **NOT Open Source** as defined by the Open Source Initiative (OSI).
> The source code is published for **transparency and independent auditability** — allowing users to review the code and verify that official App Store releases match this public source code with no hidden functionality or backdoors.
>
> This project is offered under a **dual-licensing model**. Every user must choose one of the following:
> 1. **Non-Commercial Free License**: Strictly for personal learning, research, private self-use, and private non-commercial modifications. See [LICENSE-NONCOMMERCIAL.txt](./LICENSE-NONCOMMERCIAL.txt).
> 2. **Commercial License**: Any commercial use (including App Store/third-party distribution, enterprise/organizational deployment, monetization via IAP/ads, paid or course-bundled distribution) requires **prior written email authorization from the author**. See [LICENSE-COMMERCIAL.md](./LICENSE-COMMERCIAL.md).
>
> **Commercial Licensing Contact**: `harido@zifx.net`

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

Even when compiling or modifying the source code privately under the Non-Commercial License, you may not redistribute anything using the MasterPass name, icon, or brand assets.

---

## Repository Policy (No Pull Requests)

- **Pull Requests Disabled**: To keep every release strictly audited and traceable to official App Store builds, this repository does **not** accept external Pull Requests. See [CONTRIBUTING.md](./CONTRIBUTING.md).
- **Issues Welcome**: Bug reports, security feedback, and feature suggestions are welcome via GitHub Issues.

---

## Version Map (App Store ↔ Git Tag)

Every official App Store release maps strictly to an immutable Annotated Tag on `main` and a corresponding GitHub Release containing the exact build environment, build command, and unsigned main Mach-O SHA-256 checksum:

| App Store Version | Build | Git Tag | Commit | Status |
| :--- | :---: | :---: | :---: | :--- |
| `1.0.0` | `1` | [`v1.0.0`](https://github.com/OWNER/masterpass/releases/tag/v1.0.0) | _Pending_ | 🚧 Preparing |

> Note: Replace `OWNER` in docs and `BuildProvenance.swift` with your official GitHub account before tagging the first public release. Published tags are permanently immutable and must never be overwritten or rewritten.

---

## Reproducible Builds & Independent Verification

### 1. In-App Build Provenance
Open MasterPass → **Settings** → **About** to view this installation's provenance and verification info directly:
- Marketing version and Build number
- Compile-time injected Git Commit hash (tap to copy)
- Direct links to the matching Git Tag / Release and source repository

### 2. Local Build & Mach-O SHA-256 Verification
Because Apple re-signs `.ipa` packages for App Store distribution, raw `.ipa` hashes differ. MasterPass uses **signature-stripped main Mach-O SHA-256 comparison**:

```bash
# 1. Check out the target release tag (e.g. v1.0.0)
git checkout v1.0.0

# 2. Build using the exact macOS / Xcode / iOS SDK environment listed in the GitHub Release
./scripts/build-and-hash.sh

# 3. Strip Apple's signature from an obtained IPA and compute its main Mach-O SHA-256
./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
```

> **Notes**:
> - Local compilation for verification only confirms that the binary contains no extra code outside this repository; it does **not** grant any right to redistribute or commercially publish the app.
> - Different Xcode, Swift, or iOS SDK versions produce different compiler outputs; match the exact toolchain listed in the corresponding GitHub Release.
