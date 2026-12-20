<p align="center">
  <img src="./.github/assets/icon.svg" alt="MasterPass" width="112" height="112">
</p>

<h1 align="center">MasterPass</h1>

<p align="center">
  <a href="./README.md">English</a> ·
  <strong>简体中文</strong> ·
  <a href="./README.zh-TW.md">繁體中文</a> ·
  <a href="./README.ja.md">日本語</a> ·
  <a href="./README.ko.md">한국어</a>
</p>

> **开源协议：GNU General Public License v3.0（GPLv3）**
>
> MasterPass 是基于 [GNU GPLv3](./LICENSE) 协议发布的**开源软件**。源码完全公开，便于独立安全审计、本地自行编译，以及核验 App Store 官方正式包与公开源码的一致性，证明不包含隐藏功能或后门。
>
> - **官方 App Store 分发**：作为本项目的唯一著作权人（`Copyright (c) 2026 zoxzng (zifx.net)`），作者在 Apple App Store 提供官方签名付费版本，用于支持项目的长期开发与维护。
> - **Copyleft 提示**：任何对本源码的二次分发或衍生作品均须严格遵守 [GPLv3](./LICENSE)（包括以 GPLv3 公开全部对应源码）；未经作者另行授权，第三方不得将基于 GPLv3 的构建包上架 Apple App Store。
> - **联系邮箱**：`zox@zifx.net`

---

## 关于 MasterPass

MasterPass 是一款面向 iOS 的**完全离线**密码与数字资产保险库：

- **零云端账号 / 零第三方遥测**：所有数据仅保存在本机 `vault.mpdb` 与 iOS 钥匙串中，默认完全离线且不请求联网权限；仅在你主动启用 iCloud 云盘 / WebDAV 备份或恢复时才访问网络。
- **高强度密码学设计**：Argon2id + Secret Key 双因子密钥派生、HKDF 域分离多子密钥、AES-256-GCM 认证加密、定长 540 B HMAC 盲化分片表与诱饵块（消除 SQLite 密文长度与元数据指纹）。
- **核心功能**：密码管理、TOTP 两步验证码、多链加密钱包（HD 助记词 / 私钥 / 观察地址）、加密笔记、密码生成器、时间戳防覆盖加密备份与 iCloud 一键恢复。

---

## 品牌与素材版权声明

以下资产的**全部版权与商标权利归作者独占保留，不随源码许可开放**：

- App 图标（`AppIcon`）与盾牌锁孔品牌标识（`BrandMark`）
- App 名称 **MasterPass** 及相关品牌命名
- 宣传文案、应用商店截图、界面展示素材与市场推广材料

即使在遵守 GPLv3 许可的前提下自编译或分发衍生源码，亦不得使用上述品牌名称与图标对外分发。

---

## 仓库协作规则（不接受 PR）

- **Pull Request 已关闭**：为保持完整审计链条与单一著作权人身份，本仓库不接受外部代码提交（PR），详见 [CONTRIBUTING.md](./CONTRIBUTING.md)。
- **欢迎提交 Issue**：如发现安全隐患、Bug 或有功能建议，请通过 GitHub Issues 反馈。

---

## 透明 CI 构建与核验

每个官方 App Store 正式版本均由公开 **GitHub Actions**（[`.github/workflows/release.yml`](./.github/workflows/release.yml)）基于不可变 Git Tag 自动完成测试、打包、签发来源证明并直传 App Store Connect，全流程公开可审计、无人中途经手替换安装包。

1. **查看公开 CI 与 SLSA 构建证明**：在对应 Git Tag 的 GitHub Release 中核对公开 Actions 构建日志与上传前 `.ipa` SHA-256，并在仓库 **Attestations** 页面（或通过 `gh attestation verify`）校验密码学构建来源证明。
2. **App 内构建溯源**：打开 MasterPass → **设置** → **关于**，核对当前安装包的对外版本号、Build 号、编译注入的 Git Commit 哈希（轻点可拷贝）以及对应的 Git Tag 发布页链接。
