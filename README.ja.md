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

> **⚠️ ライセンスに関する重要なお知らせ（Source-Available · 非オープンソース）**
>
> 本リポジトリは **Source-Available（ソースコード公開）** ソフトウェアであり、Open Source Initiative（OSI）が定義する**オープンソースソフトウェアではありません（Not Open Source）**。
> ソースコード公開の目的は**透明性と独立した監査可能性**にあります——ユーザーがコードを確認し、公式 App Store 配信版に隠し機能やバックドアが存在せず公開ソースと一致することを検証できるようにするためです。
>
> 本プロジェクトは**デュアルライセンス**で提供されます。すべての利用者は以下のいずれかを選択する必要があります：
> 1. **非商用無料ライセンス**：個人の学習・研究・私的利用および私的な非商用改変に厳密に限定されます。詳細は [LICENSE-NONCOMMERCIAL.txt](./LICENSE-NONCOMMERCIAL.txt) をご確認ください。
> 2. **商用ライセンス**：あらゆる商用利用（App Store／第三者ストアでの配布、企業・組織内での商用展開、課金・広告による収益化、有料配布や教材へのバンドルを含む）には**事前の書面（メール）による作者の許諾**が必要です。詳細は [LICENSE-COMMERCIAL.md](./LICENSE-COMMERCIAL.md) をご確認ください。
>
> **商用ライセンスお問い合わせ**：`harido@zifx.net`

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

非商用ライセンスの範囲内で私的にビルドまたは改変する場合であっても、上記のブランド名・アイコンを使用して外部へ再配布することはできません。

---

## リポジトリ運用ポリシー（PR 非受付）

- **Pull Request は無効化されています**：すべてのリリースを厳密に監査し公式 App Store ビルドとのトレーサビリティを保つため、外部からの Pull Request は受け付けておりません。詳細は [CONTRIBUTING.md](./CONTRIBUTING.md) をご覧ください。
- **Issue は歓迎します**：バグ報告、セキュリティに関するフィードバック、機能提案は GitHub Issues よりお寄せください。

---

## 再現可能ビルドと独立検証

### 1. アプリ内のビルド来歴確認
MasterPass を開き、**設定** → **このアプリについて** からインストール済みバイナリの来歴・検証情報を直接確認できます：
- バージョン番号とビルド番号
- ビルド時に埋め込まれた Git Commit ハッシュ（タップでコピー可能）
- 対応する Git Tag / Release および公開ソースリポジトリへの直接リンク

### 2. ローカル再現ビルドと Mach-O SHA-256 検証
Apple は App Store 配信時に `.ipa` を再署名するため、`.ipa` 全体のハッシュは一致しません。MasterPass では**署名を除去したメイン Mach-O バイナリの SHA-256 比較**を採用しています：

```bash
# 1. 対象の正式リリースタグをチェックアウト（例：v1.0.0）
git checkout v1.0.0

# 2. 該当 GitHub Release に記載された同一の macOS / Xcode / iOS SDK 環境でビルド＆ハッシュ算出
./scripts/build-and-hash.sh

# 3. 入手した IPA から Apple の署名を除去し、メイン Mach-O の SHA-256 を検証
./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
```

> **注意事項**：
> - 検証目的のローカルビルドは配布バイナリに本リポジトリ外のコードが含まれないことの確認のみを目的とし、**再配布や商用公開の権利を付与するものではありません**。
> - Xcode・Swift・iOS SDK のバージョンが異なるとコンパイラ出力に差異が生じるため、該当 GitHub Release に記載された正確なツールチェーン環境で検証してください。
