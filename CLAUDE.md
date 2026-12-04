# DropFill (드랍필) — Claude Code 작업 안내

Supreme KR · Palace KR 모바일 사이트용 개인 iOS 앱. WKWebView 브라우저에 사이트별 JS를 넣어
장바구니 담기 → 체크아웃 자동 이동 → 연락처·배송지·카드·통관 정보 자동입력까지 해 준다.
사용자 혼자 쓰는 앱이고, 출시하지 않고 무료 Apple ID로 SideStore/Sideloadly 사이드로드한다.
사이드로드 슬롯이 적어서 이 앱을 '슈퍼앱'처럼 키운다: v2.0부터 클립보드 기록(최대 50개) + 클립보드 키보드(DropFill Clip)가 들어 있다.
v2.1부터 **iOS 27 이상**, Xcode 27(CI `runs-on: xcode-27`)로 빌드하고, Face ID로 잠긴 **개인 탭**이 있다 (주기 레이더 · 컨디션 · 트레이너 · APEX CONTROL · 스텔스 브라우저 · 보관함).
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
- 탭: Supreme · Palace · 개인 · 설정 (v3.0에서 카메라 탭 삭제). 클립보드 기록·백업·저장 공간은 설정 탭에 있다.

## v3.0에서 없앤 것 (다시 넣지 말 것)

- 사용자 명세 `ios_superapp_master_update_spec.md`(저장소에는 없음) + 사용자 요청으로 **필름 카메라(FilmCameraKit), 로컬 AI 대화·이미지 생성(LocalAIKit), Google Drive 자동 백업**을 지웠다. 패키지 의존(mlx 등)도 없다.
- 개인 저장소 구조를 바꾸면 SwiftData가 저장소를 못 열어 기록 전체를 잃을 수 있어서, 없앤 기능의 모델 정의(`BackupSettings`, `InstalledAIModel`, `ScenarioPreset`, `LocalChatSession`, `LocalChatMessage`, `GeneratedImageItem`)는 `DropFill/Legacy/LegacyStoreModels.swift`에 **이름·칸 그대로** 남겼다. 지우거나 칸을 바꾸지 말 것.
- `StorageJanitor`: v3.0 첫 실행 때 한 번 `Application Support/Vault/AIModels`(받아 둔 AI 모델, 수십 GB)·`Vault/Generated`·`FilmCamera` 폴더와 Drive 키체인 토큰, 예전 AI 줄을 지운다. 설정 → 저장 공간에서 용량 보기·남은 파일·캐시 지우기.
- `NSCameraUsageDescription`은 APEX CONTROL(TrueDepth)용으로 남긴다. 사진 앱 권한은 없앴다.

## 디자인 (다크 OLED 벤토, v3.0)

- 토큰·컴포넌트는 `DropFill/DesignSystem/AppTheme.swift` 한 곳: 배경 `#000000`, 카드 `#111318`, 입력 `#1A1D24`, 테두리 흰색 8%. 의미 색 neonGreen(저위험·완료·VPN 양호) · neonAmber(주의·비축·PMS) · neonCrimson(고위험·PONR·**Supreme 포인트**) · neonCyan(역케겔·호흡·**Palace 포인트**) · neonViolet(보관함·APEX), 필요하면 neonPink(주기·APEX 강조).
- 화면은 `OLEDScroll { BentoCard { ... } }`로 만든다. 기본 `Form`/`List(.insetGrouped)`는 새로 쓰지 않는다. 카드 안 줄은 `FieldRow`·`ToggleRow`·`ValueRow`·`StepperRow`·`SliderRow`·`BentoRow`·`Hairline`, 버튼은 `PrimaryActionButton`, 상태는 `StatusPill`, 큰 수치는 `MetricRing`/`AppTheme.metric`.
  - 예외: 끌어서 순서 바꾸기·밀어서 지우기가 필요한 목록(즐겨찾기 관리, 클립보드)은 `List`를 쓰되 `.oledBackground()`로 검게.
- 앱 전체 `.preferredColorScheme(.dark)`. 탭 막대는 시스템 `Tab` API, 선택 색은 탭별 포인트 색. Supreme·Palace 탭이 보일 때만 탭 막대가 스크롤해도 작아지지 않게 `.never`, 개인·설정 탭은 `.onScrollDown` (사용자 요청).
- 웹 화면(Supreme·Palace·스텔스 브라우저)은 시계·배터리 줄 밑까지 깐다: `ignoresSafeArea(edges: .top)` + `scrollView.contentInsetAdjustmentBehavior = .always`로 처음엔 그 아래에서 시작, 위로 넘기면 그 공간까지 씀. 위 띠는 웹 위에 뜬 유리이고, 띠 높이만큼 **안전 영역**을 늘린다(`InsetWebContainer`의 `additionalSafeAreaInsets`). WebKit은 `contentInset`이 아니라 안전 영역으로 가려진 곳을 계산하므로, 이래야 페이지 맨 위 고정 장바구니·메뉴 막대가 띠에 가리지 않는다. 글씨가 보이게 `StatusBarShade`(창의 안전 영역 높이로 덮음). 띠를 접으면 안전 영역이 줄어드니 '맨 위' 판단은 펼친 상태 여백(`shownTopInset`)으로 하고, 접기·펼치기 직후 0.3초는 다시 바꾸지 않는다(깜빡임 방지).
- 드랍 카운트다운(`DropClock.swift`): 알림을 켠 사이트는 드랍 24시간 전 ~ 시작 10분 뒤까지 위 띠 아래에 표시. 시각은 사이트 응답 `Date` 헤더 6개로 기기 시계 오차를 잰 **서버 시간**(`ServerTimeMath.estimate`, 구간 겹치기 ±0.2초 안팎). 10분 안이면 막대를 접어도 보임. 새로고침·대기열 우회는 하지 않는다.
- 스텔스 브라우저 ⋯ 메뉴는 시스템 `Menu`가 아니라 직접 그린 유리 판(`morePanel`, v3.3). 시스템 메뉴는 '즐겨찾기' 항목이 아래 주소칸 위에 겹쳐 떠서 눌러도 반응이 없었고, 메뉴가 열린 걸 앱이 알 수 없어 주소칸 터치를 막을 수도 없었다. 판이 떠 있는 동안 주소칸은 `allowsHitTesting(false)`, 시트는 지연 없이 바로 띄운다.
- 즐겨찾기 버튼은 아래 줄 ★ 하나(v3.3, 예전 책·별 두 개를 합침): 목록 시트를 열고 맨 위 '지금 페이지'에서 추가·해제. 지금 페이지가 즐겨찾기면 별을 채움.
- 주소칸(`addressField`): 포커스가 없으면 주소(비면 안내 문구) 글자 버튼 하나만 보이고, TextField는 포커스를 받으려고 자리에만 있고 `opacity(0)`. 바뀔 때 애니메이션 없이 한 번에(교차 페이드로 글자가 겹치지 않게).
- 영상 재생(보관함 `ABPlayerModel`·피드 `ShortsPlayerPool`, v3.3): `automaticallyWaitsToMinimizeStalling`은 기본값(true) 그대로 (false면 준비 전 `play()`가 씹혀 첫 장면에서 멈춤). 재생 **의도**(`wantsPlay`/`paused`)와 **실제 상태**(`timeControlStatus` KVO → `display`)를 나누고, 버튼은 실제 상태를 따른다. 아이템이 `.readyToPlay`가 되거나 탐색이 끝나면(completion `finished`) 의도가 있을 때 `play()`를 한 번 더 넣는다. 준비 전 탐색은 미뤘다가 준비 뒤에. 계산은 `PlaybackSync`(테스트 있음). `isPlaying`은 실제 재생 중일 때만 true.
- 보관함 플레이어: 왼쪽 위아래 끌기 = 밝기만. 볼륨 끌기는 실수로 소리를 키울 수 있어 없앰. 플레이어는 가로 회전 가능(`OrientationController`, v3.3 빌드 24), 나머지 화면은 세로 고정.
- 9:16 채우기(v3.4, `VideoFill.swift`): 세로 화면 + 9:16보다 넓은 영상만 aspect-fill로 9:16 틀(세로 16)까지 키우고 양옆을 자른다. 늘려서 찌그러뜨리지 않는다. 720p 이하는 2배까지만(`VideoFillMath.lowResZoomCap`). 남는 위아래는 `AVPlayerItemVideoOutput`으로 0.5초에 한 번 가장자리 72점만 읽어 그라데이션(흐린 영상 겹치기 금지 — 120Hz GPU 부담). 채울 때만 출력을 붙이고 끄면 뗀다. 설정은 `VideoFillSettings`(UserDefaults `video.fill916`, 보관함·피드 공용), 두 손가락 핀치(보관함 플레이어·피드)와 보관함 ⋯ 메뉴. 좌우 끌기로 위치 옮기기는 사용자가 원치 않아 넣지 않음. '사람 쪽으로 맞추기'(기본 끔)는 Vision 사람 찾기 1초에 한 번.
- 페이스 메이커: 앱이 뒤로 갔다 오면 영상과 같이 멈춰 있다가 재생을 누를 때 같이 이어서 돈다(영상 없이 진동만 다시 돌지 않게).
- 스피커 무음 안전장치(`SpeakerGuard`, 기본 켬, 보관함 ⋯ 메뉴): 출력이 이어폰(유선·블루투스)이 아니면 보관함 플레이어·세로 피드를 무음으로 시작, 이어폰을 빼면 바로 무음. 플레이어 위 스피커 버튼으로 직접 켤 수 있음.
- 잠금 화면·제어 센터 '지금 재생 중'에 절대 안 뜨게(`MediaPrivacy`): 보관함·피드는 `.mixWithOthers` 세션(섞이는 세션은 Now Playing 앱이 안 됨) + `AVPlayerLayer`만 씀(`AVPlayerViewController`·`VideoPlayer` 금지). 비활성·백그라운드면 플레이어 멈춤, 스텔스 탭 `pauseAllMediaPlayback`, 백그라운드면 웹 재생 일시 중단 + `nowPlayingInfo = nil` + 대기열 유지(`KeepAlive`)·트레이너 소리가 없을 때만 오디오 세션 끔. 스텔스 브라우저는 PiP·AirPlay 끔, `navigator.mediaSession` 무력화 스크립트.
- 영상 위 플레이어 컨트롤(보관함 플레이어·쇼츠 피드·트레이너 세션)은 유리(`glassEffect`)를 그대로 써도 된다.
- 전문용어·설정 항목 아래에는 `MicroCaption`(12pt, `#94A3B8`)으로 1–2줄 쉬운 한국어 설명. 용어 설명은 `PlainLanguageGuide.entries` 한 곳에 넣고 `InfoTooltipButton(term:)`·`TechniqueGlossarySheet`가 같이 쓴다.
- **취소선 버그**: `Text("1~4주 ... 5~8주")`처럼 문자열 리터럴에 `~`가 두 번 있으면 마크다운 취소선이 된다. 공용 컴포넌트는 전부 `Text(verbatim:)`. 직접 `Text`를 쓸 땐 `Text(verbatim:)`/`Text(plain:)` 또는 범위를 `–`로. 마크다운이 필요하면 `MarkdownSafe.attributed`. CI가 리터럴을 검사한다.
- 문구는 짧은 한국어, 존댓말 '~요'. 그라데이션 남발·이모지 장식·'곧 추가됩니다' 자리표시 금지.

## 스텔스 브라우저 · 영상 다운로드 (v3.0)

- 열면 바로 Google. 아래 주소창(`AddressInput.resolve`: 주소 모양이면 이동, 아니면 Google 검색), 주소창을 누르면 즐겨찾기 빠른 그리드, 아래 줄 ★로 즐겨찾기 목록(지금 페이지 추가·해제).
- v3.1: **편의 우선**(사용자 요청). `BrowserTabs`(앱 전체 하나): 여러 탭, 새 탭·뒤에서 새 탭, 링크 길게 누르면 앱 안 메뉴(사파리로 안 보냄), target=_blank는 새 탭. 저장소는 `WKWebsiteDataStore(forIdentifier:)` 고정 UUID라 앱을 닫아도 쿠키·캐시·로그인 유지, 탭 주소도 되살림. `BrowserHistory`(Application Support/Browser/history.json, 3000개). '기록·쿠키 모두 지우기'만 전부 지움.
- 위쪽 내비게이션 막대는 숨기고 아래 유리(`glassEffect`) 주소창 + 버튼 줄. 손으로 아래로 넘기면 주소만 보이는 작은 캡슐로 접힘. 웹 아래 여백은 `scrollView.contentInset`으로 맞춤.
- 영상 목록: 포스터/첫 장면 썸네일, 파일 이름(`displayName`), 화질 높은 순 → 용량 → 새로 찾은 순, 20초 안에 찾은 건 '새로'.
- 영상 감지 4중: ① `MediaSniffer.script`를 **모든 프레임**(`forMainFrameOnly: false`)에 문서 시작 때 주입(fetch·XHR·media src 세터·PerformanceObserver) ② `decidePolicyFor navigationResponse`의 Content-Type ③ 저장 버튼을 누르면 `__dfRescan`이 하위 프레임까지 Shadow DOM 재검색 ④ 후보 시트(형식·용량·해상도·HLS 화질 선택).
- `RobustMediaDownloader` 4단계 폴백: 1 풀 헤더(쿠키·Referer·Origin·UA) URLSession → 2 HLS 직접 해석(`HLSPlaylist`, AES-128은 CommonCrypto, 조각 6개 병렬·3회 재시도, TS는 `TSRemuxer`로 MP4, 영상·소리 분리 재생목록은 합침) → 3 `AVAssetDownloadURLSession` → 4 브라우저 안 fetch(격리 스크립트 영역, 2MB Base64 조각 + 답장으로 흐름 조절, blob: 포함). 단계와 HTTP 코드를 진행 화면에 보여 준다.
  - **DRM(SAMPLE-AES, skd://, KEYFORMAT이 identity가 아님)은 저장하지 않는다.** 우회 코드 넣지 말 것.
- 썸네일 3단계(`VaultFiles.thumbnail`): ① 폴더째 저장된 HLS면 2~3번째 조각(TS는 `TSRemuxer`, fMP4는 초기화 조각을 붙여) ② `AVAssetImageGenerator` ③ 무음 `AVPlayer` + `AVPlayerItemVideoOutput`으로 4초 지점 캡처(.movpkg는 바로 ③). 보관함에 들어오면 `ThumbRepair`가 썸네일 없는 영상을 뒤에서 하나씩 다시 만듦.
- 저장 완료는 **시스템 알림을 보내지 않는다** (앱 안 토스트 + 개인 탭 '새 영상 N' 배지만).
- VPN: `VPNDirectoryService`가 VPN Gate 공개 API CSV를 읽어 추천 점수(속도 50%·핑 30%·접속자 20%, Ping>0·10Mbps 초과만) TOP 5, `NWConnection` 3초 TCP 테스트, `.ovpn`을 공유 시트로 OpenVPN Connect에 넘김. 인앱 프록시는 사용자가 넣거나 붙여 넣은 목록만 테스트·적용한다 (공개 프록시 목록을 앱이 긁어 오지 않음).

## APEX CONTROL v2.1 (`DropFill/Features/ApexControl/`, v3.0)

- 침실 암실·파트너 실전·120fps 시각 훈련. **이 폴더 안에서는 소리·진동 API를 절대 쓰지 않는다** (AVAudio·CoreHaptics·Feedback Generator·sensoryFeedback — CI가 검사). 휴대용 진동·이어폰 훈련은 기존 `HapticTrainer`.
- `Core/`: `ApexPhase`(12단계, 색·궤적·쉬운 소자막), `ProtocolPresets`(솔로 4 + 파트너 4), `HardcoreRule`(7개), `ApexSessionEngine`(코스 진행·끼어들기·규칙·AUTO-BRAKE/ZERO-DRIFT, 위상 누적기로 BPM이 바뀌어도 도형이 튀지 않음), `TrainingSessionRecord`·`CustomCourseModel`(SwiftData, 백업 포함).
- `HandsFree/`: `TrueDepthHoverController`(깊이 15–35cm 손, 얼굴·벽은 배경으로 익혀 제외(HoverPresenceTracker), 깊이만 달면 프레임이 안 올 수 있어 영상 출력도 붙임 → 1.5초 정지·좌우 스와이프, 제스처 간격 0.35초, APEX 화면의 '손 제스처 테스트'로 실기기 확인), `MattressCadenceMonitor`(100Hz 가속도 → 0.5–4Hz 주파수 분석), `GazeDwellController`(ARKit 얼굴 추적, 위쪽 모서리 1.5초). 호버와 시선은 같은 카메라라 동시에 못 쓴다. 판별 계산은 `HandsFreeMath.swift`(테스트 있음).
  - 깊이 맵 방향(세로로 든 폰에서 센서 행 = 화면 가로)은 실기기에서 확인 전이라 '좌우 반대로' 설정을 뒀다.
- 에어 호버 민감도: `HoverTuning`(멈춤 인식 1.0–2.5초, 인식 거리 25–50cm, 쓸기 길이 20–50%, `apex.hover.*` UserDefaults). APEX 홈·손 제스처 테스트에 슬라이더, 바꾸면 0.5초 뒤 센서를 다시 켬.
- `Rendering/`: `MotionGeometry.metal`([[stitchable]] `apexAura`·`apexBezel`, SwiftUI `colorEffect`) + `MotionStage`(TimelineView 120fps Canvas).
- 비상 탈출: 화면 위 왼쪽이나 오른쪽 모서리 한 곳을 한 손가락으로 2.5초 (예전 두 손가락 5초는 번거롭다는 요청으로 바꿈, `EmergencyExitCorners.holdSeconds`). 세션 중 백그라운드·앱 전환기는 검게.
- 시뮬레이터에는 TrueDepth·ARKit 얼굴 추적·실제 흔들림이 없어 CI는 계산·규칙·저장만 검사한다.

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
- 모듈 4 (`DropFill/Features/LibidoSync/`): `LibidoStateEngine`(5단계: 감도 리셋 > 관계 후 회복 > 실전 피크 > 에너지 비축 > 자유). 회복기면 `Result.recoveryEnds`로 개인 탭 홈에 남은 시간 표시. **사정은 솔로·관계 모두 셈**: 비축 시간은 마지막 사정부터, 7일 사정 합이 솔로 상한+3을 넘으면 감도 리셋(피로), 관계에서 사정 후 24시간은 '관계 후 회복'. 관계 기록의 비사정은 `count = 0`(칸 추가 없이, `LibidoLog.released`). `OptimalSaveAnalyzer`(관계 컨디션 × 직전 비축 시간·7일 사정 수, 샘플 5개 이상), `SoloLogEditorView`, `SoftLockGate`(비축·리셋 중 사이트·보관함 열기 전 쉬어 가기, 우회 가능).
- 백업 (`DropFill/Features/Backup/`): `.vaultbak` = [버전 1B][Salt 16][Nonce 12][암호문][Tag 16], AES-GCM. 키는 **PBKDF2-SHA256 600,000회** (명세의 HKDF만으로는 비밀번호 대입에 약해서 바꿈). `BackupPayload`에 개인 탭 모델을 전부 넣고(영상 파일 제외), 새 모델을 만들면 여기에도 추가한다. 복원은 덮어쓰기 / UUID 병합.
- Phase 3: `ShortsFeed`(세로 페이징 + AVPlayer 3칸 풀), `RhythmPacer`(마스터 클럭, 4가지 커브, 테두리 펄스·햅틱·이어폰 동기화, 플레이어·피드 위 HUD), `ChallengeDirector`(규칙 기반 미션, 연속 달성).
- 테스트에서 `@MainActor` 타입의 정적 함수를 부르면 컴파일 오류가 난다. 순수 계산 함수는 `nonisolated static`으로 두거나 테스트를 `@MainActor`로.
- 단위 테스트 창은 앱의 실제 `UIWindowScene`에 붙인다. iOS 27부터 장면 없는 `UIWindow(frame:)`은 배치되지 않아 웹뷰 크기가 0이 된다.

## 클립보드 기능 규칙

- 글뿐 아니라 이미지(PNG·JPEG·HEIC·GIF·WebP·TIFF, 한 장 15MB까지)도 원본 그대로 `Clipboard/Images`에 저장하고 키보드엔 180px 썸네일만 읽는다(키보드 메모리 한도). 키보드는 입력칸에 이미지를 직접 넣을 수 없어서 누르면 클립보드에 복사해 둔다.
- 키보드 스크롤: 목록 높이 고정(56), 긴 글은 앞 240자만 그림, 목록이 바뀌어도 스크롤 중이면 멈춘 뒤 다시 그림, 1.5초 확인은 키보드가 마지막으로 본 changeCount와 비교(자동 저장을 꺼도 매번 다시 그리지 않게).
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
- 설정 맨 아래에 '버전 · 빌드 · 커밋'이 보인다(`AppVersion.label`). 커밋은 Info.plist `DFGitCommit` = `$(DF_GIT_COMMIT)`, 기기용 빌드에서 CI가 `DF_GIT_COMMIT=${GITHUB_SHA::7}`로 넣고 맞는지 검사. 이미 낸 버전·빌드 번호를 다시 쓰지 말 것(빌드 24가 23과 같은 3.3 파일명을 덮어쓴 적 있음).
- 앱 이름(`CFBundleName`, `CFBundleDisplayName`)은 **ASCII만** (앱 "DropFill", 키보드 "DropFill Clip"). SideStore가 앱 ID를 만들 때 한글 이름을 거절한다 (CI가 검사함).
- SideStore로 덮어쓰기 설치해도 저장된 설정·프로필·카드가 남아야 한다. 저장 구조를 바꾸면 `decodeIfPresent`로 예전 데이터도 읽히게 하고, `testOldProfileStillDecodes`/`testOldCardStillDecodes` 같은 테스트를 추가한다.
- 문서·설정만 바꾼 커밋은 메시지에 `[skip ci]`를 넣어 빌드를 건너뛴다.

## 문제를 고치는 방식

- 실제 사이트 체크아웃 화면은 CI에서 열 수 없다. 사이트 동작이 안 맞으면 사용자에게 **진단 모드**(설정 → 문제 해결 → 진단 모드 켜기 → 문제 화면에서 진단 결과 복사)를 부탁하고, 붙여 준 칸 목록을 보고 인식 규칙을 고친다.
- 고친 뒤에는 그 화면 구조를 흉내 낸 테스트를 `DropFillTests/`나 `js/test.js`에 추가한다.
- 완료 보고는 짧게: 원인, 바꾼 점, 테스트 결과, 새 IPA 버전.
