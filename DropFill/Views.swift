import FilmCameraKit
import LocalAIKit
import SwiftUI
import UIKit

@main
struct DropFillApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var bgTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        UITestMode.prepareSettings()
        if !UITestMode.underTests {
            Notifier.shared.setup()
            DropAlarm.reschedule()
        }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
            .onChange(of: phase) { _, p in
                if p == .background {
                    PrivacyLock.shared.lock()
                    // 백그라운드에서 GPU 메모리를 쥐고 있으면 iOS가 앱을 바로 종료함
                    OnDeviceModelSession.shared.unloadAll()
                    CookieKeeper.save()
                    // 잠깐이라도 더 살아 있도록 (iOS가 약 30초 허용)
                    bgTask = UIApplication.shared.beginBackgroundTask {
                        UIApplication.shared.endBackgroundTask(bgTask)
                        bgTask = .invalid
                    }
                } else if p == .active {
                    if bgTask != .invalid {
                        UIApplication.shared.endBackgroundTask(bgTask)
                        bgTask = .invalid
                    }
                    ClipModel.shared.captureOnActivate()
                    // Drive에 연결돼 있을 때만 개인 저장소를 연다 (실행할 때마다 DB를 열지 않게)
                    if GoogleDriveBackupService.shared.signedIn {
                        Task { await GoogleDriveBackupService.shared.autoBackupIfDue(PrivateStore.container) }
                    }
                }
            }
    }
}

struct ContentView: View {
    // @StateObject: 웹뷰가 든 모델을 화면이 다시 만들어져도 한 번만 생성 (@State는 매번 새로 만듦)
    // 단위 테스트 호스트로 뜰 때도 실제 사이트를 열지 않음 (영상·WebGL이 테스트 WebKit을 막음)
    @StateObject private var supreme = BrowserModel(site: .supreme, autoload: !UITestMode.underTests)
    @StateObject private var palace = BrowserModel(site: .palace, autoload: !UITestMode.underTests)
    // 실행 인자 "-startTab palace" 로 시작 탭 지정 가능 (테스트용)
    @State private var tab = UserDefaults.standard.string(forKey: "startTab") ?? Site.supreme.rawValue
    @Environment(\.scenePhase) private var phase
    @Bindable private var camera = CameraRouter.shared

    var body: some View {
        TabView(selection: $tab) {
            Tab("Supreme", systemImage: "s.square.fill", value: Site.supreme.rawValue) {
                BrowserScreen(model: supreme)
            }
            .badge(supreme.gate == .none ? nil : Text("!"))
            Tab("Palace", systemImage: "triangle", value: Site.palace.rawValue) {
                BrowserScreen(model: palace)
            }
            .badge(palace.gate == .none ? nil : Text("!"))
            // 카메라 탭은 누르면 전체 화면 카메라를 띄우고 원래 탭으로 돌아감
            Tab("카메라", systemImage: "camera.aperture", value: "camera") {
                Color.black
            }
            Tab("개인", systemImage: "lock.fill", value: "private") {
                PrivateSectionGateView { PrivateHubView() }
            }
            Tab("설정", systemImage: "gearshape", value: "settings") {
                SettingsView()
            }
        }
        // 스크롤하면 탭 막대가 작아져 웹 화면을 넓게 씀 (UI 테스트에선 탭 버튼이 항상 보이게)
        .tabBarMinimizeBehavior(UITestMode.on ? .never : .onScrollDown)
        .overlay {
            // 앱 전환기 스냅샷에 개인 탭 내용이 보이지 않게
            if tab == "private" && phase != .active { PrivacyCover() }
        }
        .onChange(of: tab) { old, new in
            if new == "camera" {
                tab = old
                camera.presented = true
            }
        }
        .fullScreenCover(isPresented: $camera.presented) {
            // 카메라를 닫으면 세션·GPU 메모리를 바로 해제 (FilmCameraEntryView가 처리)
            FilmCameraEntryView(storage: CameraRouter.storage) { camera.presented = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dropFillFocus)) { n in
            if let site = n.object as? String { tab = site }
        }
        .onAppear {
            if UITestMode.on {
                UITestMode.loadFixture(into: supreme)
                UITestMode.loadFixture(into: palace)
            }
        }
    }
}

struct WebContainer: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct BrowserScreen: View {
    let model: BrowserModel
    private let settings = SettingsStore.shared
    @State private var showDiag = false

    var body: some View {
        WebContainer(view: model.container)
            .overlay(alignment: .top) {
                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(.red)
                }
            }
            // 대기열·캡차 띠와 알림 문구는 웹 위에 뜨는 유리 캡슐로
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = model.gate.banner {
                    VStack(spacing: 2) {
                        Text(banner).font(.footnote.weight(.bold))
                        if !model.gateInfo.isEmpty {
                            Text(model.gateInfo).font(.caption.monospacedDigit())
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .glassEffect(.regular.tint((model.gate == .captcha ? Color.red : Color.orange).opacity(0.75)),
                                 in: .capsule)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay(alignment: .top) {
                if let t = model.toast {
                    Text(t)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { toolbar }
            .animation(.snappy, value: model.toast)
            .animation(.snappy, value: model.gate)
            .sheet(isPresented: $showDiag) {
                DiagSheet(model: model)
            }
    }

    /// 화면 아래 떠 있는 유리 도구 막대
    private var toolbar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    bar("chevron.left", "뒤로", enabled: model.canGoBack) { model.guarded("뒤로 가기") { model.goBack() } }
                    bar("chevron.right", "앞으로", enabled: model.canGoForward) { model.guarded("앞으로 가기") { model.goForward() } }
                    bar("arrow.clockwise", "새로고침") { model.guarded("새로고침") { model.reload() } }
                    bar("house", "홈") { model.guarded("홈으로 이동") { model.goHome() } }
                    bar("cart", "장바구니") { model.guarded("장바구니로 이동") { model.openCart() } }
                    bar("wand.and.stars", "다시 채우기") { model.refill() }
                    if settings.diagMode {
                        bar("ladybug", "진단") { showDiag = true }
                            .accessibilityIdentifier("diagButton")
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)

                // 자동 진행: 켜져 있으면 주황 유리로 따로 띄워 상태가 한눈에 보이게
                Button {
                    settings.autoCheckoutOn.toggle()
                    model.showToast(settings.autoCheckoutOn ? "자동 진행 켬" : "자동 진행 끔")
                } label: {
                    Image(systemName: settings.autoCheckoutOn ? "bolt.fill" : "bolt.slash")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(settings.autoCheckoutOn ? Color.white : Color.secondary)
                        .frame(width: 48, height: 48)
                }
                .glassEffect(settings.autoCheckoutOn ? .regular.tint(.orange).interactive() : .regular.interactive(),
                             in: .circle)
                .accessibilityLabel(settings.autoCheckoutOn ? "자동 진행 끄기" : "자동 진행 켜기")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .padding(.top, 4)
    }

    private func bar(_ icon: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct SettingsView: View {
    @Bindable private var s = SettingsStore.shared
    private let lock = PrivacyLock.shared

    private let regions = ["서울특별시", "부산광역시", "대구광역시", "인천광역시", "광주광역시", "대전광역시",
                           "울산광역시", "세종특별자치시", "경기도", "강원특별자치도", "충청북도", "충청남도",
                           "전북특별자치도", "전라남도", "경상북도", "경상남도", "제주특별자치도"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { ClipboardView() } label: {
                        Label("클립보드 기록", systemImage: "doc.on.clipboard")
                    }
                }
                Section {
                    Toggle("자동입력", isOn: $s.autofillOn)
                    Toggle("담기 → 체크아웃 자동 진행", isOn: $s.autoCheckoutOn)
                    Toggle("필수 약관 동의 자동 체크", isOn: $s.autoAgree)
                        .accessibilityIdentifier("toggle.autoAgree")
                    Toggle("다시 열면 마지막 페이지에서 시작", isOn: $s.resumeLastPage)
                } footer: {
                    Text("최종 결제 버튼은 절대 누르지 않아요. 빨간 테두리로 표시만 합니다. 약관 동의는 장바구니·체크아웃의 필수 동의(이용약관, 14세 이상, 개인정보 수집 등)만 체크하고, 마케팅·수신 동의와 '전체 동의'는 건드리지 않아요. 대기열·캡차가 뜨면 진동과 알림으로 알려 주고, 그동안 화면이 꺼지지 않아요.")
                }

                Section("연락처") {
                    field("이메일", $s.profile.email, "예: name@example.com", .emailAddress, id: "email")
                    field("휴대폰", $s.profile.phone, "010-0000-0000", .phonePad, id: "phone")
                }

                Section {
                    field("성", $s.profile.lastName, "예: 홍", id: "lastName")
                    field("이름", $s.profile.firstName, "예: 길동", id: "firstName")
                    field("우편번호", $s.profile.postal, "예: 04524", .numberPad, id: "postal")
                    Picker("시/도", selection: $s.profile.province) {
                        Text("선택").tag("")
                        ForEach(regions, id: \.self) { Text($0).tag($0) }
                    }
                    field("시/군/구", $s.profile.city, "예: 중구", id: "city")
                    field("도로명 주소", $s.profile.address1, "예: 세종대로 1", id: "address1")
                    field("상세주소", $s.profile.address2, "예: 101동 1001호", id: "address2")
                } header: {
                    Text("배송지")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !addressPreview.isEmpty {
                            Text("입력된 주소: \(addressPreview)")
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("addressPreview")
                        }
                        Text("입력하는 즉시 저장돼요. 상세주소는 동·호수까지 적어 두면 체크아웃의 '아파트, 동, 호수' 칸에 들어가요.")
                    }
                }

                Section {
                    LabeledContent("Supreme") {
                        Picker("", selection: $s.supremeLang) {
                            ForEach(AddressLang.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).frame(width: 140)
                        .accessibilityIdentifier("lang.supreme")
                    }
                    LabeledContent("Palace") {
                        Picker("", selection: $s.palaceLang) {
                            ForEach(AddressLang.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).frame(width: 140)
                        .accessibilityIdentifier("lang.palace")
                    }
                } header: {
                    Text("사이트별 주소 언어")
                } footer: {
                    Text("체크아웃에서 어떤 주소를 넣을지 정해요. 기본값은 Supreme 영문, Palace 한글이에요.")
                }

                Section {
                    field("성 (영문)", $s.profile.lastNameEn, "예: KIM", id: "lastNameEn")
                    field("이름 (영문)", $s.profile.firstNameEn, "예: GILDONG", id: "firstNameEn")
                    LabeledContent("시/도 (영문)") {
                        Text(s.profile.province.isEmpty ? "위 시/도를 고르면 자동" : s.profile.provinceEn)
                            .foregroundStyle(.secondary)
                    }
                    field("City (시/군/구)", $s.profile.cityEn, "예: Jung-gu", id: "cityEn")
                    field("Address 1 (도로명)", $s.profile.address1En, "예: 1, Sejong-daero", id: "address1En")
                    field("Address 2 (상세)", $s.profile.address2En, "예: 101-dong 1001-ho", id: "address2En")
                    Button {
                        s.profile.fillEnglishFromKorean()
                    } label: {
                        Label("한글 배송지로 자동 채우기", systemImage: "character.book.closed")
                    }
                    .accessibilityIdentifier("fillEnglish")
                    Link(destination: URL(string: "https://www.juso.go.kr/")!) {
                        Label("공식 영문 주소 확인 (도로명주소 안내)", systemImage: "safari")
                    }
                } header: {
                    Text("영문 배송지")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !englishPreview.isEmpty {
                            Text("영문 주소: \(englishPreview)")
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("englishPreview")
                        }
                        Text("자동 채우기는 한글을 로마자로 바꾼 값이라 도로명 표기가 공식과 다를 수 있어요. 도로명주소 안내 사이트에서 '영문' 주소를 확인해 고쳐 두면 가장 정확해요. 우편번호·전화·이메일은 한글 배송지 값을 같이 써요.")
                    }
                }

                Section {
                    field("카드 번호", $s.card.number, "0000 0000 0000 0000", .numberPad, id: "ccNumber")
                    field("소유자 (영문)", $s.card.name, "HONG GILDONG", id: "ccName")
                    field("유효기간 월", $s.card.month, "MM", .numberPad, id: "ccMonth")
                    field("유효기간 연도", $s.card.year, "YY", .numberPad, id: "ccYear")
                    LabeledContent("CVC") {
                        SecureField("000", text: $s.card.cvc)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("field.ccCsc")
                    }
                } header: {
                    Text("카드")
                } footer: {
                    Text(s.cardInKeychain
                         ? "카드 정보는 이 기기 키체인에만 저장돼요. 결제 화면의 카드 입력칸(Shopify 등)에만 채워집니다."
                         : "키체인 저장이 안 돼서 앱 내부 저장소에 보관 중이에요.")
                }

                Section {
                    field("생년월일", $s.card.birth, "예: 19900101", .numberPad, id: "birth")
                    field("개인통관고유부호", $s.card.customs, "예: P123456789012", .asciiCapable, id: "customs")
                    LabeledContent("카드 비밀번호 앞 2자리") {
                        SecureField("••", text: $s.card.pin2)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("field.pin2")
                    }
                } header: {
                    Text("결제 옵션 (본인확인·통관)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !s.card.customs.isEmpty && !s.card.customsLooksValid {
                            Text("개인통관고유부호는 P로 시작하는 13자리예요 (P + 숫자 12개).")
                                .foregroundStyle(.red)
                        }
                        if !s.card.birth.isEmpty && s.card.birthDigits.count != 8 {
                            Text("생년월일은 8자리로 적어 주세요 (예: 19900101).").foregroundStyle(.red)
                        }
                        Text("Supreme 결제 옵션의 생년월일·카드 비밀번호 앞 2자리·개인통관고유부호 칸에 채워져요. 칸 모양에 맞춰 1990-01-01, 900101 같은 형식으로 바꿔 넣어요. 카드와 함께 기기 키체인에 저장돼요.")
                    }
                }

                Section {
                    Toggle("대기 중 백그라운드 유지", isOn: $s.keepAliveInQueue)
                } header: {
                    Text("대기열")
                } footer: {
                    Text("켜면 대기열·캡차 화면에 있을 때만 무음 오디오로 앱을 깨워 둬서, 다른 앱을 써도 통과 알림을 받을 가능성이 높아져요. 배터리를 더 쓰고, 다른 음악 재생엔 영향 없어요. 대기 중 뒤로·새로고침·홈을 누르면 한 번 확인해요.")
                }

                Section {
                    alarmRow("Supreme", $s.supremeAlarm)
                    alarmRow("Palace", $s.palaceAlarm)
                } header: {
                    Text("드랍 시간 알림")
                } footer: {
                    Text("매주 정해진 요일·시간 5분 전과 1분 전에 알려 줘요. 발매 시간은 공지를 보고 맞춰 주세요.")
                }

                Section {
                    field("Supreme 홈", $s.supremeHome, Site.supreme.defaultHome, .URL, id: "supremeHome")
                    field("Palace 홈", $s.palaceHome, Site.palace.defaultHome, .URL, id: "palaceHome")
                    field("카드 허용 도메인", $s.extraCardHosts, "쉼표로 구분", .URL, id: "extraCardHosts")
                } header: {
                    Text("사이트")
                } footer: {
                    Text("결제창이 다른 결제사 도메인이면 여기에 도메인을 넣어야 카드가 채워져요. 예: pay.example.com")
                }
                Section {
                    Toggle("\(lock.methodName) 잠금", isOn: Binding(get: { lock.lockEnabled },
                                                                  set: { lock.setEnabled($0) }))
                } header: {
                    Text("개인 탭")
                } footer: {
                    Text("켜 두면 개인 탭을 열 때마다 인증해요. 앱을 나가면 다시 잠기고, 앱 전환기 화면에서도 가려져요. 끌 때도 인증이 필요해요.")
                }

                Section {
                    Toggle("진단 모드", isOn: $s.diagMode)
                        .accessibilityIdentifier("toggle.diag")
                } header: {
                    Text("문제 해결")
                } footer: {
                    Text("자동입력이 안 되는 칸이 있으면 켜고 그 화면을 다시 열어 보세요. 아래 툴바의 벌레 버튼에서 칸 목록(입력값은 빼고)을 복사해 보내 주면 인식 규칙을 고칠 수 있어요.")
                }
            }
            .navigationTitle("드랍필 설정")
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("완료") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
    }

    private static let weekdays = ["일", "월", "화", "수", "목", "금", "토"]

    @ViewBuilder
    private func alarmRow(_ name: String, _ a: Binding<DropAlarmSetting>) -> some View {
        Toggle(name, isOn: a.enabled)
        if a.wrappedValue.enabled {
            Picker("요일", selection: a.weekday) {
                ForEach(1...7, id: \.self) { Text(Self.weekdays[$0 - 1] + "요일").tag($0) }
            }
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
        }
    }

    private var englishPreview: String {
        let p = s.profile
        let line = [p.address2En, p.address1En, p.cityEn, p.province.isEmpty ? "" : p.provinceEn, p.postal]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        return line
    }

    private var addressPreview: String {
        let p = s.profile
        return [p.postal, p.province, p.city, p.address1].filter { !$0.isEmpty }.joined(separator: " ")
            + (p.address2.isEmpty ? "" : ", " + p.address2)
    }

    /// 왼쪽에 칸 이름이 항상 보이고, 오른쪽에 입력
    private func field(_ title: String, _ text: Binding<String>, _ placeholder: String = "",
                       _ kb: UIKeyboardType = .default, id: String) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: text)
                .keyboardType(kb)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("field.\(id)")
        }
    }
}

struct DiagSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(model.diag.isEmpty ? "아직 기록이 없어요. 문제가 있는 화면(장바구니·체크아웃)을 연 채로 몇 초 기다린 뒤 다시 열어 보세요." : model.diagText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("diagText")
            }
            .navigationTitle("진단 결과 · \(model.site.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("지우기") { model.clearDiag() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? "복사됨" : "복사") {
                        UIPasteboard.general.string = model.diagText
                        copied = true
                    }
                }
                ToolbarItem(placement: .bottomBar) { Button("닫기") { dismiss() } }
            }
        }
    }
}
