# MasterPass

[English](./README.md) | **简体中文**

> **⚠️ 许可重要声明（Source-Available · 非开源）**
>
> 本仓库为 **Source-Available（源码可见）** 项目，**并非 OSI 定义的开源软件（Not Open Source）**。
> 源码公开的核心目的在于**透明与可审计**——让用户可以独立核查代码、验证 App Store 安装包与公开源码的一致性，证明不包含源码之外的私货或后门。
>
> 本项目采用**双许可模式**，任何使用者必须在以下两者中二选一：
> 1. **非商用免费许可**：仅限个人学习、研究、私人自用与非商用修改，详见 [LICENSE-NONCOMMERCIAL.txt](./LICENSE-NONCOMMERCIAL.txt)。
> 2. **商业授权许可**：任何商业用途（包括但不限于上架应用商店、企业/组织内部商用部署、内购/广告变现、付费或课程捆绑分发）均须**提前联系作者获取书面邮件授权**，详见 [LICENSE-COMMERCIAL.md](./LICENSE-COMMERCIAL.md)。
>
> **商业授权联系邮箱**：`harido@zifx.net`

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

即使在遵守非商用许可的前提下自编译或修改源码，亦不得使用上述品牌名称与图标对外分发。

---

## 仓库协作规则（不接受 PR）

- **Pull Request 已关闭**：本仓库不接受外部代码提交（PR），详见 [CONTRIBUTING.md](./CONTRIBUTING.md)。
- **欢迎提交 Issue**：如发现安全隐患、Bug 或有功能建议，请通过 GitHub Issues 反馈。

---

## 版本对照表（App Store ↔ Git Tag）

每个正式上架版本均严格对应 `main` 分支上一个不可变的 Annotated Tag 与 GitHub Release（含完整编译环境、编译命令及去签名主程序 Mach-O 的 SHA-256 核验值）：

| App Store 版本 | Build 号 | Git Tag | 对应 Commit | 上线状态 |
| :--- | :---: | :---: | :---: | :--- |
| `1.0.0` | `1` | [`v1.0.0`](https://github.com/OWNER/masterpass/releases/tag/v1.0.0) | _待发布_ | 🚧 准备中 |

> 注：请将本仓库文档及 `BuildProvenance.swift` 中的 `OWNER` 替换为正式 GitHub 账号名后再发布首个正式 Tag。已上线版本的 Tag 永久锁定，禁止覆盖或重写。

---

## 可复现构建与透明核验

### 1. App 内构建溯源
打开 MasterPass → **设置** → **关于**，可直接查看当前安装包的构建溯源与核验信息：
- 对外版本号与 Build 号
- 编译注入的 Git Commit 哈希（轻点可拷贝）
- 对应 Git Tag 发布页链接与源码仓库地址

### 2. 本地复现编译与哈希核验
因为苹果 App Store 分发会重新进行代码签名，直接对比 `.ipa` 整体哈希会不一致；本项目采用**剥离签名后对比主 Mach-O 二进制 SHA-256** 的方案：

```bash
# 1. 检出目标正式版本 Tag（例如 v1.0.0）
git checkout v1.0.0

# 2. 使用与对应 GitHub Release 相同的 macOS / Xcode / iOS SDK 环境编译并计算哈希
./scripts/build-and-hash.sh

# 3. 如有已获取的 IPA（例如从设备/商店导出的包），可直接去签名并计算哈希对比
./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
```

> **说明**：
> - 本地编译核验仅用于验证 App Store 安装包不存在源码以外的额外代码，**不赋予任何商用或重新上架权利**。
> - 不同的 Xcode / Swift / iOS SDK 版本会导致编译器产出差异，核验时请严格使用对应 GitHub Release 中声明的编译环境。
