import SwiftUI

/// 전문용어 → 쉬운 뜻 + 실제 효과·하는 법. (i) 버튼·미니 사전·소자막이 모두 여기 한 곳을 본다.
enum PlainLanguageGuide {
    struct Entry: Identifiable, Hashable {
        var term: String
        var category: Category
        var easy: String
        var how: String
        var id: String { term }
    }

    enum Category: String, CaseIterable, Identifiable {
        case trainer = "트레이너"
        case cycle = "주기"
        case libido = "컨디션"
        case apex = "APEX CONTROL"
        case browser = "브라우저 · 보관함"
        case app = "앱"
        var id: String { rawValue }
    }

    static let entries: [Entry] = [
        // 트레이너
        Entry(term: "케겔", category: .trainer,
              easy: "소변을 중간에 참을 때 쓰는 사타구니 안쪽 근육(골반저근)을 조이는 운동이에요.",
              how: "꾸준히 하면 발기 강직도가 좋아지고 사정 조절력이 올라가요. 12주 훈련으로 사정까지 걸리는 시간과 발기 기능이 함께 좋아졌다는 연구가 있어요."),
        Entry(term: "역케겔", category: .trainer,
              easy: "골반 힘을 빼는 이완 운동이에요. 조이기만 하면 근육이 뭉쳐서 오히려 사정이 빨라져요.",
              how: "소변을 시원하게 내보낼 때처럼 아랫배와 항문 힘을 툭 풀어요. 케겔 뒤에는 꼭 같이 해요."),
        Entry(term: "엣징", category: .trainer,
              easy: "사정 직전(흥분 7–8/10)에 자극을 멈추고 숨을 고르며 흥분을 낮추는 스톱-스타트 훈련이에요.",
              how: "5번 버티고 6번째에 마무리하는 습관을 들이면 실전 지속 시간이 늘어요."),
        Entry(term: "골반저근", category: .trainer,
              easy: "골반 바닥을 받치는 근육이에요. 소변·사정·발기를 조절해요.",
              how: "케겔로 단련하고 역케겔로 풀어 줘요."),
        Entry(term: "PONR", category: .trainer,
              easy: "Point of No Return. 더는 멈출 수 없는 사정 직전 지점이에요.",
              how: "이 지점에 닿기 전에 멈추는 게 엣징의 핵심이에요. 너무 일찍 닿으면 기록에 '조기 PONR'로 남아요."),

        // 주기
        Entry(term: "황체기", category: .cycle,
              easy: "배란이 이미 끝난 뒤 생리 직전 구간으로, 임신 가능성이 가장 낮은 시기예요.",
              how: "앱에서는 '배란 후 저위험'으로 보여요. 피임을 보장하지는 않아요."),
        Entry(term: "난포기", category: .cycle,
              easy: "생리가 끝난 직후 배란 전까지예요. 컨디션에 따라 배란이 앞당겨질 수 있어 주의가 필요해요.",
              how: "앱에서는 '배란 전 주의'로 보여요."),
        Entry(term: "가임기", category: .cycle,
              easy: "배란일 앞뒤로 임신 가능성이 높은 며칠이에요.",
              how: "정자는 몸 안에서 최대 5일 살아 있어서 배란 5일 전부터 높은 위험으로 봐요."),
        Entry(term: "표준편차", category: .cycle,
              easy: "생리 간격이 매달 얼마나 들쭉날쭉한지 나타내요.",
              how: "숫자가 클수록 안전일 예측을 보수적으로 줄여요."),
        Entry(term: "PMS", category: .cycle,
              easy: "생리 시작 2–5일 전 호르몬 변화로 피로·예민함·두통이 생기기 쉬운 시기예요.",
              how: "이 기간엔 미리 알림을 받아 일정을 가볍게 잡아요."),
        Entry(term: "신뢰도", category: .cycle,
              easy: "지금 예측을 얼마나 믿을 수 있는지예요. 기록이 많고 주기가 고를수록 올라가요.",
              how: "기록이 3번 미만이면 판정을 보류해요."),

        // 컨디션
        Entry(term: "에너지 비축", category: .libido,
              easy: "실전 2–3일 전부터 자위를 쉬어 체력과 감도를 끌어올리는 기간이에요.",
              how: "목표 시간(기본 48시간)을 채우면 '비축 완료'가 돼요."),
        Entry(term: "감도 리셋", category: .libido,
              easy: "잦은 고자극 시청으로 무뎌진 감각을 48–72시간 쉬어서 회복하는 모드예요.",
              how: "리셋 중에는 사이트·보관함을 열기 전에 잠깐 쉬어 가는 화면이 나와요."),
        Entry(term: "실전 피크", category: .libido,
              easy: "비축이 끝나고 파트너 저위험 구간과 겹쳐 컨디션이 가장 좋은 때예요.",
              how: "이때 맞춰 일정을 잡으면 좋아요."),
        Entry(term: "회복기", category: .libido,
              easy: "사정한 뒤 몸이 다시 준비되는 시간이에요. 바로 뒤에는 발기·흥분이 잘 안 되는 불응기와 피로가 오고, 정액량·정자 수는 보통 2–3일이면 다시 차요.",
              how: "관계에서 사정했다고 기록하면 24시간 동안 '관계 후 회복'이 되고, 비축 시간도 0부터 다시 세요. 이때는 솔로를 쉬고 물·잠을 챙겨요."),

        // APEX CONTROL
        Entry(term: "BPM", category: .apex,
              easy: "1분에 몇 번 움직이는지예요. 화면 도형이 이 속도로 움직여요.",
              how: "도형 리듬에 몸을 맞추면 속도를 일정하게 지킬 수 있어요."),
        Entry(term: "생리학적 한숨", category: .apex,
              easy: "코로 두 번 나눠 들이쉬고 입으로 7초 길게 내쉬는 호흡이에요. 흥분과 긴장을 가장 빨리 낮춰요.",
              how: "화면의 링이 두 번 커졌다가 천천히 줄어드는 대로 따라 해요."),
        Entry(term: "에어 호버", category: .apex,
              easy: "화면을 만지지 않고 손을 전면 카메라 위 15–35cm에 띄워 조작하는 방법이에요. 깜깜해도 돼요.",
              how: "손바닥 1.5초 멈춤 = 정지/밀착 방어, 왼쪽→오른쪽 = 빠르게/절정 고정, 오른쪽→왼쪽 = 느리게/여운."),
        Entry(term: "매트리스 리듬 감시", category: .apex,
              easy: "폰을 침대에 두면 흔들림으로 실제 움직임 속도를 재요.",
              how: "목표보다 25% 넘게 4초 이상 빠르면 화면 위쪽이 빨갛게 번쩍여요(오토 브레이크)."),
        Entry(term: "시선 고정", category: .apex,
              easy: "화면 위쪽 모서리를 1.5초 바라보면 버튼을 누른 것처럼 동작해요.",
              how: "왼쪽 위 = 밀착 방어, 오른쪽 위 = 절정 고정. 에어 호버와 동시에 쓸 수는 없어요."),
        Entry(term: "블라인드 PONR 패드", category: .apex,
              easy: "화면 아래쪽 넓은 영역이에요. 사정이 임박하면 아무 데나 꾹 눌러요.",
              how: "누르면 바로 정지·호흡 단계로 넘어가고 기록에 남아요."),
        Entry(term: "1-nit 디머", category: .apex,
              easy: "화면을 거의 꺼진 것처럼 아주 어둡게 하는 기능이에요. 파트너 눈부심을 막아요.",
              how: "어둡기 슬라이더로 0–96%까지 조절해요."),

        // 브라우저·보관함
        Entry(term: "VPN", category: .browser,
              easy: "인터넷 접속을 다른 나라 서버를 거쳐 보내는 연결이에요. 접속 위치를 바꿀 수 있어요.",
              how: "무료 사이드로드 앱은 VPN을 직접 켤 수 없어서 OpenVPN Connect 같은 앱에 서버 설정을 넘겨 켜요."),
        Entry(term: "프록시", category: .browser,
              easy: "이 앱 브라우저의 접속만 다른 서버를 거쳐 보내는 방법이에요. 앱을 바꾸지 않고 바로 켜고 끌 수 있어요.",
              how: "남이 운영하는 무료 프록시는 오가는 내용을 볼 수 있어서 로그인·개인정보 입력은 하지 마세요."),
        Entry(term: "HLS", category: .browser,
              easy: "영상을 몇 초짜리 조각 여러 개로 나눠 보내는 방식이에요. 주소가 .m3u8로 끝나요.",
              how: "앱이 조각을 전부 받아 하나의 영상 파일로 이어 붙여 저장해요."),
        Entry(term: "히트맵", category: .browser,
              easy: "영상에서 어느 부분을 자주 봤는지 색으로 보여 주는 그래프예요.",
              how: "많이 본 구간을 하이라이트로 모아 볼 수 있어요."),
        Entry(term: "A-B 루프", category: .browser,
              easy: "영상의 A 지점부터 B 지점까지만 계속 반복 재생하는 기능이에요.",
              how: "구간으로 저장해 두면 나중에 바로 불러올 수 있어요."),

        // 앱
        Entry(term: "AES-GCM", category: .app,
              easy: "은행에서도 쓰는 암호화 방식이에요. 비밀번호 없이는 백업 파일을 열 수 없어요.",
              how: "비밀번호를 잊으면 복원할 수 없으니 따로 적어 두세요."),
        Entry(term: "UUID 병합", category: .app,
              easy: "기록마다 붙은 고유 번호로 같은 기록인지 확인해서, 없는 것만 더하는 복원 방식이에요.",
              how: "지금 기록은 그대로 남아요. 두 번 복원해도 중복이 생기지 않아요."),
    ]

    static func entry(_ term: String) -> Entry? { entries.first { $0.term == term } }
}

/// 용어 옆 (i) 버튼: 누르면 쉬운 뜻 + 효과·하는 법
struct InfoTooltipButton: View {
    var term: String
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(term) 설명")
        .popover(isPresented: $open) {
            GlossaryCard(entry: PlainLanguageGuide.entry(term)
                         ?? .init(term: term, category: .app, easy: "설명이 아직 없어요.", how: ""))
                // 말풍선 높이를 글 높이에 맞추고 위아래 여백을 넉넉히 (답답해 보이던 문제)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 26)
                .frame(width: 320)
                .presentationCompactAdaptation(.popover)
                .presentationBackground(AppTheme.bgElevated)
        }
    }
}

struct GlossaryCard: View {
    var entry: PlainLanguageGuide.Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: entry.term).font(AppTheme.cardTitle).foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: entry.easy).font(.system(size: 14)).foregroundStyle(AppTheme.textPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if !entry.how.isEmpty {
                Text(verbatim: entry.how).font(.system(size: 13)).foregroundStyle(AppTheme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 개인 탭 ? 버튼으로 여는 용어·동작 미니 사전
struct TechniqueGlossarySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var category: PlainLanguageGuide.Category? = nil
    @State private var query = ""

    private var shown: [PlainLanguageGuide.Entry] {
        PlainLanguageGuide.entries.filter { e in
            (category == nil || e.category == category)
                && (query.isEmpty || e.term.localizedCaseInsensitiveContains(query)
                    || e.easy.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            OLEDScroll {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        chip("전체", on: category == nil) { category = nil }
                        ForEach(PlainLanguageGuide.Category.allCases) { c in
                            chip(c.rawValue, on: category == c) { category = c }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                ForEach(shown) { e in
                    BentoCard { GlossaryCard(entry: e) }
                }
            }
            .searchable(text: $query, prompt: "용어 찾기")
            .navigationTitle("용어 · 동작 미니 사전")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationBackground(AppTheme.bgBase)
    }

    private func chip(_ t: String, on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(verbatim: t).font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .foregroundStyle(on ? Color.black : AppTheme.textPrimary)
                .background(on ? AppTheme.neonViolet : AppTheme.bgElevated2, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// 트레이너 첫 화면 위 '왜·어떻게' 카드
struct TrainerGuideCard: View {
    @State private var open = false
    private let terms = ["케겔", "역케겔", "엣징"]

    var body: some View {
        BentoCard(accent: AppTheme.neonCyan) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack {
                    Image(systemName: "book.closed").foregroundStyle(AppTheme.neonCyan)
                    Text(verbatim: "효과와 하는 법").font(AppTheme.cardTitle).foregroundStyle(AppTheme.textPrimary)
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(AppTheme.textTertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            MicroCaption("조이기(케겔) → 풀기(역케겔) → 멈추기(엣징) 세 가지를 같이 해야 효과가 나요.")
            if open {
                ForEach(terms, id: \.self) { t in
                    if let e = PlainLanguageGuide.entry(t) {
                        Hairline()
                        GlossaryCard(entry: e)
                    }
                }
            }
        }
    }
}
