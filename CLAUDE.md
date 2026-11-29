# DropFill (드랍필) — Claude Code 작업 안내

Supreme KR · Palace KR 모바일 사이트용 개인 iOS 앱. WKWebView 브라우저에 사이트별 JS를 넣어
장바구니 담기 → 체크아웃 자동 이동 → 연락처·배송지·카드·통관 정보 자동입력까지 해 준다.
사용자 혼자 쓰는 앱이고, 출시하지 않고 무료 Apple ID로 SideStore/Sideloadly 사이드로드한다.
사이드로드 슬롯이 적어서 이 앱을 '슈퍼앱'처럼 키운다: v2.0부터 클립보드 기록(최대 50개) + 클립보드 키보드(DropFill Clip)가 들어 있다.
v2.1부터 **iOS 27 이상**, Xcode 27(CI `runs-on: xcode-27`)로 빌드하고, Face ID로 잠긴 **개인 탭**이 있다 (모듈 1: 주기 레이더).
개인 탭 기능 명세는 사용자가 준 `ios_personal_superapp_spec.md`(모듈 1~4, 사용자 PC 바탕화면에 있고 저장소에는 없음)를 따른다. 단, 알림 문구는 **돌려 말하지 않고 있는 그대로** 쓴다 (사용자 요청).

## iOS 27 전용 코드 규칙 (v2.4~)

- 최소 iOS 27. `#available`·옛 iOS 대체 코드는 넣지 않는다.
- 상태 객체는 **Observation(`@Observable`)**. `ObservableObject`/`@Published`/`@ObservedObject`는 쓰지 않는다.
  - 화면마다 새로 만드는 무거운 객체(웹뷰·플레이어·타이머: `BrowserModel`, `StealthBrowserModel`, `ABPlayerModel`, `ShortsPlayerPool`, `RhythmPacerEngine`, `KegelRunner`, `EdgingRunner`)는 `@Observable` + `ObservableObject` 둘 다 붙이고 `@StateObject`로 만든다. `@State`는 화면이 다시 그려질 때마다 초깃값(웹뷰·AVPlayer)을 새로 만들어 버리기 때문.
  - 공유 객체(`SettingsStore.shared` 등)는 뷰에서 `private let x = X.shared`, 바인딩이 필요하면 `@Bindable private var x = X.shared`.
  - 화면에 안 쓰는 내부 상태(작업·옵저버·캐시)는 `@ObservationIgnored`. `let`에는 붙이지 않는다. `lazy var`는 반드시 `@ObservationIgnored`.
  - 자주 바뀌는 값은 보이는 단위가 바뀔 때만 쓴다 (플레이어 시간 0.1초, 페이스메이커 경과 1초·BPM 정수). 정밀한 값은 `@ObservationIgnored` 변수에 따로 둔다.
- 대기는 `Task.sleep(for:)`, 지연 실행은 `DispatchWorkItem` 대신 `Task`.
- 목록 화면 아래 유리 버튼 막대는 `safeAreaBar(edge: .bottom)` (스크롤 가장자리 효과와 맞물림). 웹뷰 화면은 `safeAreaInset` 유지.
- 화면 본문(body)에서 `ModelContext.fetch`를 하지 않는다. `@Query`로 받은 목록을 쓴다.
- 자주 찾는 SwiftData 칸에는 `#Index`를 둔다 (mediaID, 날짜 등).

## iPhone 18 Pro 전용 (v2.5~)

- 사용자 기기는 **iPhone 18 Pro**. 다른 기기 호환은 신경 쓰지 않는다. 12GB RAM·A20 Pro·ProMotion 120Hz 기준으로 최적화한다.
- `CADisableMinimumFrameDurationOnPhone`로 앱 전체 120Hz. 쇼츠 피드는 앞뒤 2칸(플레이어 5개) 미리 준비.
- 탭: Supreme · Palace · 카메라 · 개인 · 설정 (6개 이상이면 iOS가 '더 보기'로 숨김). 클립보드 기록은 설정 맨 위 줄로 옮겼다.

## 필름 카메라 (`Packages/FilmCameraKit`, v2.5)

- 사용자 명세 `filmcamerakit_iphone_18_pro.md`(바탕화면, 저장소에는 없음). 로컬 Swift 패키지, **Swift 6 언어 모드**, iOS 27. 앱 본체는 Swift 5 그대로.
- 진입: 카메라 탭(누르면 전체 화면, 원래 탭으로 돌아감) + `OpenFilmCameraIntent`(액션 버튼·Siri, 확장 없음). 닫으면 세션 정지·MTLHeap 해제.
- `HardwareCapabilityGuard`: 메인 카메라 포맷의 `min/maxLensAperture` 차이와 48MP 지원으로 판단. 시뮬레이터에선 꺼짐(테스트가 확인).
- iOS 27 조리개 API: `setExposureModeCustom(lensAperture:duration:iso:)` + `AVCaptureDevice.autoLensAperture/autoExposureDuration/autoISO`(조리개 우선). 포맷의 `supportsExposureModeCustom(...)`로 먼저 확인.
- 파이프라인 `A20FilmPipeline`: ProRAW(DNG) → `CIRAWFilter`(선명도 0, NR 0.05, 로컬 톤매핑 DR별, boost 0) → 선형 16-bit 텍스처 → 1/4 하이라이트 추출·블러 → `fused_develop` 단일 패스 → 10-bit HEIF(P3) → 사진 앱(추가 전용 권한).
  - 명세의 'HDR Gain Map'은 쓰지 않는다: ProRAW DNG에는 게인 맵이 없고, 선형 RAW의 1 초과 값이 같은 정보(하이라이트)다.
  - 셰이더는 `FilmShaders.source` 문자열을 카메라를 열 때 런타임 컴파일(프로세스 캐시). 같은 셰이더를 `FilmCameraTests`가 시뮬레이터 GPU에서 실행해 검증한다.
  - 텍스처 ↔ Core Image 위아래 방향은 `A20FilmPipeline.image(from:)` 한 곳에서만. 테스트가 뒤집힘을 검사.
- 필름 룩은 자체 제작(`FilmLUT`, 특정 필름 제품 LUT 금지). 커스텀 프리셋은 `FileFilmStorage`(Application Support/FilmCamera JSON).
- 시뮬레이터에 카메라가 없어 촬영·조리개·Camera Control 동작은 실기기에서만 확인 가능. CI는 컴파일·셰이더·계산만 검증한다.

## 로컬 AI (`Packages/LocalAIKit`, v2.6)

- 사용자 명세 `ios_personal_superapp_phase4_spec.md`(바탕화면, 저장소에는 없음). Swift 6 모드, iOS 27. 의존: mlx-swift 0.33, mlx-swift-lm 3.33(MLXLLM), swift-transformers(토크나이저).
- `StableDiffusionMLX` 타깃은 mlx-swift-examples의 StableDiffusion(MIT)을 가져와 **로컬 폴더에서만** 읽게 고친 것 (Swift 5 모드, 다운로드 코드 제거). 생성 루프는 같은 타깃의 `LocalDiffusionRunner`에서 돌리고 밖으로는 CGImage·HEIC만 낸다.
- `OnDeviceModelSession.shared`: LLM · 이미지 모델 · 필름 카메라 GPU 힙을 **동시에 올리지 않는다**. 카메라 열기(`CameraRouter.presented`)·백그라운드·메모리 경고·화면 나감에서 `unloadAll()`. MLX를 안 썼으면 `clearCache`도 부르지 않는다(시뮬레이터에서 Metal을 깨우지 않게).
- 모델 가중치는 앱에 넣지 않는다: 파일 앱 폴더 가져오기 또는 Hugging Face 1회 다운로드 → `Application Support/Vault/AIModels/{LLM,Diffusion}/<UUID>`. 생성 이미지는 `Vault/Generated/*.heic` (사진 앱에 저장하지 않음, 백업 제외).
- Qwen3 생각 모드는 기본 끔(`additionalContext["enable_thinking"]`). 휘발성 대화는 DB에 쓰지 않는다.
- 백업(`BackupPayload`)에는 프리셋·대화만 넣는다 (휘발성 세션·모델·이미지 파일 제외).
- 시뮬레이터에선 MLX가 돌지 않아 CI는 컴파일·저장·백업·폴더 판별만 검사한다. 실제 생성 속도·메모리는 실기기에서 확인.

## 디자인 (Liquid Glass, iOS 27)

- 유리(`glassEffect`, `.buttonStyle(.glass/.glassProminent)`, `GlassEffectContainer`)는 **떠 있는 컨트롤 층에만** 쓴다: 브라우저 도구 막대, 대기열 띠, 토스트, 화면 아래 행동 버튼. 내용(목록·달력·통계)에는 쓰지 않는다.
- 내용은 기본 `List`/`Form`(insetGrouped), SF Symbols, 시스템 글꼴·색을 쓴다. 그라데이션 카드, 이모지 장식, '곧 추가됩니다' 자리표시 같은 AI 티 나는 요소 금지.
- 탭 막대는 시스템 것(`Tab` API) + `.tabBarMinimizeBehavior(.onScrollDown)` (UI 테스트 중엔 `.never`).
- 문구는 짧은 한국어, 존댓말 '~요'.

## 공개 저장소 주의

- 이 저장소는 **공개**다. 실제 이름·주소·전화·카드·이메일·Apple ID를 코드, 테스트, 커밋 메시지, 로그에 절대 넣지 않는다.
- 테스트 값은 가짜 예시만: 홍길동 / 서울특별시 중구 세종대로 1 / 04524 / 010-1234-5678 / 4111 1111 1111 1111 / P123456789012.
- 2026-11-29에 예전 기록 전체를 git-filter-repo로 정리했다(이름·동네·이름이 들어간 예전 번들 ID 제거). 다시 넣지 말 것.

답변·커밋 설명·앱 안 문구는 한국어로 쓴다.

## 절대 지킬 것

- **최종 결제 버튼은 절대 누르지 않는다.** 빨간 테두리로 표시만 하고, 사용자가 직접 누른다. 테스트(`testCheckoutAutofillStopsBeforePay`)가 이걸 검사하니 깨뜨리지 말 것.
- 대기열·캡차·재고 새로고침 같은 사이트 보호 장치를 우회하는 기능은 넣지 않는다. 감지해서 알림만 보낸다.
- 카드 정보는 카드 입력 도메인(Shopify 카드칸 등)에만, 주소는 쇼핑몰 도메인에만 넣는다. 카드 값을 카드용이 아닌 칸에 쓰지 않는다.
- 진단 모드 스냅샷에는 입력값을 절대 넣지 않는다 (칸 이름·라벨·인식된 키만).

## 개발 환경 (Mac 없음)

- 사용자는 Mac이 없다. 로컬에서 Xcode 빌드를 돌릴 수 없으니 **빌드·테스트는 GitHub Actions**(`.github/workflows/dropfill.yml`)로 한다.
- 이 브랜치는 `dropfill`이다. `main`은 별개 앱(VPNGateFinder)이니 건드리지 않는다.
- `dropfill`에 push하면: jsdom 스크립트 테스트 → (동시에) `ios` 작업: 시뮬레이터 실제 WebKit 단위·UI 테스트·덮어쓰기 설치 후 설정 유지 검사 / `device` 작업: 서명 없는 Release IPA 빌드 → 둘 다 통과하면 `publish` 작업이 Releases `dropfill-latest`에 게시. (한 작업에 다 넣으면 러너 시간 한도로 취소됨)
- iOS 27 시뮬레이터 WebKit이 가끔 통째로 멈춘다: 단위 테스트는 3회 재시도 + `scripts/flaky_ok.py`가 마지막 결과로 판정. 장바구니 WebKit 테스트(`testCartAgreeThenCheckout`)는 시뮬레이터에서 건너뛰고 jsdom 8b가 같은 흐름을 검사.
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
| `DropFill/ClipboardView.swift` | 클립보드 기록 화면 (설정 맨 위 줄에서 들어감) |
| `Shared/ClipStore.swift` | 클립보드 기록 저장소. **앱과 키보드가 같이 컴파일**한다 (App Group 폴더의 `clips.json`) |
| `DropFillKeyboard/KeyboardViewController.swift` | 키보드 확장 "DropFill Clip": 기록을 눌러 입력, 열릴 때 클립보드 저장 |
| `*.entitlements` | App Group `group.app.personal.dropfill` (앱·키보드 둘 다) |
| `project.yml` | XcodeGen 설정 (CI에서 `xcodegen generate`) |

## 개인 탭 규칙

| 파일 | 역할 |
|---|---|
| `DropFill/Private/PrivacyLock.swift` | Face ID 잠금(`PrivacyLock`), 잠금 화면(`PrivateSectionGateView`), 앱 전환기 가림막 |
| `DropFill/Private/PrivateHubView.swift` | 개인 탭 목록. 새 모듈은 여기에 줄로 추가 |
| `DropFill/Features/CycleRadar/` | 모듈 1: `CycleCalculator`(순수 계산), `CycleModels`(SwiftData + `PrivateStore`), 알림, 화면 |

- 데이터는 SwiftData, `Application Support/Private/private.store`에 저장. 폴더는 iCloud 백업 제외 + `completeUnlessOpen` 보호.
- 앱이 백그라운드로 가면 다시 잠근다. 잠금을 끌 때도 인증한다.
- 모델에 칸을 추가할 땐 반드시 기본값을 줘서(SwiftData 가벼운 마이그레이션) 예전 기록이 남게 한다.
- 계산 규칙은 명세 3.1 그대로(버퍼, 신뢰도, 판정 보류). 바꾸면 `CycleCalculatorTests`도 같이 고친다.
- 피임 보장이 아니라는 안내 문구를 화면에서 빼지 않는다.
- 모듈 2 (`DropFill/Features/MediaVault/`, v2.2): `SiteDirectoryView`(사용자 사이트 목록, JSON 내보내기·가져오기), `StealthBrowser`(비영구 세션, 광고 차단, 팝업·외부 앱 이동 차단, 영상 주소 감지, 프록시), `VPNStatusMonitor`(`__SCOPED__` 터널 감지 + 단축어/앱 주소로 VPN 켜기), `VaultFileManager`(Vault 폴더, MP4/HLS 내려받기), `VaultListView`, `ABPlayerModel`+`ABLoopPlayerView`(A-B 루프, 히트맵, 하이라이트 릴, 엣징 스톱), `HighlightMath`(히트맵 피크, 가중치 셔플).
- 광고 차단 규칙 `DropFill/Resources/adblock_rules.json`: WebKit 규칙은 `|`(또는)와 `[^...]`를 못 쓰므로 도메인·경로마다 규칙 하나씩. `MediaVaultTests`가 시뮬레이터 WebKit으로 컴파일까지 검사.
- 새 SwiftData 모델은 `PrivateStore.models`에 추가.
- 모듈 3 (`DropFill/Features/HapticTrainer/`): `PFMTProgram`(12주 표, 역케겔 쿨다운 항상 마지막, 엣징 승급 규칙), `HapticCoachEngine`(CoreHaptics 4파형 + 비트, 엔진 자동 복구), `AudioPulseCoach`(AVAudioSourceNode 사인파, 이어폰일 때만 소리), `TrainingCue`(햅틱/소리 모드 묶음), `TrainerViews`.
  - 오디오 렌더 블록은 `nonisolated static`에서 만든다 (메인 액터 클로저를 오디오 스레드에서 부르면 Swift 6에서 죽음).
- 모듈 4 (`DropFill/Features/LibidoSync/`): `LibidoStateEngine`(4단계: 감도 리셋 > 실전 피크 > 에너지 비축 > 자유), `OptimalSaveAnalyzer`(관계 컨디션 × 직전 비축 시간·7일 횟수, 샘플 5개 이상), `SoloLogEditorView`, `SoftLockGate`(비축·리셋 중 사이트·보관함 열기 전 쉬어 가기, 우회 가능).
- 백업 (`DropFill/Features/Backup/`): `.vaultbak` = [버전 1B][Salt 16][Nonce 12][암호문][Tag 16], AES-GCM. 키는 **PBKDF2-SHA256 600,000회** (명세의 HKDF만으로는 비밀번호 대입에 약해서 바꿈). `BackupPayload`에 개인 탭 모델을 전부 넣고(영상 파일 제외), 새 모델을 만들면 여기에도 추가한다. 복원은 덮어쓰기 / UUID 병합.
  - Google Drive: `drive.file` 범위만, PKCE + `ASWebAuthenticationSession`, 토큰·자동 백업 비밀번호는 키체인(`AfterFirstUnlockThisDeviceOnly`). 클라이언트 ID는 사용자가 설정에 넣는다(코드에 넣지 말 것).
- Phase 3: `ShortsFeed`(세로 페이징 + AVPlayer 3칸 풀), `RhythmPacer`(마스터 클럭, 4가지 커브, 테두리 펄스·햅틱·이어폰 동기화, 플레이어·피드 위 HUD), `ChallengeDirector`(규칙 기반 미션, 연속 달성).
- 테스트에서 `@MainActor` 타입의 정적 함수를 부르면 컴파일 오류가 난다. 순수 계산 함수는 `nonisolated static`으로 두거나 테스트를 `@MainActor`로.
- 단위 테스트 창은 앱의 실제 `UIWindowScene`에 붙인다. iOS 27부터 장면 없는 `UIWindow(frame:)`은 배치되지 않아 웹뷰 크기가 0이 된다.

## 클립보드 기능 규칙

- iOS는 백그라운드에서 클립보드를 못 읽는다. 저장 시점은 **앱이 앞으로 올 때**와 **키보드가 열려 있을 때**(1.5초마다 changeCount 확인)뿐이다.
- `changeCount`가 바뀌었을 때만 내용을 읽는다(붙여넣기 확인창을 줄이려고). 숨김 표시(`org.nspasteboard.ConcealedType` 등)된 값은 읽지 않는다.
- 카드번호(룬 검사 통과 13~19자리)·통관부호(P+12자리)처럼 보이면 기본으로 저장하지 않는다.
- 50개 초과 시 고정 안 한 오래된 것부터 삭제. 기록은 기기 안 파일에만 저장, 네트워크 전송 코드 넣지 말 것.
- 키보드는 '전체 접근 허용'이 있어야 클립보드·공유 폴더를 쓸 수 있다. 없으면 안내 문구만 보여 준다.
- SideStore는 설치할 때 App Group 이름에 팀 ID를 붙이고 Info.plist `ALTAppGroups`에 적는다. 그래서 `ClipStore.groupCandidates()`가 여러 이름을 시도한다. 하드코딩 하나로 바꾸지 말 것.
- 서명 없이 빌드하면 entitlements가 빠지므로, CI가 빌드 뒤 ad-hoc 서명(`codesign -s -`)으로 entitlements를 넣는다.
- 테스트 중(`UITestMode.underTests`)에는 클립보드를 읽지 않는다 (시뮬레이터 붙여넣기 확인창 방지).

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

- 사용자에게 줄 변경을 올릴 때마다 `project.yml` 맨 위 `settings`의 `MARKETING_VERSION`(예: 2.0 → 2.1)과 `CURRENT_PROJECT_VERSION`(빌드 번호)을 올린다. 앱과 키보드가 이 값을 같이 쓴다 (CI가 같은지 검사).
- 번들 ID는 `app.personal.dropfill`(키보드 `.keyboard`). v2.0에서 예전 번들 ID에서 바꿨다. 또 바꾸면 SideStore가 새 앱으로 설치해서 저장된 설정이 안 넘어오니 바꾸지 말 것.
- IPA 파일명에는 버전을 넣는다: `DropFill-v<버전>.ipa` (워크플로가 자동으로 붙임).
- 앱 이름(`CFBundleName`, `CFBundleDisplayName`)은 **ASCII만** (앱 "DropFill", 키보드 "DropFill Clip"). SideStore가 앱 ID를 만들 때 한글 이름을 거절한다 (CI가 검사함).
- SideStore로 덮어쓰기 설치해도 저장된 설정·프로필·카드가 남아야 한다. 저장 구조를 바꾸면 `decodeIfPresent`로 예전 데이터도 읽히게 하고, `testOldProfileStillDecodes`/`testOldCardStillDecodes` 같은 테스트를 추가한다.
- 문서·설정만 바꾼 커밋은 메시지에 `[skip ci]`를 넣어 빌드를 건너뛴다.

## 문제를 고치는 방식

- 실제 사이트 체크아웃 화면은 CI에서 열 수 없다. 사이트 동작이 안 맞으면 사용자에게 **진단 모드**(설정 → 문제 해결 → 진단 모드 켜기 → 문제 화면에서 진단 결과 복사)를 부탁하고, 붙여 준 칸 목록을 보고 인식 규칙을 고친다.
- 고친 뒤에는 그 화면 구조를 흉내 낸 테스트를 `DropFillTests/`나 `js/test.js`에 추가한다.
- 완료 보고는 짧게: 원인, 바꾼 점, 테스트 결과, 새 IPA 버전.
