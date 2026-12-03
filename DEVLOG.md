# DropFill 개발일지 (DEVLOG)

## v3.3 (빌드 24) — 2026-12-03

### 1. 수정 원인
- **통합 활동 달력 부재**: 기존 `SoloLogEditorView`가 솔로 사정만 기록·수정할 수 있어 비사정 엣징과 파트너 관계 기록을 날짜별로 관리하기 어려웠음.
- **챌린지 다양성·목표 유연성 부족**: 영상 ON 챌린지에서 비사정 엣징 목표를 선택하기 어렵고, 항목별 잠금 리롤 및 변주 룰·배속 랜덤 요소가 제한적이었음.
- **쿨다운 행동 지시 모호 및 중앙 시야 가림**: 쿨다운 중 진동·원형 애니메이션만 표시되어 구체적인 행동(들숨/날숨/역케겔/재개 준비)을 즉시 파악하기 어렵고 중앙 화면을 가렸음.
- **비사정 엣징 안전/추이 기능 부족**: 종료 후 선택형 2분 역케겔 쿨다운, 같은 날 반복·장시간·심야 안내 배너, 첫 임계점 도달 시간 추이 기록이 없었음.
- **CoreHaptics 진동 끊김·먹통 및 재귀 복구**: 앱 백그라운드 복귀 또는 `AVAudioSession` 변경 후 `CHHapticEngine`이 멈추는 문제와 함께 `AudioPulseCoach.start()` 중 세션 복구 훅 재진입 위험을 차단(`isRecovering` 가드 + 0.35초 포그라운드 디바운스 + `AudioPulseCoach` 인터럽션 복구).
- **HUD 테두리 펄스 시인성·완성도 개선**: 얇은 외곽선 대신 4면 안쪽으로 자연스럽게 번지는 두꺼운 `LinearGradient` 비네팅 + 코너 아우라 + 액센트 림(`EdgePulseOverlayView`)으로 리뉴얼.
- **플레이어/피드/홈 잔여 버그 수정**: `PrivateHubView` 케겔 배지 `"0주차"`(`currentProgramWeek` 대신 `week`) 수정, `HighlightShortsFeedView` `loopClip` 미반영·`coolTask` 중복·목표 타이머 미갱신 수정, `ABLoopPlayerView` 시트→피드 전환(`onDismiss`)·백그라운드 페이스메이커 정지·상단 오버레이 겹침 해소, `VaultListView` 히트맵 피크 빈 화면 진입 차단.
- **추가 편의 기능**: 플레이어 가로 모드 1줄 컴팩트 하단 바, 비사정 챌린지 완료 시 달력 자동 기록 토글, 세로 피드 최하단 3pt 구간 진행 막대, 트레이너 설정 `진동·신호 테스트(1초)` 버튼, 통합 활동 달력 주기(저위험·가임기·생리) 미세 배경 힌트 추가.
- **보관함 썸네일 비율 불일치**: 세로·가로 영상이 16:10 2열 카드에서 잘리거나 공간 효율이 떨어짐.
- **세로 피드·하이라이트 릴 이원화**: 두 기능이 분리되어 있었고, 피드에서 `MediaPrivacy.prepareVaultPlayback()` 직후 `HapticCoachEngine`이 복구되지 않아 HUD 진동이 꺼지는 문제가 있었음.
- **플레이어 가로 회전 미지원 & 중앙 일시정지 UI 가림**: `UISupportedInterfaceOrientations`가 세로 고정이라 누워서 볼 때나 가로 영상 시청이 불편했고, 일시정지 시 정중앙 76×76 큰 버튼이 화면을 가렸음.

---

### 2. 변경 파일
- `project.yml`: `MARKETING_VERSION` 3.3, `CURRENT_PROJECT_VERSION` 24, `UISupportedInterfaceOrientations` 가로/세로 지원 추가
- `DropFill/Views.swift`: `OrientationPolicy`, `OrientationController`, `DropFillAppDelegate` 추가, `.active` 복귀 시 `HapticCoachEngine.shared.handleForegroundRecovery()` 호출
- `DropFill/Features/LibidoSync/LibidoEngine.swift`: `DayActivitySummary` 추가
- `DropFill/Features/LibidoSync/LibidoViews.swift`: `SoloLogEditorView` 통합 활동 달력(3색 점·월간 합계) 및 `DayActivitySheet`(솔로·비사정 엣징·파트너 관계 추가/수정/삭제) 구현
- `DropFill/Features/ChallengeDirector/ChallengeDirector.swift`: `ChallengeGoalFilter`, `ChallengeFinishGoal`, `ChallengeVideoSource`, `ChallengeTwistRule`, `ChallengeLocks` 및 항목별 잠금 리롤 구현
- `DropFill/Features/RhythmPacer/CooldownGuide.swift` *(신규)*: `CooldownGuide` + 상단/하단 슬림 유리 캡슐 `CooldownGuideCapsule`
- `DropFill/Features/RhythmPacer/RhythmPacerEngine.swift`: `breakRemainingSec`, 햅틱 복구 훅 등록/해제, `CooldownGuideCapsule` 적용, 비활성 복귀 자동 재개
- `DropFill/Features/HapticTrainer/TrainerModels.swift`: `EdgingSessionLog.firstThresholdSec`, `TrainerSettings.postEdgingCooldownEnabled`, `EdgingAdvisor`(과부하·심야 배너, 추이 요약) 추가
- `DropFill/Features/HapticTrainer/TrainerViews.swift`: 2분 역케겔 쿨다운 옵션+원탭 스킵, 과부하·심야 비차단 배너, 비사정 엣징 추이 카드, `KegelRunner`/`EdgingRunner` 햅틱 복구 훅
- `DropFill/Features/HapticTrainer/HapticCoachEngine.swift`: `HapticRecoveryPolicy`, `ensureRunning()` (`isAutoShutdownEnabled = false`), 포그라운드/오디오 인터럽션/세션 변경 복구 및 루프 복구 훅, `AudioPulseCoach` 연동
- `DropFill/Features/Backup/VaultBackupManager.swift`: `Edge.firstThreshold`, `TrainerSet.postCooldown` 백업/복원 및 구버전 JSON 역호환
- `DropFill/Features/MediaVault/MediaPrivacy.swift`: `prepareVaultPlayback()` 직후 `HapticCoachEngine.shared.recoverAfterAudioSessionChange()` 호출
- `DropFill/Features/MediaVault/VaultListView.swift`: 1:1 정방형 썸네일 + 가로 3열 `LazyVGrid`, 축소 배지, 통합 피드 진입 버튼
- `DropFill/Features/ShortsFeed/ShortsFeed.swift`: `HighlightFeedBuilder` + 통합 세로 피드(전체/히트맵 피크/현재 영상/태그·별점 + 셔플↔순서 + 루프↔자동 다음), HUD 진동 복구, 상단 쿨다운 캡슐, 구석 일시정지 배지
- `DropFill/Features/MediaVault/ABPlayerModel.swift`: `baseRate` 지원 및 `edgingStop()` 시 `ensureRunning()` 호출
- `DropFill/Features/MediaVault/ABLoopPlayerView.swift`: 가로 회전 지원(`[가로/세로 강제 전환]` 버튼 + 닫기 시 세로 복귀), 중앙 큰 일시정지 버튼 제거 + 구석 배지·하단 작은 버튼, 상단 쿨다운 캡슐, `ClipListSheet` 피드 연결
- `DropFillTests/V33UpdateTests.swift` *(신규)*: v3.3 핵심 로직 단위 테스트 7종

---

### 3. 구현 요약
1. **통합 활동 달력 (`SoloLogEditorView` / `DayActivitySheet`)**: 날짜별 솔로(앰버)·비사정 엣징(시안)·파트너 관계(핑크) 3색 점 표시 및 추가·수정·삭제 지원. 저장·삭제 즉시 `LibidoStateEngine`과 `OptimalSaveAnalyzer`에 반영.
2. **오늘의 챌린지 개선 (`SoloChallengeDirector`)**: 상단 `[전체 / 비사정 전용 / 마무리 포함]` 필터, 영상 ON 비사정 엣징 허용, 영상 소스 4종·커브 4종·스톱 3–6회·배속(0.75x/1.0x/1.25x)·변주 룰 확대, 항목별 잠금 후 리롤 지원.
3. **쿨다운 행동 지시 (`CooldownGuideCapsule`)**: 화면 중앙을 가리지 않는 상단 슬림 유리 캡슐로 들숨/날숨/재개 준비 단계별 한글 행동 지시 실시간 표시.
4. **비사정 엣징 고도화 (`EdgingAdvisor`, `EdgingPacerView`)**: 종료 시 2분 역케겔·복식호흡 쿨다운(설정 토글 On/Off + 원탭 바로 건너뛰기), 당일 반복·15분 경과·심야(23:00–03:00) 비차단 안내 배너, 첫 임계점 도달 시간 등 추이 기록·표시.
5. **CoreHaptics 진동 복구 (`HapticCoachEngine`)**: `ensureRunning()` + `isAutoShutdownEnabled = false`, `didBecomeActive`·`interruptionNotification`·`mediaServicesWereReset`·오디오 세션 변경 시 자동 재기동 및 실행 중 루프 복구(APEX CONTROL 무음·무진동 규칙 유지).
6. **미디어 금고 3열 정방형 (`VaultListView`)**: `aspectRatio(1)` + `scaledToFill` + `clipped`로 1:1 정방형 통일, 가로 3열 `LazyVGrid` 및 배지 축소.
7. **통합 세로 피드 (`HighlightShortsFeedView`)**: 세로 피드+하이라이트 릴 단일 통합(전체 클립 릴 / 히트맵 피크 / 현재 영상 클립 / 태그·별점 + 가중치 셔플↔순서대로 + 단일 루프↔자동 다음) 및 HUD 햅틱 자동 복구.
8. **플레이어 가로 회전 (`ABLoopPlayerView`, `OrientationController`)**: 평소 탭 세로 고정, 플레이어 진입 시 자유 회전 허용 + 상단 `[가로/세로 강제 전환]` 버튼(회전 잠금 상태에서도 전환) + 닫을 때 세로 자동 복귀.
9. **일시정지 중앙 UI 제거 (`ABLoopPlayerView`, `HighlightShortsFeedView`)**: 중앙 큰 아이콘 제거, 하단 작은 재생/일시정지 버튼 + 좌측 상단 구석의 작은 반투명 `'일시정지'` 캡슐 배지만 표시.

---

### 4. 실기기(iPhone 18 Pro) 테스트 체크리스트
- [ ] 통합 활동 달력에서 솔로·비사정 엣징·파트너 관계(컨디션 점수, 사정 토글) 추가/수정/삭제 후 대시보드 비축 시간과 7일 횟수 즉시 반영 확인
- [ ] 오늘의 챌린지에서 `[비사정 전용]` 선택 시 영상 ON 미션이 나오는지, 항목별 잠금 후 `잠금 외 다시 뽑기` 동작 확인
- [ ] 챌린지·플레이어·피드·트레이너 쿨다운 중 중앙을 가리지 않고 상단 유리 캡슐에 한글 행동 지시가 단계별로 바뀌는지 확인
- [ ] 비사정 엣징 종료 시 2분 역케겔 쿨다운 표시 및 `바로 건너뛰기` 원탭 동작, 15분 경과/심야/당일 중복 배너가 실행을 막지 않고 표시되는지 확인
- [ ] 페이스메이커/케겔/엣징 실행 중 앱 백그라운드 전환 후 복귀, 또는 통합 피드 HUD 켤 때 진동이 끊기지 않고 계속 동작하는지 확인
- [ ] 미디어 금고 3열 1:1 정방형 썸네일 및 세로/가로 영상 크롭 확인
- [ ] 통합 세로 피드에서 필터 칩·가중치 셔플↔순서대로·루프↔자동 다음 전환 확인
- [ ] `ABLoopPlayerView` 진입 후 기기 회전 및 회전 잠금 상태에서 상단 `[가로/세로 강제 전환]` 버튼 동작, 닫기 시 세로 복귀 확인
- [ ] 일시정지 시 화면 정중앙이 비어 있고 구석 `'일시정지'` 배지와 하단 작은 버튼만 보이는지 확인
- [ ] 잠금화면/제어센터에 Now Playing이 뜨지 않는지, APEX CONTROL 폴더 무음·무진동 유지 확인
