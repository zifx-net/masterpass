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

> **⚠️ 授權重要聲明（Source-Available · 非開源）**
>
> 本儲存庫為 **Source-Available（原始碼可見）** 專案，**並非 OSI 定義的開源軟體（Not Open Source）**。
> 公開原始碼的核心目的在於**透明與可稽核**——讓使用者可以獨立核查程式碼、驗證 App Store 安裝包與公開原始碼的一致性，證明不包含原始碼以外的隱藏功能或後門。
>
> 本專案採用**雙授權模式**，任何使用者必須在以下兩者中二選一：
> 1. **非商用免費授權**：僅限個人學習、研究、私人自用與非商用修改，詳見 [LICENSE-NONCOMMERCIAL.txt](./LICENSE-NONCOMMERCIAL.txt)。
> 2. **商業授權許可**：任何商業用途（包括但不限於上架應用商店、企業/組織內部商用部署、內購/廣告變現、付費或課程綑綁分發）均須**提前聯絡作者取得書面電子郵件授權**，詳見 [LICENSE-COMMERCIAL.md](./LICENSE-COMMERCIAL.md)。
>
> **商業授權聯絡信箱**：`harido@zifx.net`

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

即使在遵守非商用授權的前提下自行編譯或修改原始碼，亦不得使用上述品牌名稱與圖示對外分發。

---

## 儲存庫協作規則（不接受 PR）

- **Pull Request 已關閉**：本儲存庫不接受外部程式碼提交（PR），詳見 [CONTRIBUTING.md](./CONTRIBUTING.md)。
- **歡迎提交 Issue**：如發現安全隱患、Bug 或有功能建議，請透過 GitHub Issues 回報。

---

## 可復現建置與透明核驗

### 1. App 內建置溯源
開啟 MasterPass → **設定** → **關於**，可直接檢視目前安裝包的建置溯源與核驗資訊：
- 對外版本號與 Build 號
- 編譯注入的 Git Commit 雜湊（輕點即可複製）
- 對應 Git Tag 發布頁連結與原始碼儲存庫位址

### 2. 本機復現編譯與雜湊核驗
因 Apple App Store 分發會重新進行程式碼簽章，直接對比 `.ipa` 整體雜湊會不一致；本專案採用**剝離簽章後對比主 Mach-O 二進位檔 SHA-256** 的方案：

```bash
# 1. 檢出目標正式版本 Tag（例如 v1.0.0）
git checkout v1.0.0

# 2. 使用與對應 GitHub Release 相同的 macOS / Xcode / iOS SDK 環境編譯並計算雜湊
./scripts/build-and-hash.sh

# 3. 如有已取得的 IPA（例如從裝置/商店匯出的安裝包），可直接去簽章並計算雜湊對比
./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
```

> **說明**：
> - 本機編譯核驗僅用於驗證 App Store 安裝包不存在原始碼以外的額外程式碼，**不賦予任何商用或重新上架權利**。
> - 不同的 Xcode / Swift / iOS SDK 版本會導致編譯器產出差異，核驗時請嚴格使用對應 GitHub Release 中聲明的編譯環境。
