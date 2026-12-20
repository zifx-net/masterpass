<p align="center">
  <img src="./.github/assets/icon.svg" alt="MasterPass" width="112" height="112">
</p>

<h1 align="center">MasterPass</h1>

<p align="center">
  <a href="./README.md">English</a> ·
  <a href="./README.zh-CN.md">简体中文</a> ·
  <strong>繁體中文</strong> ·
  <a href="./README.ja.md">日本語</a> ·
  <a href="./README.ko.md">한국어</a>
</p>

> **開源授權：GNU General Public License v3.0（GPLv3）**
>
> MasterPass 是依據 [GNU GPLv3](./LICENSE) 發布的**開源軟體**。原始碼完全公開，方便獨立安全稽核、本機自行編譯，以及驗證 App Store 官方正式包與公開原始碼的一致性，證明不含隱藏功能或後門。
>
> - **官方 App Store 分發**：作為本專案唯一著作權人（`Copyright (c) 2026 zoxzng (zifx.net)`），作者於 Apple App Store 提供官方簽章付費版本，用於支持專案的長期開發與維護。
> - **Copyleft 提示**：任何對本原始碼的二次分發或衍生作品均須嚴格遵守 [GPLv3](./LICENSE)（含以 GPLv3 公開完整對應原始碼）；未經作者另行授權，第三方不得將基於 GPLv3 的建置包上架 Apple App Store。
> - **聯絡信箱**：`zox@zifx.net`

---

## 關於 MasterPass

MasterPass 是一款專為 iOS 打造的**完全離線**密碼與數位資產保險庫：

- **零雲端帳號 / 零第三方遙測**：所有資料僅保存在本機 `vault.mpdb` 與 iOS 鑰匙圈中，預設完全離線且不請求網路權限；僅在你主動啟用 iCloud 雲碟 / WebDAV 備份或還原時才存取網路。
- **高強度密碼學設計**：Argon2id + Secret Key 雙因子金鑰派生、HKDF 域分離多子金鑰、AES-256-GCM 認證加密、定長 540 B HMAC 盲化分片表與誘餌區塊（消除 SQLite 密文長度與中繼資料指紋）。
- **核心功能**：密碼管理、TOTP 兩步驟驗證碼、多鏈加密錢包（HD 助記詞 / 私鑰 / 觀察地址）、加密筆記、密碼產生器、時間戳防覆蓋加密備份與 iCloud 一鍵還原。

---

## 品牌與素材版權聲明

以下資產的**全部版權與商標權利歸作者獨占保留，不隨原始碼授權開放**：

- App 圖示（`AppIcon`）與盾牌鎖孔品牌識別（`BrandMark`）
- App 名稱 **MasterPass** 及相關品牌命名
- 宣傳文案、應用商店截圖、介面展示素材與行銷推廣材料

即使在遵守 GPLv3 授權的前提下自行編譯或分發衍生原始碼，亦不得使用上述品牌名稱與圖示對外分發。

---

## 儲存庫協作規則（不接受 PR）

- **Pull Request 已關閉**：為維持完整稽核鏈條與單一著作權人身分，本儲存庫不接受外部程式碼提交（PR），詳見 [CONTRIBUTING.md](./CONTRIBUTING.md)。
- **歡迎提交 Issue**：如發現安全隱患、Bug 或有功能建議，請透過 GitHub Issues 回報。

---

## 透明 CI 建置與核驗

每個官方 App Store 正式版本均由公開 **GitHub Actions**（[`.github/workflows/release.yml`](./.github/workflows/release.yml)）依據不可變 Git Tag 自動完成測試、打包、簽發來源證明並直傳 App Store Connect，全流程公開可稽核。

1. **檢視公開 CI 與 SLSA 建置證明**：於對應 Git Tag 的 GitHub Release 中核對公開 Actions 建置紀錄與上傳前 `.ipa` SHA-256，並於儲存庫 **Attestations** 頁面（或使用 `gh attestation verify`）驗證密碼學建置來源證明。
2. **App 內建置溯源**：開啟 MasterPass → **設定** → **關於**，核對目前安裝包的對外版本號、Build 號、編譯注入的 Git Commit 雜湊（輕點即可複製）與對應的 Git Tag 發布頁連結。
