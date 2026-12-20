<p align="center">
  <img src="./.github/assets/icon.svg" alt="MasterPass" width="112" height="112">
</p>

<h1 align="center">MasterPass</h1>

<p align="center">
  <a href="./README.md">English</a> ·
  <a href="./README.zh-CN.md">简体中文</a> ·
  <a href="./README.zh-TW.md">繁體中文</a> ·
  <a href="./README.ja.md">日本語</a> ·
  <strong>한국어</strong>
</p>

> **라이선스: GNU General Public License v3.0 (GPLv3)**
>
> MasterPass는 [GNU GPLv3](./LICENSE) 라이선스로 배포되는 **오픈소스 소프트웨어**입니다. 누구나 코드를 감사하고 로컬에서 빌드하여 공식 App Store 배포 버전이 숨겨진 기능이나 백도어 없이 본 공개 소스코드와 일치함을 독립적으로 검증할 수 있습니다.
>
> - **공식 App Store 배포**: 단독 저작권자(`Copyright (c) 2026 zoxzng (zifx.net)`)로서 작성자는 지속적인 개발과 유지보수를 지원하기 위해 Apple App Store에서 공식 서명 빌드를 유료로 제공합니다.
> - **카피레프트 안내**: 소스코드의 재배포나 파생 저작물은 [GPLv3](./LICENSE)(대응하는 전체 소스코드를 GPLv3로 공개하는 의무 포함)를 준수해야 하며, 제3자는 작성자의 별도 승인 없이 GPLv3 빌드를 Apple App Store에 게시할 수 없습니다.
> - **문의**: `zox@zifx.net`

---

## MasterPass 소개

MasterPass는 iOS용 **완전 오프라인** 비밀번호 및 디지털 자산 금고입니다:

- **클라우드 계정 없음 / 원격 측정 제로**: 모든 데이터는 기기 내 `vault.mpdb`와 iOS 키체인에만 보관됩니다. 기본적으로 완전히 오프라인으로 동작하며, 사용자가 iCloud Drive 또는 WebDAV를 통한 단방향 암호화 백업/복원을 명시적으로 활성화한 경우에만 네트워크에 접근합니다.
- **강력한 암호화 설계**: Argon2id + Secret Key 이중 요소 키 파생, HKDF 도메인 분리 하위 키, AES-256-GCM 인증 암호화, 고정 크기 540 B HMAC 블라인드 청크 및 디코이 블록(SQLite 페이로드 크기 및 메타데이터 지문 은닉).
- **핵심 기능**: 비밀번호 관리, TOTP 2단계 인증기(Steam Guard 지원), 멀티체인 암호화폐 지갑(HD 니모닉 / 개인키 / 관찰 전용 주소), 암호화 메모, 비밀번호 생성기, 타임스탬프 암호화 백업 및 iCloud 원탭 복원.

---

## 브랜드 및 에셋 저작권 안내

아래 에셋에 대한 **모든 저작권 및 상표권은 작성자에게 독점적으로 유보되며, 소스코드 라이선스와 함께 부여되지 않습니다**:

- 앱 아이콘(`AppIcon`) 및 방패·열쇠구멍 브랜드 마크(`BrandMark`)
- 앱 이름 **MasterPass** 및 관련 브랜딩
- 홍보 문구, App Store 스크린샷, 화면 소개 그래픽 및 마케팅 자료

GPLv3 범위 내에서 소스코드를 컴파일하거나 수정하여 재배포하더라도, 위 브랜드 이름이나 아이콘을 사용하여 외부에 재배포할 수 없습니다.

---

## 저장소 운영 정책 (Pull Request 비활성화)

- **Pull Request 비활성화**: 모든 릴리스를 엄격하게 감사하고 공식 App Store 빌드와의 추적성 및 단독 저작권 상태를 유지하기 위해 외부 Pull Request는 받지 않습니다. 자세한 내용은 [CONTRIBUTING.md](./CONTRIBUTING.md)를 참조하세요.
- **Issue 환영**: 버그 제보, 보안 피드백 및 기능 제안은 GitHub Issues를 통해 언제든지 남겨 주세요.

---

## 투명한 CI 빌드 및 검증

모든 공식 App Store 릴리스는 불변 Git 태그를 기준으로 공개 **GitHub Actions**([`.github/workflows/release.yml`](./.github/workflows/release.yml))에서 자동 테스트, 서명 빌드, 출처 증명(SLSA Attestation) 발급 후 App Store Connect로 직접 업로드됩니다.

1. **공개 CI 로그 및 SLSA Attestation 확인**: 해당 GitHub Release에 공개된 Actions 실행 로그와 업로드 전 `.ipa` SHA-256을 확인하고, 저장소의 **Attestations** 탭(또는 `gh attestation verify`)에서 암호학적 빌드 출처 증명을 검증할 수 있습니다.
2. **앱 내 빌드 출처 확인**: MasterPass → **설정** → **정보**에서 버전, 빌드 번호, 컴파일 시 주입된 Git Commit 해시(탭하여 복사) 및 해당 Git Tag / Release 링크를 직접 확인할 수 있습니다.
