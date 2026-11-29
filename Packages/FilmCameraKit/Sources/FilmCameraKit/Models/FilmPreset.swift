import Foundation

/// iPhone 18 Pro 메인 카메라의 6매 물리 가변 조리개 스톱
public enum ApertureStop: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, f1_48, f1_8, f2_8, f4_0

    public var id: String { rawValue }

    /// 물리 조리개 값 (auto는 nil)
    public var fNumber: Float? {
        switch self {
        case .auto: return nil
        case .f1_48: return 1.48
        case .f1_8: return 1.8
        case .f2_8: return 2.8
        case .f4_0: return 4.0
        }
    }

    public var label: String { self == .auto ? "Auto" : "ƒ/" + shortLabel }
    public var shortLabel: String {
        switch self {
        case .auto: return "A"
        case .f1_48: return "1.48"
        case .f1_8: return "1.8"
        case .f2_8: return "2.8"
        case .f4_0: return "4.0"
        }
    }
}

/// 다이내믹 레인지 (RAW 현상 시 로컬 톤매핑 강도)
public enum DRLevel: String, Codable, CaseIterable, Sendable {
    case low, medium, high
    public var localToneMap: Float { self == .low ? 0.15 : self == .medium ? 0.45 : 0.75 }
    public var label: String { self == .low ? "DR:L" : self == .medium ? "DR:M" : "DR:H" }
}

/// 자체 제작 필름 느낌 (특정 필름 제품의 LUT를 쓰지 않고 색 변환을 코드로 만든다)
public enum FilmLook: String, Codable, CaseIterable, Sendable {
    case warm400, coolNeg200, vividSlide100, mono400, tungsten800, faded160

    public var title: String {
        switch self {
        case .warm400: return "따뜻한 400"
        case .coolNeg200: return "차가운 네거 200"
        case .vividSlide100: return "선명한 슬라이드 100"
        case .mono400: return "흑백 400"
        case .tungsten800: return "텅스텐 800"
        case .faded160: return "바랜 160"
        }
    }
}

/// 초점거리 (13·24·28·35·48·100mm). 24mm 이상 48mm 이하는 메인 카메라 크롭이라 조리개 조절 가능
public enum FocalLength: Int, Codable, CaseIterable, Sendable, Identifiable {
    case mm13 = 13, mm24 = 24, mm28 = 28, mm35 = 35, mm48 = 48, mm100 = 100
    public var id: Int { rawValue }
    public var zoomLabel: String {
        switch self {
        case .mm13: return "0.5x"
        case .mm24: return "1x"
        case .mm28: return "1.2x"
        case .mm35: return "1.5x"
        case .mm48: return "2x"
        case .mm100: return "4x"
        }
    }
    public enum Lens: Sendable { case ultraWide, wide, telephoto }
    public var lens: Lens { self == .mm13 ? .ultraWide : self == .mm100 ? .telephoto : .wide }
    /// 메인 카메라 위에서의 배율 (메인 카메라가 아니면 1)
    public var wideZoom: Double { lens == .wide ? Double(rawValue) / 24.0 : 1 }
    /// 가변 조리개가 동작하는 렌즈 (24mm 메인과 그 크롭)
    public var supportsAperture: Bool { lens == .wide }
}

public struct FilmPreset: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    /// 자체 제작 룩 이름 (FilmLook.rawValue)
    public var baseLUTName: String
    public var lutStrength: Float
    public var virtualISO: Int
    public var dynamicRange: DRLevel
    public var preferredAperture: ApertureStop

    public var exposureBias: Float
    public var contrast: Float
    public var shadowFade: Float
    public var saturation: Float
    public var temperatureShift: Float
    public var tintShift: Float
    public var grainAmount: Float
    public var grainSize: Float
    public var halationAmount: Float
    public var bloomAmount: Float
    public var vignetteAmount: Float

    public init(id: UUID = UUID(), name: String, look: FilmLook, lutStrength: Float = 1, virtualISO: Int = 400,
                dynamicRange: DRLevel = .medium, preferredAperture: ApertureStop = .auto,
                exposureBias: Float = 0, contrast: Float = 0.5, shadowFade: Float = 0.05, saturation: Float = 1,
                temperatureShift: Float = 0, tintShift: Float = 0, grainAmount: Float = 0.35, grainSize: Float = 1.2,
                halationAmount: Float = 0.35, bloomAmount: Float = 0.15, vignetteAmount: Float = 0.3) {
        self.id = id
        self.name = name
        baseLUTName = look.rawValue
        self.lutStrength = lutStrength
        self.virtualISO = virtualISO
        self.dynamicRange = dynamicRange
        self.preferredAperture = preferredAperture
        self.exposureBias = exposureBias
        self.contrast = contrast
        self.shadowFade = shadowFade
        self.saturation = saturation
        self.temperatureShift = temperatureShift
        self.tintShift = tintShift
        self.grainAmount = grainAmount
        self.grainSize = grainSize
        self.halationAmount = halationAmount
        self.bloomAmount = bloomAmount
        self.vignetteAmount = vignetteAmount
    }

    public var look: FilmLook { FilmLook(rawValue: baseLUTName) ?? .warm400 }

    /// 하단 배지에 보이는 짧은 이름 (예: P400)
    public var badge: String {
        let letter: String
        switch look {
        case .warm400: letter = "W"
        case .coolNeg200: letter = "C"
        case .vividSlide100: letter = "S"
        case .mono400: letter = "M"
        case .tungsten800: letter = "T"
        case .faded160: letter = "F"
        }
        return "\(letter)\(virtualISO)"
    }

    public static let builtIns: [FilmPreset] = [
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000001")!, name: "따뜻한 400", look: .warm400,
                   virtualISO: 400, contrast: 0.45, shadowFade: 0.06, saturation: 0.95, temperatureShift: 0.12,
                   grainAmount: 0.35, halationAmount: 0.4, vignetteAmount: 0.3),
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000002")!, name: "차가운 네거 200", look: .coolNeg200,
                   virtualISO: 200, contrast: 0.4, shadowFade: 0.08, saturation: 0.85, temperatureShift: -0.08,
                   tintShift: 0.03, grainAmount: 0.25, halationAmount: 0.25, vignetteAmount: 0.2),
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000003")!, name: "선명한 슬라이드 100", look: .vividSlide100,
                   virtualISO: 100, dynamicRange: .low, preferredAperture: .f4_0, contrast: 0.75, shadowFade: 0.0,
                   saturation: 1.25, grainAmount: 0.15, halationAmount: 0.2, vignetteAmount: 0.35),
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000004")!, name: "흑백 400", look: .mono400,
                   virtualISO: 400, contrast: 0.65, shadowFade: 0.04, saturation: 0, grainAmount: 0.5,
                   grainSize: 1.4, halationAmount: 0.0, bloomAmount: 0.2, vignetteAmount: 0.4),
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000005")!, name: "텅스텐 800", look: .tungsten800,
                   virtualISO: 800, dynamicRange: .high, preferredAperture: .f1_48, contrast: 0.5, shadowFade: 0.07,
                   saturation: 1.0, temperatureShift: -0.2, grainAmount: 0.55, grainSize: 1.5, halationAmount: 0.7,
                   bloomAmount: 0.3, vignetteAmount: 0.35),
        FilmPreset(id: UUID(uuidString: "6F2B0000-0000-4000-8000-000000000006")!, name: "바랜 160", look: .faded160,
                   virtualISO: 160, contrast: 0.3, shadowFade: 0.14, saturation: 0.8, temperatureShift: 0.05,
                   grainAmount: 0.3, halationAmount: 0.3, vignetteAmount: 0.25),
    ]
}

/// Metal 셰이더에 넘기는 값 (16바이트 정렬, 셰이더의 FilmUniforms와 순서·크기가 같아야 함)
public struct FilmUniforms: Sendable, Equatable {
    public var exposure: Float = 0
    public var contrast: Float = 0.5
    public var shadowFade: Float = 0
    public var saturation: Float = 1
    public var temperature: Float = 0
    public var tint: Float = 0
    public var grainAmount: Float = 0
    public var grainSize: Float = 1
    public var halation: Float = 0
    public var bloom: Float = 0
    public var vignette: Float = 0
    public var lutStrength: Float = 1
    public var iso: Float = 400
    public var seed: Float = 0
    public var width: Float = 1
    public var height: Float = 1

    public init() {}

    public init(_ p: FilmPreset, width: Int, height: Int, seed: Float) {
        exposure = p.exposureBias
        contrast = p.contrast
        shadowFade = p.shadowFade
        saturation = p.saturation
        temperature = p.temperatureShift
        tint = p.tintShift
        grainAmount = p.grainAmount
        grainSize = p.grainSize
        halation = p.halationAmount
        bloom = p.bloomAmount
        vignette = p.vignetteAmount
        lutStrength = p.lutStrength
        iso = Float(p.virtualISO)
        self.seed = seed
        self.width = Float(width)
        self.height = Float(height)
    }
}
