import Foundation

/// 호스트 앱이 커스텀 프리셋을 저장·불러오는 통로
public protocol FilmStorageBridge: Sendable {
    func loadCustomPresets() async throws -> [FilmPreset]
    func saveCustomPresets(_ presets: [FilmPreset]) async throws
}

/// 앱 샌드박스의 JSON 파일 하나에 저장하는 기본 구현
public struct FileFilmStorage: FilmStorageBridge {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("film-presets.json")
    }

    public func loadCustomPresets() async throws -> [FilmPreset] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([FilmPreset].self, from: Data(contentsOf: url))
    }

    public func saveCustomPresets(_ presets: [FilmPreset]) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(presets).write(to: url, options: [.atomic])
    }
}
