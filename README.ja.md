<p align="center">
  <img src="./.github/assets/icon.svg" alt="MasterPass" width="112" height="112">
</p>

<h1 align="center">MasterPass</h1>

<p align="center">
  <a href="./README.md">English</a> ·
  <a href="./README.zh-CN.md">简体中文</a> ·
  <a href="./README.zh-TW.md">繁體中文</a> ·
  <strong>日本語</strong> ·
  <a href="./README.ko.md">한국어</a>
</p>

> **ライセンス：GNU General Public License v3.0（GPLv3）**
>
> MasterPass は [GNU GPLv3](./LICENSE) のもとで公開されている**オープンソースソフトウェア**です。誰でもコードを監査し、ローカルでビルドして、公式 App Store 配信版に隠し機能やバックドアがなく公開ソースと一致することを独立して検証できます。
>
> - **公式 App Store 配信**：単独の著作権者（`Copyright (c) 2026 zoxzng (zifx.net)`）として、作者は継続的な開発と保守を支えるため Apple App Store で公式署名ビルドを有料配信しています。
> - **コピーレフトに関する注意**：ソースコードの再配布や派生物は [GPLv3](./LICENSE)（対応する完全なソースコードの GPLv3 での公開を含む）に従う必要があります。第三者が作者の別途許諾なく GPLv3 ビルドを Apple App Store で配信することはできません。
> - **お問い合わせ**：`zox@zifx.net`

---

## MasterPass について

MasterPass は iOS 向けの**完全オフライン**パスワード＆デジタル資産保管庫です：

- **クラウドアカウント不要 / テレメトリゼロ**：すべてのデータは端末内の `vault.mpdb` と iOS キーチェーンにのみ保存されます。デフォルトでは完全にオフラインで動作し、ユーザーが明示的に iCloud Drive / WebDAV による一方向暗号化バックアップまたは復元を有効化した場合にのみネットワークへアクセスします。
- **強固な暗号設計**：Argon2id + Secret Key による二要素鍵導出、HKDF ドメイン分離サブ鍵、AES-256-GCM 認証付き暗号化、固定長 540 B HMAC ブラインドチャンクとデコイブロック（SQLite ペイロード長やメタデータ指紋を隠蔽）。
- **主な機能**：パスワード管理、TOTP 二段階認証（Steam Guard 対応）、マルチチェーン暗号資産ウォレット（HD ニーモニック / 秘密鍵 / ウォッチアドレス）、暗号化メモ、パスワード生成器、タイムスタンプ付き暗号化バックアップ／iCloud ワンタップ復元。

---

## ブランドおよびアセットの著作権表示

以下のアセットに関する**すべての著作権・商標権は作者に独占的に帰属し、ソースコードライセンスの対象外**です：

- アプリアイコン（`AppIcon`）および盾と鍵穴のブランドマーク（`BrandMark`）
- アプリ名 **MasterPass** および関連ブランディング
- 宣伝文言、App Store スクリーンショット、UI 紹介素材、マーケティング資料

GPLv3 に基づきビルドまたは改変して再配布する場合であっても、上記のブランド名・アイコンを使用して外部へ再配布することはできません。

---

## リポジトリ運用ポリシー（PR 非受付）

- **Pull Request は無効化されています**：すべてのリリースを厳密に監査し、公式 App Store ビルドとのトレーサビリティと単独著作権者の立場を維持するため、外部からの Pull Request は受け付けておりません。詳細は [CONTRIBUTING.md](./CONTRIBUTING.md) をご覧ください。
- **Issue は歓迎します**：バグ報告、セキュリティに関するフィードバック、機能提案は GitHub Issues よりお寄せください。

---

## 透明な CI ビルドと検証

すべての公式 App Store リリースは、不変の Git タグから公開 **GitHub Actions**（[`.github/workflows/release.yml`](./.github/workflows/release.yml)）によって自動テスト・署名ビルド・来歴証明（SLSA Attestation）の発行および App Store Connect への直接アップロードが行われます。

1. **公開 CI ログと SLSA Attestation の確認**：該当する GitHub Release に記載された Actions 実行ログとアップロード前 `.ipa` SHA-256 を確認し、リポジトリの **Attestations** タブ（または `gh attestation verify`）で暗号学的なビルド来歴証明を検証できます。
2. **アプリ内のビルド来歴確認**：MasterPass → **設定** → **このアプリについて** を開き、バージョン番号、ビルド番号、ビルド時に埋め込まれた Git Commit ハッシュ（タップでコピー可能）、対応する Git Tag / Release リンクを確認できます。
