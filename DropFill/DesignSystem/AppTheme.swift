import SwiftUI

/// 다크 OLED 디자인 토큰 (v3.0). 모든 화면은 기본 Form/List 대신 ScrollView + 아래 공용 컴포넌트로 만든다.
enum AppTheme {
    // 배경·면
    static let bgBase = Color.black
    static let bgElevated = Color(hex: 0x111318)
    static let bgElevated2 = Color(hex: 0x1A1D24)
    static let borderHairline = Color.white.opacity(0.08)

    // 의미 색
    static let neonGreen = Color(hex: 0x22C55E)
    static let neonAmber = Color(hex: 0xF59E0B)
    static let neonCrimson = Color(hex: 0xEF4444)
    static let neonCyan = Color(hex: 0x06B6D4)
    static let neonViolet = Color(hex: 0x8B5CF6)
    static let neonPink = Color(hex: 0xEC4899)

    static let textPrimary = Color.white
    static let textSecondary = Color(hex: 0x94A3B8)
    static let textTertiary = Color(hex: 0x64748B)

    // 글꼴
    static let metric = Font.system(size: 34, weight: .bold, design: .rounded).monospacedDigit()
    static let metricSmall = Font.system(size: 26, weight: .bold, design: .rounded).monospacedDigit()
    static let cardTitle = Font.system(size: 17, weight: .bold)
    static let caption = Font.system(size: 12, weight: .regular)
    static let label = Font.system(size: 15, weight: .medium)

    static let corner: CGFloat = 20
    static let pad: CGFloat = 16
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

extension Text {
    /// 마크다운으로 읽지 않는 글자 그대로의 문구 (~ 두 개가 취소선이 되는 문제 방지)
    init(plain s: String) { self.init(verbatim: s) }
}

/// 마크다운을 쓰는 곳에서 숫자·한글 사이 범위 표시 ~ 를 이스케이프 (1~4주 → 1\~4주)
enum MarkdownSafe {
    static func escapeRanges(_ s: String) -> String {
        s.replacingOccurrences(of: "(?<=[0-9가-힣])~(?=[0-9가-힣])", with: "\\\\~", options: .regularExpression)
    }

    static func attributed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: escapeRanges(s),
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

// MARK: - 화면 틀

/// 순수 블랙 배경의 스크롤 화면. 내용은 카드들을 세로로 쌓는다.
struct OLEDScroll<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, AppTheme.pad)
                .padding(.top, 8)
                .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AppTheme.bgBase.ignoresSafeArea())
    }
}

extension View {
    /// 기본 목록·시트도 블랙 배경으로
    func oledBackground() -> some View {
        scrollContentBackground(.hidden).background(AppTheme.bgBase.ignoresSafeArea())
    }
}

// MARK: - 1. BentoCard

struct BentoCard<Content: View>: View {
    var accent: Color? = nil
    var padding: CGFloat = AppTheme.pad
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(AppTheme.bgElevated, in: .rect(cornerRadius: AppTheme.corner))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.corner)
                    .strokeBorder(accent?.opacity(0.45) ?? AppTheme.borderHairline, lineWidth: 1)
            }
    }
}

// MARK: - 2. MetricRing

struct MetricRing: View {
    var progress: Double
    var value: String
    var label: String
    var color: Color = AppTheme.neonGreen
    var size: CGFloat = 132
    var lineWidth: CGFloat = 10

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Text(verbatim: value)
                    .font(size > 100 ? AppTheme.metric : AppTheme.metricSmall)
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
            }
            .padding(lineWidth + 6)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 3. StatusPill

struct StatusPill: View {
    var text: String
    var color: Color = AppTheme.neonGreen
    var icon: String? = nil
    var dot = false

    var body: some View {
        HStack(spacing: 6) {
            if dot { Circle().fill(color).frame(width: 8, height: 8) }
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .bold)) }
            Text(verbatim: text).font(.system(size: 13, weight: .bold)).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(color.opacity(0.15), in: .capsule)
        .overlay { Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1) }
    }
}

// MARK: - 4. PrimaryActionButton

struct PrimaryActionButton: View {
    var title: String
    var icon: String? = nil
    var color: Color = AppTheme.neonGreen
    var filled = true
    var busy = false
    var action: () -> Void

    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(filled ? .black : color) }
                else if let icon { Image(systemName: icon).font(.system(size: 16, weight: .bold)) }
                Text(verbatim: title).font(.system(size: 16, weight: .bold))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(filled ? Color.black : color)
            .background(filled ? color : AppTheme.bgElevated2, in: .rect(cornerRadius: 16))
            .overlay {
                if !filled { RoundedRectangle(cornerRadius: 16).strokeBorder(AppTheme.borderHairline, lineWidth: 1) }
            }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 5. MicroCaption

/// 전문용어·설정 항목 아래 쉬운 한글 설명 1~2줄 (항상 글자 그대로 표시)
struct MicroCaption: View {
    var text: String
    var color: Color = AppTheme.textSecondary
    init(_ text: String, color: Color = AppTheme.textSecondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(verbatim: text)
            .font(AppTheme.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 명세 이름 그대로도 쓸 수 있게
typealias MicroCaptionText = MicroCaption

// MARK: - 6. SectionHeaderRow

struct SectionHeaderRow<Trailing: View>: View {
    var title: String
    var term: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title).font(AppTheme.cardTitle).foregroundStyle(AppTheme.textPrimary)
            if let term { InfoTooltipButton(term: term) }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension SectionHeaderRow where Trailing == EmptyView {
    init(_ title: String, term: String? = nil) {
        self.title = title
        self.term = term
        self.trailing = EmptyView()
    }
}

/// 카드 밖 작은 묶음 제목 (예: "APEX CONTROL · 쉬운 한글 소자막")
struct GroupLabel: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(AppTheme.textSecondary)
            .padding(.top, 8)
            .padding(.leading, 2)
    }
}

// MARK: - 카드 안 줄들 (Form 대신)

/// 아이콘 · 제목 · 소자막 · 꺾쇠가 있는 이동 줄
struct BentoRow: View {
    var icon: String? = nil
    var color: Color = AppTheme.neonViolet
    var title: String
    var caption: String? = nil
    var value: String? = nil
    var chevron = true

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 34, height: 34)
                    .background(color.opacity(0.15), in: .rect(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                if let caption { MicroCaption(caption) }
            }
            Spacer(minLength: 8)
            if let value {
                Text(verbatim: value).font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.textSecondary)
            }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(AppTheme.textTertiary)
            }
        }
        .contentShape(.rect)
    }
}

/// 칸 이름 + 입력칸 (오른쪽 정렬). 칸 이름은 항상 보인다.
struct FieldRow: View {
    var title: String
    @Binding var text: String
    var placeholder = ""
    var keyboard: UIKeyboardType = .default
    var secure = false
    var id: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                .fixedSize()
            Group {
                if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
            }
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .multilineTextAlignment(.trailing)
            .foregroundStyle(AppTheme.textPrimary)
            .accessibilityIdentifier(id.map { "field.\($0)" } ?? title)
        }
        .frame(minHeight: 40)
    }
}

/// 위아래로 길게 쓰는 입력칸
struct FieldBox: View {
    var placeholder: String
    @Binding var text: String
    var lines: ClosedRange<Int> = 1...4
    var keyboard: UIKeyboardType = .default

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .lineLimit(lines)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(12)
            .background(AppTheme.bgElevated2, in: .rect(cornerRadius: 12))
            .foregroundStyle(AppTheme.textPrimary)
    }
}

/// 제목 + 쉬운 설명 + 스위치
struct ToggleRow: View {
    var title: String
    var caption: String? = nil
    var term: String? = nil
    @Binding var isOn: Bool
    var tint: Color = AppTheme.neonGreen
    var id: String? = nil

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    if let term { InfoTooltipButton(term: term) }
                }
                if let caption { MicroCaption(caption) }
            }
        }
        .tint(tint)
        .accessibilityIdentifier(id ?? title)
        .frame(minHeight: 40)
    }
}

/// 제목 + 오른쪽 값 (읽기 전용)
struct ValueRow: View {
    var title: String
    var value: String
    var caption: String? = nil
    var valueColor: Color = AppTheme.textSecondary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Text(verbatim: value).font(.system(size: 15, weight: .semibold)).foregroundStyle(valueColor)
                    .multilineTextAlignment(.trailing)
            }
            if let caption { MicroCaption(caption) }
        }
        .frame(minHeight: 36)
    }
}

/// 숫자 늘이고 줄이기
struct StepperRow: View {
    var title: String
    var caption: String? = nil
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step = 1
    var unit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Stepper(value: $value, in: range, step: step) {
                HStack {
                    Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                    Spacer()
                    Text(verbatim: "\(value)\(unit)").font(.system(size: 15, weight: .bold).monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            if let caption { MicroCaption(caption) }
        }
    }
}

/// 소수 슬라이더
struct SliderRow: View {
    var title: String
    var caption: String? = nil
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.05
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    var tint: Color = AppTheme.neonViolet

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: title).font(AppTheme.label).foregroundStyle(AppTheme.textPrimary)
                Spacer()
                Text(verbatim: format(value)).font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(tint)
            }
            Slider(value: $value, in: range, step: step).tint(tint)
            if let caption { MicroCaption(caption) }
        }
    }
}

/// 카드 안 줄 구분선
struct Hairline: View {
    var body: some View { Rectangle().fill(AppTheme.borderHairline).frame(height: 1) }
}

/// 여러 개 중 하나 고르는 캡슐 묶음
struct ChipPicker<T: Hashable>: View {
    var options: [T]
    @Binding var selection: T
    var title: (T) -> String
    var color: Color = AppTheme.neonViolet

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { o in
                    let on = o == selection
                    Button { selection = o } label: {
                        Text(verbatim: title(o))
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .foregroundStyle(on ? Color.black : AppTheme.textPrimary)
                            .background(on ? color : AppTheme.bgElevated2, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// 개인 탭 2열 그리드용 카드 (아이콘 · 배지 · 제목 · 큰 값 · 설명)
struct HubTile: View {
    var icon: String
    var color: Color
    var badge: String? = nil
    var title: String
    var value: String
    var caption: String

    var body: some View {
        BentoCard {
            HStack(alignment: .top) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 36, height: 36)
                    .background(color.opacity(0.16), in: .rect(cornerRadius: 10))
                Spacer(minLength: 4)
                if let badge { StatusPill(text: badge, color: color) }
            }
            Text(verbatim: title).font(AppTheme.cardTitle).foregroundStyle(AppTheme.textPrimary).lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(verbatim: value).font(AppTheme.metricSmall).foregroundStyle(color).lineLimit(1)
                .minimumScaleFactor(0.6)
            MicroCaption(caption)
                .lineLimit(3)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
