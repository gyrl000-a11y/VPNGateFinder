import SwiftData
import SwiftUI

/// 설정 탭: 넉넉한 여백의 다크 카드 묶음 + 항목마다 1줄 쉬운 설명
struct SettingsView: View {
    @Bindable private var s = SettingsStore.shared
    private let lock = PrivacyLock.shared
    private let janitor = StorageJanitor.shared
    @State private var route: Route?
    @State private var glossary = false
    @State private var lastBackup: Date?

    enum Route: Hashable { case backupMake, backupRestore, clipboard, storage }

    private let regions = ["서울특별시", "부산광역시", "대구광역시", "인천광역시", "광주광역시", "대전광역시",
                           "울산광역시", "세종특별자치시", "경기도", "강원특별자치도", "충청북도", "충청남도",
                           "전북특별자치도", "전라남도", "경상북도", "경상남도", "제주특별자치도"]

    var body: some View {
        NavigationStack {
            OLEDScroll {
                HStack {
                    Spacer()
                    StatusPill(text: "로컬 암호화 전용", color: AppTheme.neonGreen)
                }
                backupCard
                clipboardCard
                autofillCard
                contactCard
                addressCard
                langCard
                englishCard
                cardCard
                paymentOptionCard
                queueCard
                alarmCard
                siteCard
                privateCard
                storageCard
                helpCard
                // 버전·빌드·커밋 (길게 눌러 복사). 다른 에이전트가 같은 버전으로 올려도 어느 코드인지 알 수 있게
                Text(verbatim: AppVersion.label(Bundle.main.infoDictionary))
                    .font(AppTheme.caption).foregroundStyle(AppTheme.textTertiary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("appVersionLabel")
            }
            .navigationTitle("설정")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("완료") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .navigationDestination(item: $route) { r in
                switch r {
                case .clipboard: ClipboardView()
                case .storage: StorageView()
                case .backupMake, .backupRestore:
                    if let c = PrivateStore.container {
                        BackupView(startRestore: r == .backupRestore).modelContainer(c)
                    }
                }
            }
            .sheet(isPresented: $glossary) { TechniqueGlossarySheet() }
            .task { lastBackup = BackupView.lastBackupDate() }
        }
    }

    // MARK: 카드들

    private var backupCard: some View {
        BentoCard {
            SectionHeaderRow(title: "수동 로컬 파일 백업", term: "AES-GCM") {
                StatusPill(text: lastBackup.map { "최근: " + Self.shortDate($0) } ?? "백업 없음",
                           color: lastBackup.map { Date().timeIntervalSince($0) < 7 * 86_400 } == true
                               ? AppTheme.neonGreen : AppTheme.neonAmber)
            }
            MicroCaption("개인 탭 기록을 암호화한 .vaultbak 파일 하나로 아이폰 파일 앱에 저장·복원해요. 영상 파일은 빠져서 보통 1MB 미만이에요.")
            if lastBackup == nil || Date().timeIntervalSince(lastBackup ?? .distantPast) > 7 * 86_400 {
                MicroCaption("정기적으로 파일 앱에 백업해 두세요.", color: AppTheme.neonAmber)
            }
            HStack(spacing: 10) {
                PrimaryActionButton(title: "백업 파일 만들기") { openBackup(.backupMake) }
                PrimaryActionButton(title: "파일에서 복원", color: AppTheme.textPrimary, filled: false) { openBackup(.backupRestore) }
            }
        }
    }

    private var clipboardCard: some View {
        BentoCard {
            Button { route = .clipboard } label: {
                BentoRow(icon: "doc.on.clipboard", color: AppTheme.neonCyan, title: "클립보드 기록",
                         caption: "복사한 글을 최대 50개까지 모아 두고 DropFill Clip 키보드로 붙여 넣어요.")
            }
            .buttonStyle(.plain)
        }
    }

    private var autofillCard: some View {
        BentoCard {
            SectionHeaderRow("자동입력")
            ToggleRow(title: "자동입력", caption: "체크아웃 화면의 연락처·배송지·카드 칸을 저장한 값으로 채워요.", isOn: $s.autofillOn)
            Hairline()
            ToggleRow(title: "담기 → 체크아웃 자동 진행", caption: "장바구니에 담기면 체크아웃 화면까지 알아서 넘어가요.",
                      isOn: $s.autoCheckoutOn)
            Hairline()
            ToggleRow(title: "필수 약관 동의 자동 체크", caption: "필수 동의만 체크하고 마케팅·전체 동의는 건드리지 않아요.",
                      isOn: $s.autoAgree, id: "toggle.autoAgree")
            Hairline()
            ToggleRow(title: "다시 열면 마지막 페이지에서 시작", isOn: $s.resumeLastPage)
            MicroCaption("최종 결제 버튼은 절대 누르지 않아요. 빨간 테두리로 표시만 해요. 대기열·캡차가 뜨면 진동과 알림으로 알려 주고 그동안 화면이 꺼지지 않아요.",
                         color: AppTheme.textTertiary)
        }
    }

    private var contactCard: some View {
        BentoCard {
            SectionHeaderRow("연락처")
            FieldRow(title: "이메일", text: $s.profile.email, placeholder: "예: name@example.com", keyboard: .emailAddress, id: "email")
            Hairline()
            FieldRow(title: "휴대폰", text: $s.profile.phone, placeholder: "010-0000-0000", keyboard: .phonePad, id: "phone")
        }
    }

    private var addressCard: some View {
        BentoCard {
            SectionHeaderRow("배송지")
            FieldRow(title: "성", text: $s.profile.lastName, placeholder: "예: 홍", id: "lastName")
            Hairline()
            FieldRow(title: "이름", text: $s.profile.firstName, placeholder: "예: 길동", id: "firstName")
            Hairline()
            FieldRow(title: "우편번호", text: $s.profile.postal, placeholder: "예: 04524", keyboard: .numberPad, id: "postal")
            Hairline()
            HStack {
                Text(verbatim: "시/도").font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Picker("시/도", selection: $s.profile.province) {
                    Text(verbatim: "선택").tag("")
                    ForEach(regions, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .pickerStyle(.menu)
            }
            .frame(minHeight: 40)
            Hairline()
            FieldRow(title: "시/군/구", text: $s.profile.city, placeholder: "예: 중구", id: "city")
            Hairline()
            FieldRow(title: "도로명 주소", text: $s.profile.address1, placeholder: "예: 세종대로 1", id: "address1")
            Hairline()
            FieldRow(title: "상세주소", text: $s.profile.address2, placeholder: "예: 101동 1001호", id: "address2")
            if !addressPreview.isEmpty {
                Text(verbatim: "입력된 주소: \(addressPreview)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.neonGreen)
                    .accessibilityIdentifier("addressPreview")
            }
            MicroCaption("입력하는 즉시 저장돼요. 상세주소는 동·호수까지 적어 두면 체크아웃의 '아파트, 동, 호수' 칸에 들어가요.")
        }
    }

    private var langCard: some View {
        BentoCard {
            SectionHeaderRow("사이트별 주소 언어")
            langRow("Supreme", $s.supremeLang, id: "lang.supreme")
            langRow("Palace", $s.palaceLang, id: "lang.palace")
            MicroCaption("체크아웃에 어떤 주소를 넣을지 정해요. 기본값은 Supreme 영문, Palace 한글이에요.")
        }
    }

    private func langRow(_ name: String, _ v: Binding<AddressLang>, id: String) -> some View {
        HStack {
            Text(verbatim: name).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Picker(name, selection: v) {
                ForEach(AddressLang.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .pickerStyle(.segmented).frame(width: 150)
            .accessibilityIdentifier(id)
        }
    }

    private var englishCard: some View {
        BentoCard {
            SectionHeaderRow("영문 배송지")
            FieldRow(title: "성 (영문)", text: $s.profile.lastNameEn, placeholder: "예: KIM", id: "lastNameEn")
            Hairline()
            FieldRow(title: "이름 (영문)", text: $s.profile.firstNameEn, placeholder: "예: GILDONG", id: "firstNameEn")
            Hairline()
            ValueRow(title: "시/도 (영문)", value: s.profile.province.isEmpty ? "위 시/도를 고르면 자동" : s.profile.provinceEn)
            Hairline()
            FieldRow(title: "City (시/군/구)", text: $s.profile.cityEn, placeholder: "예: Jung-gu", id: "cityEn")
            Hairline()
            FieldRow(title: "Address 1 (도로명)", text: $s.profile.address1En, placeholder: "예: 1, Sejong-daero", id: "address1En")
            Hairline()
            FieldRow(title: "Address 2 (상세)", text: $s.profile.address2En, placeholder: "예: 101-dong 1001-ho", id: "address2En")
            Button { s.profile.fillEnglishFromKorean() } label: {
                Label("한글 배송지로 자동 채우기", systemImage: "character.book.closed")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.neonCyan)
            .accessibilityIdentifier("fillEnglish")
            Link(destination: URL(string: "https://www.juso.go.kr/")!) {
                Label("공식 영문 주소 확인 (도로명주소 안내)", systemImage: "safari")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(AppTheme.textSecondary)
            if !englishPreview.isEmpty {
                Text(verbatim: "영문 주소: \(englishPreview)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.neonGreen)
                    .accessibilityIdentifier("englishPreview")
            }
            MicroCaption("자동 채우기는 한글을 로마자로 바꾼 값이라 공식 표기와 다를 수 있어요. 우편번호·전화·이메일은 한글 배송지 값을 같이 써요.")
        }
    }

    private var cardCard: some View {
        BentoCard {
            SectionHeaderRow("카드")
            FieldRow(title: "카드 번호", text: $s.card.number, placeholder: "0000 0000 0000 0000", keyboard: .numberPad, id: "ccNumber")
            Hairline()
            FieldRow(title: "소유자 (영문)", text: $s.card.name, placeholder: "HONG GILDONG", id: "ccName")
            Hairline()
            FieldRow(title: "유효기간 월", text: $s.card.month, placeholder: "MM", keyboard: .numberPad, id: "ccMonth")
            Hairline()
            FieldRow(title: "유효기간 연도", text: $s.card.year, placeholder: "YY", keyboard: .numberPad, id: "ccYear")
            Hairline()
            FieldRow(title: "CVC", text: $s.card.cvc, placeholder: "000", keyboard: .numberPad, secure: true, id: "ccCsc")
            MicroCaption(s.cardInKeychain
                         ? "카드 정보는 이 기기 키체인에만 저장돼요. 결제 화면의 카드 입력칸(Shopify 등)에만 채워져요."
                         : "키체인 저장이 안 돼서 앱 내부 저장소에 보관 중이에요.")
        }
    }

    private var paymentOptionCard: some View {
        BentoCard {
            SectionHeaderRow("결제 옵션 (본인확인 · 통관)")
            FieldRow(title: "생년월일", text: $s.card.birth, placeholder: "예: 19900101", keyboard: .numberPad, id: "birth")
            Hairline()
            FieldRow(title: "개인통관고유부호", text: $s.card.customs, placeholder: "예: P123456789012", keyboard: .asciiCapable, id: "customs")
            Hairline()
            FieldRow(title: "카드 비밀번호 앞 2자리", text: $s.card.pin2, placeholder: "••", keyboard: .numberPad, secure: true, id: "pin2")
            if !s.card.customs.isEmpty && !s.card.customsLooksValid {
                MicroCaption("개인통관고유부호는 P로 시작하는 13자리예요 (P + 숫자 12개).", color: AppTheme.neonCrimson)
            }
            if !s.card.birth.isEmpty && s.card.birthDigits.count != 8 {
                MicroCaption("생년월일은 8자리로 적어 주세요 (예: 19900101).", color: AppTheme.neonCrimson)
            }
            MicroCaption("Supreme 결제 옵션 칸에 칸 모양에 맞춰 1990-01-01, 900101 같은 형식으로 바꿔 넣어요. 카드와 함께 키체인에 저장돼요.")
        }
    }

    private var queueCard: some View {
        BentoCard {
            SectionHeaderRow("대기열")
            ToggleRow(title: "대기 중 백그라운드 유지",
                      caption: "대기열·캡차 화면에 있을 때만 무음 오디오로 앱을 깨워 둬서 통과 알림을 받을 가능성이 높아져요. 배터리를 더 써요.",
                      isOn: $s.keepAliveInQueue)
        }
    }

    private var alarmCard: some View {
        BentoCard {
            SectionHeaderRow("드랍 시간 알림 · 카운트다운")
            alarmRow("Supreme", $s.supremeAlarm)
            Hairline()
            alarmRow("Palace", $s.palaceAlarm)
            MicroCaption("매주 정해진 요일·시간 5분 전과 1분 전에 알려 줘요. 발매 시간은 공지를 보고 맞춰 주세요.")
            MicroCaption("켜 둔 사이트는 드랍 24시간 전부터 화면 위에 카운트다운이 떠요. 사이트 서버 시계에 맞춰 세고, 누르면 다시 맞춰요.")
        }
    }

    private static let weekdays = ["일", "월", "화", "수", "목", "금", "토"]

    @ViewBuilder
    private func alarmRow(_ name: String, _ a: Binding<DropAlarmSetting>) -> some View {
        ToggleRow(title: name, isOn: a.enabled)
        if a.wrappedValue.enabled {
            HStack {
                Picker("요일", selection: a.weekday) {
                    ForEach(1...7, id: \.self) { Text(verbatim: Self.weekdays[$0 - 1] + "요일").tag($0) }
                }
                .pickerStyle(.menu)
                Spacer()
                DatePicker("시간", selection: Binding(
                    get: {
                        Calendar.current.date(bySettingHour: a.wrappedValue.minutes / 60,
                                              minute: a.wrappedValue.minutes % 60, second: 0, of: Date()) ?? Date()
                    },
                    set: { d in
                        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                        a.wrappedValue.minutes = (c.hour ?? 11) * 60 + (c.minute ?? 0)
                    }
                ), displayedComponents: .hourAndMinute)
                .labelsHidden()
            }
        }
    }

    private var siteCard: some View {
        BentoCard {
            SectionHeaderRow("사이트")
            FieldRow(title: "Supreme 홈", text: $s.supremeHome, placeholder: Site.supreme.defaultHome, keyboard: .URL, id: "supremeHome")
            Hairline()
            FieldRow(title: "Palace 홈", text: $s.palaceHome, placeholder: Site.palace.defaultHome, keyboard: .URL, id: "palaceHome")
            Hairline()
            FieldRow(title: "카드 허용 도메인", text: $s.extraCardHosts, placeholder: "쉼표로 구분", keyboard: .URL, id: "extraCardHosts")
            MicroCaption("결제창이 다른 결제사 도메인이면 여기에 도메인을 넣어야 카드가 채워져요. 예: pay.example.com")
        }
    }

    private var privateCard: some View {
        BentoCard {
            SectionHeaderRow("보안 · 개인 탭")
            ToggleRow(title: "\(lock.methodName) 잠금",
                      caption: "개인 탭을 열 때마다 인증해요. 앱을 나가면 다시 잠기고 앱 전환기 화면에서도 가려져요. 끌 때도 인증이 필요해요.",
                      isOn: Binding(get: { lock.lockEnabled }, set: { lock.setEnabled($0) }))
        }
    }

    private var storageCard: some View {
        BentoCard {
            Button { route = .storage } label: {
                BentoRow(icon: "internaldrive", color: AppTheme.neonAmber, title: "저장 공간",
                         caption: "앱이 쓰는 용량을 보고, 예전 AI 모델 파일·임시 파일을 지워요.",
                         value: janitor.usage.total > 0 ? StorageJanitor.format(janitor.usage.total) : nil)
            }
            .buttonStyle(.plain)
        }
        .task { await janitor.measure() }
    }

    private var helpCard: some View {
        BentoCard {
            Button { glossary = true } label: {
                BentoRow(icon: "questionmark.circle", color: AppTheme.neonViolet, title: "용어 · 동작 미니 사전",
                         caption: "케겔·역케겔·엣징·황체기 같은 용어의 쉬운 뜻과 하는 법을 모아 뒀어요.")
            }
            .buttonStyle(.plain)
            Hairline()
            ToggleRow(title: "진단 모드",
                      caption: "자동입력이 안 되는 칸이 있으면 켜고 그 화면을 다시 열어요. 아래 막대의 벌레 버튼에서 칸 목록(입력값은 빼고)을 복사해 보내 주면 인식 규칙을 고칠 수 있어요.",
                      isOn: $s.diagMode, id: "toggle.diag")
        }
    }

    // MARK: 도우미

    private func openBackup(_ r: Route) {
        // 백업에는 개인 탭 기록이 들어가므로 잠금을 쓰는 중이면 먼저 인증
        Task {
            if await lock.authenticate(reason: "개인 기록 백업을 열어요") { route = r }
        }
    }

    private static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'오늘' HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }

    private var englishPreview: String {
        let p = s.profile
        return [p.address2En, p.address1En, p.cityEn, p.province.isEmpty ? "" : p.provinceEn, p.postal]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var addressPreview: String {
        let p = s.profile
        return [p.postal, p.province, p.city, p.address1].filter { !$0.isEmpty }.joined(separator: " ")
            + (p.address2.isEmpty ? "" : ", " + p.address2)
    }
}

/// 설정 → 저장 공간
struct StorageView: View {
    private let janitor = StorageJanitor.shared

    var body: some View {
        OLEDScroll {
            BentoCard {
                SectionHeaderRow("앱이 쓰는 공간")
                Text(verbatim: StorageJanitor.format(janitor.usage.total))
                    .font(AppTheme.metric).foregroundStyle(AppTheme.neonAmber)
                MicroCaption("아이폰 설정 → 일반 → iPhone 저장 공간 → DropFill의 '문서 및 데이터'와 같은 내용이에요. 지운 뒤 숫자가 바뀌기까지 몇 분 걸릴 수 있어요.")
                Hairline()
                ValueRow(title: "보관함 영상", value: StorageJanitor.format(janitor.usage.media),
                         caption: "개인 탭 보관함에 저장한 영상이에요. 보관함에서 지울 수 있어요.")
                Hairline()
                ValueRow(title: "개인 기록", value: StorageJanitor.format(janitor.usage.privateStore))
                Hairline()
                ValueRow(title: "예전 AI 모델 · 생성 이미지", value: StorageJanitor.format(janitor.usage.leftovers),
                         caption: "v2.6 로컬 AI가 받아 둔 모델 파일이에요. 기능을 없애서 더는 쓰지 않아요.",
                         valueColor: janitor.usage.leftovers > 0 ? AppTheme.neonCrimson : AppTheme.textSecondary)
                Hairline()
                ValueRow(title: "임시 파일 · 캐시", value: StorageJanitor.format(janitor.usage.caches))
            }
            PrimaryActionButton(title: "예전 AI 모델 파일 지우기", icon: "trash", color: AppTheme.neonCrimson,
                                busy: janitor.cleaning) {
                Task { await janitor.removeLeftovers() }
            }
            .disabled(janitor.cleaning || janitor.usage.leftovers == 0)
            PrimaryActionButton(title: "임시 파일 · 캐시 비우기", icon: "sparkles", color: AppTheme.textPrimary, filled: false) {
                Task { await janitor.clearCaches() }
            }
            .disabled(janitor.cleaning)
            if let r = janitor.lastResult {
                MicroCaption(r, color: AppTheme.neonGreen)
            }
            MicroCaption("보관함 영상·기록·설정·카드는 이 화면에서 지워지지 않아요.", color: AppTheme.textTertiary)
        }
        .navigationTitle("저장 공간")
        .navigationBarTitleDisplayMode(.inline)
        .task { await janitor.measure() }
        .refreshable { await janitor.measure() }
    }
}

/// 설정 맨 아래 버전 줄: "DropFill 버전 3.4 · 빌드 25 · 커밋 abc1234"
enum AppVersion {
    /// Info.plist의 DFGitCommit (CI가 빌드할 때 넣음, 직접 빌드하면 비어 있음)
    static let commitKey = "DFGitCommit"

    static func label(_ info: [String: Any]?) -> String {
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        let c = (info?[commitKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var s = "DropFill 버전 \(v) · 빌드 \(b)"
        if !c.isEmpty { s += " · 커밋 \(c.prefix(7))" }
        return s
    }
}
