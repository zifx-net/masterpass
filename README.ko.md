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

> **⚠️ 라이선스 중요 안내 (Source-Available · 비오픈소스)**
>
> 본 저장소는 **Source-Available(소스 공개)** 소프트웨어이며, Open Source Initiative(OSI)가 정의하는 **오픈소스 소프트웨어가 아닙니다(Not Open Source)**.
> 소스코드 공개의 목적은 **투명성과 독립적인 감사 가능성**에 있습니다. 누구나 코드를 검토하고 공식 App Store 배포 버전이 숨겨진 기능이나 백도어 없이 본 공개 소스코드와 일치함을 검증할 수 있도록 하기 위함입니다.
>
> 본 프로젝트는 **이중 라이선스 모델**로 제공되며, 모든 사용자는 아래 두 가지 중 하나를 선택해야 합니다:
> 1. **비상업적 무료 라이선스**: 개인 학습, 연구, 개인적 자가 사용 및 비상업적 개인 수정에 엄격히 한정됩니다. 자세한 내용은 [LICENSE-NONCOMMERCIAL.txt](./LICENSE-NONCOMMERCIAL.txt)를 참조하세요.
> 2. **상업적 라이선스**: 모든 상업적 이용(App Store/제3자 배포, 기업/조직 내 상업적 배포, 인앱 결제/광고를 통한 수익화, 유료 배포 또는 강의 번들 배포 포함)에는 **작성자의 사전 서면 이메일 승인**이 필요합니다. 자세한 내용은 [LICENSE-COMMERCIAL.md](./LICENSE-COMMERCIAL.md)를 참조하세요.
>
> **상업적 라이선스 문의**: `harido@zifx.net`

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

비상업적 라이선스 범위 내에서 소스코드를 개인적으로 컴파일하거나 수정하더라도, 위 브랜드 이름이나 아이콘을 사용하여 외부에 재배포할 수 없습니다.

---

## 저장소 운영 정책 (Pull Request 비활성화)

- **Pull Request 비활성화**: 모든 릴리스를 엄격하게 감사하고 공식 App Store 빌드와의 추적성을 유지하기 위해 외부 Pull Request는 받지 않습니다. 자세한 내용은 [CONTRIBUTING.md](./CONTRIBUTING.md)를 참조하세요.
- **Issue 환영**: 버그 제보, 보안 피드백 및 기능 제안은 GitHub Issues를 통해 언제든지 남겨 주세요.

---

## 재현 가능한 빌드 및 독립 검증

### 1. 앱 내 빌드 출처 확인
MasterPass → **설정** → **정보**에서 현재 설치된 바이너리의 출처 및 검증 정보를 직접 확인할 수 있습니다:
- 버전 및 빌드 번호
- 컴파일 시 주입된 Git Commit 해시(탭하여 복사)
- 해당 Git Tag / Release 및 공개 소스 저장소 바로가기 링크

### 2. 로컬 재현 빌드 및 Mach-O SHA-256 검증
Apple이 App Store 배포 과정에서 `.ipa` 패키지를 재서명하므로 원본 `.ipa` 전체 해시는 달라집니다. MasterPass는 **서명을 제거한 메인 Mach-O 바이너리의 SHA-256 비교** 방식을 사용합니다:

```bash
# 1. 대상 공식 릴리스 태그 체크아웃 (예: v1.0.0)
git checkout v1.0.0

# 2. 해당 GitHub Release에 명시된 동일한 macOS / Xcode / iOS SDK 환경에서 빌드 및 해시 계산
./scripts/build-and-hash.sh

# 3. 확보한 IPA에서 Apple 서명을 제거하고 메인 Mach-O SHA-256 계산 및 비교
./scripts/build-and-hash.sh --verify-ipa /path/to/MasterPass.ipa
```

> **참고**:
> - 검증 목적의 로컬 컴파일은 배포된 바이너리에 본 저장소 외의 추가 코드가 없음을 확인하기 위한 것이며, **재배포나 상업적 게시 권리를 부여하지 않습니다**.
> - Xcode, Swift 또는 iOS SDK 버전이 다르면 컴파일러 출력이 달라질 수 있으므로 해당 GitHub Release에 기재된 정확한 툴체인 환경을 맞춰 검증하세요.
