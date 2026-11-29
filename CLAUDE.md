# DropFill (드랍필) — Claude Code 작업 안내

Supreme KR · Palace KR 모바일 사이트용 개인 iOS 앱. WKWebView 브라우저에 사이트별 JS를 넣어
장바구니 담기 → 체크아웃 자동 이동 → 연락처·배송지·카드·통관 정보 자동입력까지 해 준다.
사용자 혼자 쓰는 앱이고, 출시하지 않고 무료 Apple ID로 SideStore/Sideloadly 사이드로드한다.

답변·커밋 설명·앱 안 문구는 한국어로 쓴다.

## 절대 지킬 것

- **최종 결제 버튼은 절대 누르지 않는다.** 빨간 테두리로 표시만 하고, 사용자가 직접 누른다. 테스트(`testCheckoutAutofillStopsBeforePay`)가 이걸 검사하니 깨뜨리지 말 것.
- 대기열·캡차·재고 새로고침 같은 사이트 보호 장치를 우회하는 기능은 넣지 않는다. 감지해서 알림만 보낸다.
- 카드 정보는 카드 입력 도메인(Shopify 카드칸 등)에만, 주소는 쇼핑몰 도메인에만 넣는다. 카드 값을 카드용이 아닌 칸에 쓰지 않는다.
- 진단 모드 스냅샷에는 입력값을 절대 넣지 않는다 (칸 이름·라벨·인식된 키만).

## 개발 환경 (Mac 없음)

- 사용자는 Mac이 없다. 로컬에서 Xcode 빌드를 돌릴 수 없으니 **빌드·테스트는 GitHub Actions**(`.github/workflows/dropfill.yml`)로 한다.
- 이 브랜치는 `dropfill`이다. `main`은 별개 앱(VPNGateFinder)이니 건드리지 않는다.
- `dropfill`에 push하면: jsdom 스크립트 테스트 → 시뮬레이터 실제 WebKit 단위·UI 테스트 → 덮어쓰기 설치 후 설정 유지 검사 → 서명 없는 IPA 빌드 → Releases `dropfill-latest`에 게시.
- 테스트 로그·스크린샷은 `dropfill-test-results` 브랜치에 저장된다. 실패하면 `gh run view --log-failed` 또는 그 브랜치를 본다.
- 로컬에서 돌릴 수 있는 것: `npm i --no-save jsdom@24 && node js/test.js . && node js/gatetest.js .`

## 파일 구조

| 파일 | 역할 |
|---|---|
| `js/autofill.js` | 칸 인식·자동입력·약관 체크·결제 버튼 스크롤·진단 스냅샷 (격리된 스크립트 영역) |
| `js/hook.js` | `/cart/add`, GraphQL `cartLinesAdd` 성공 감지 → 앱에 알림 |
| `js/gate.js` | 대기열·캡차·대기 순번 감지 |
| `DropFill/Scripts.swift` | **자동 생성.** JS를 고치면 반드시 `./gen_scripts.sh` 실행 (CI가 diff로 검사) |
| `DropFill/BrowserModel.swift` | 웹뷰·메시지 처리, 진단 결과 보관 |
| `DropFill/Settings.swift` | 설정·프로필·카드 저장(UserDefaults / 키체인), 사이트 주소 |
| `DropFill/Address.swift` | 한글 주소 → 영문 자동 변환(로마자) |
| `DropFill/Session.swift` | 세션 쿠키 저장·복원 |
| `DropFill/Views.swift` | SwiftUI 화면 |
| `project.yml` | XcodeGen 설정 (CI에서 `xcodegen generate`) |

## 사이트별 규칙

- 주소: Supreme `https://kr.supreme.com`, Palace `https://kr.palaceskateboards.com` (예전 `shop-kr.…`은 틀린 주소였음).
- 배송지 언어: Supreme은 **영문**(한글 주소를 자동 변환), Palace는 **한글**. 설정에서 사이트별로 바꿀 수 있다.
- Supreme 체크아웃: 생년월일·개인통관고유부호·카드 비밀번호 앞 2자리 칸이 있다. 자동입력이 끝나면 아래 결제 버튼까지 자동 스크롤(위치 확인 후 최대 3회 재시도). Palace에는 스크롤 없음.
- Palace: 약관 동의 체크는 0.5초 늦게 첫 클릭하고, 체크아웃 버튼이 계속 비활성이면 빠르게 다시 시도한다. 사이트가 체크 상태를 비동기로 반영하기 때문. 스크립트 자신의 클릭은 '사용자가 건드림'으로 치지 않는다.
- 칸 인식 순서: `autocomplete` → `name`/`id` → 라벨 문구(한/영). 칸 정보(시그니처)가 바뀌면 다시 인식한다.
- 사용자가 직접 고친 칸은 덮어쓰지 않는다. 단, 통관부호·생년월일·비밀번호 앞 2자리에 엉뚱한 값이 있으면 바로잡는다.
- 할인코드·기프트카드·검색·마케팅 수신 동의 칸은 건드리지 않는다.
- 🪄 버튼은 '다시 채우기': 현재 화면 자동입력을 다시 실행하고, 직접 고친 칸도 덮어쓴다.

## 릴리스 규칙

- 사용자에게 줄 변경을 올릴 때마다 `project.yml`의 `CFBundleShortVersionString`(예: 1.9 → 2.0)과 `CFBundleVersion`(빌드 번호)을 올린다.
- IPA 파일명에는 버전을 넣는다: `DropFill-v<버전>.ipa` (워크플로가 자동으로 붙임).
- 앱 이름(`CFBundleName`, `CFBundleDisplayName`)은 **ASCII "DropFill"만.** SideStore가 앱 ID를 만들 때 한글 이름을 거절한다 (CI가 검사함).
- SideStore로 덮어쓰기 설치해도 저장된 설정·프로필·카드가 남아야 한다. 저장 구조를 바꾸면 `decodeIfPresent`로 예전 데이터도 읽히게 하고, `testOldProfileStillDecodes`/`testOldCardStillDecodes` 같은 테스트를 추가한다.
- 문서·설정만 바꾼 커밋은 메시지에 `[skip ci]`를 넣어 빌드를 건너뛴다.

## 문제를 고치는 방식

- 실제 사이트 체크아웃 화면은 CI에서 열 수 없다. 사이트 동작이 안 맞으면 사용자에게 **진단 모드**(설정 → 문제 해결 → 진단 모드 켜기 → 문제 화면에서 진단 결과 복사)를 부탁하고, 붙여 준 칸 목록을 보고 인식 규칙을 고친다.
- 고친 뒤에는 그 화면 구조를 흉내 낸 테스트를 `DropFillTests/`나 `js/test.js`에 추가한다.
- 완료 보고는 짧게: 원인, 바꾼 점, 테스트 결과, 새 IPA 버전.
