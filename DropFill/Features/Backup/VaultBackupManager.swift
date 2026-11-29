import CommonCrypto
import CryptoKit
import Foundation
import Security
import LocalAIKit
import SwiftData

/// .vaultbak 암호화 원파일 백업
/// 형식: [버전 1B][Salt 16B][Nonce 12B][암호문][Tag 16B], AES-GCM 256.
/// 키는 비밀번호 + Salt로 PBKDF2-SHA256(600,000회)을 돌려 만든다 (HKDF만 쓰면 비밀번호 대입 공격에 약함).
/// 영상 파일은 넣지 않아 보통 1MB 미만이다.
enum VaultBackupManager {
    static let version: UInt8 = 1
    static let iterations: UInt32 = 600_000
    static let fileExtension = "vaultbak"

    enum BackupError: LocalizedError {
        case badFormat, wrongPassword, unsupportedVersion(UInt8)
        var errorDescription: String? {
            switch self {
            case .badFormat: return "백업 파일 형식이 아니에요."
            case .wrongPassword: return "비밀번호가 맞지 않거나 파일이 손상됐어요."
            case .unsupportedVersion(let v): return "이 앱이 모르는 백업 버전(\(v))이에요. 앱을 업데이트하세요."
            }
        }
    }

    // MARK: 암호화

    static func deriveKey(password: String, salt: Data, iterations: UInt32 = iterations) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.utf8)
        _ = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, out.count)
        }
        return SymmetricKey(data: out)
    }

    static func encrypt(_ plain: Data, password: String, iterations: UInt32 = iterations) throws -> Data {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let key = deriveKey(password: password, salt: salt, iterations: iterations)
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce())
        var out = Data([version])
        out.append(salt)
        out.append(box.nonce.withUnsafeBytes { Data($0) })
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    static func decrypt(_ file: Data, password: String, iterations: UInt32 = iterations) throws -> Data {
        guard file.count >= 1 + 16 + 12 + 16 else { throw BackupError.badFormat }
        let bytes = [UInt8](file)
        guard bytes[0] == version else { throw BackupError.unsupportedVersion(bytes[0]) }
        let salt = Data(bytes[1..<17])
        let nonce = try AES.GCM.Nonce(data: Data(bytes[17..<29]))
        let cipher = Data(bytes[29..<(bytes.count - 16)])
        let tag = Data(bytes[(bytes.count - 16)...])
        let key = deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag), using: key)
        } catch {
            throw BackupError.wrongPassword
        }
    }

    // MARK: 내보내기·복원

    enum RestoreMode: String, CaseIterable, Identifiable {
        case overwrite, merge
        var id: String { rawValue }
        var title: String { self == .overwrite ? "전체 덮어쓰기" : "UUID 기준 병합" }
    }

    @MainActor
    static func makeBackup(context ctx: ModelContext, password: String) throws -> Data {
        let payload = BackupPayload.collect(ctx)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return try encrypt(enc.encode(payload), password: password)
    }

    @MainActor
    @discardableResult
    static func restore(_ file: Data, password: String, mode: RestoreMode, context ctx: ModelContext) throws -> BackupPayload {
        let plain = try decrypt(file, password: password)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let payload = try dec.decode(BackupPayload.self, from: plain)
        payload.apply(to: ctx, mode: mode)
        try ctx.save()
        return payload
    }

    static var suggestedFileName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return "DropFill-\(f.string(from: Date())).\(fileExtension)"
    }
}

/// 백업에 들어가는 모든 개인 탭 기록 (영상 파일 제외)
struct BackupPayload: Codable {
    var createdAt = Date()
    var app = "DropFill"

    struct Cycle: Codable { var id: UUID; var start: Date; var end: Date?; var note: String? }
    struct DayLog: Codable { var date: Date; var intimacy: Bool; var pms: Int; var memo: String?; var bbt: Double?; var lh: Bool? }
    struct CycleSet: Codable { var cycle: Int; var period: Int; var notify: Bool; var pmsDays: Int; var excludeOutliers: Bool }
    struct Site: Codable { var id: UUID; var title: String; var url: String; var category: String; var tags: [String]
        var vpn: Bool; var ua: String?; var order: Int; var fav: Bool; var visited: Date? }
    struct Media: Codable { var id: UUID; var title: String; var file: String; var hls: Bool; var duration: Double
        var thumb: String?; var tags: [String]; var rating: Int; var site: String?; var source: String?; var created: Date; var played: Date? }
    struct Clip: Codable { var id: UUID; var media: UUID; var label: String; var start: Double; var end: Double
        var rating: Int; var tags: [String]; var played: Date?; var count: Int }
    struct Heat: Codable { var media: UUID; var buckets: [Int]; var updated: Date }
    struct Kegel: Codable { var id: UUID; var date: Date; var week: Int; var slow: Int; var fast: Int; var reverse: Int; var done: Bool }
    struct Edge: Codable { var id: UUID; var date: Date; var stage: Int; var sec: Double; var stops: Int; var release: Bool; var relax: Int }
    struct TrainerSet: Codable { var week: Int; var start: Date; var cooldown: Int; var scale: Double; var hours: [Int]
        var audio: String; var volume: Float; var stage: Int }
    struct Libido: Codable { var id: UUID; var at: Date; var type: String; var score: Int?; var stim: Int?; var count: Int; var time: String? }
    struct Energy: Codable { var hours: Int; var lead: Int; var limit: Int; var cooldown: Int; var weekends: Bool; var dates: [Date] }
    struct Preset: Codable { var id: UUID; var name: String; var mode: String; var min: Int; var max: Int; var minutes: Int
        var edge: Bool; var haptic: Bool; var audio: Bool }
    struct Challenge: Codable { var id: UUID; var date: Date; var category: String; var title: String; var minutes: Int
        var done: Bool; var rating: Int? }
    // Phase 4 로컬 AI: 프리셋·대화 기록만 (모델 가중치·생성 이미지 파일은 넣지 않음)
    struct Scenario: Codable { var id: UUID; var title: String; var system: String; var persona: String; var style: String
        var examples: String; var korean: Bool; var thinking: Bool; var temperature: Float; var topP: Float
        var repetition: Float; var maxTokens: Int; var updated: Date }
    struct ChatSession: Codable { var id: UUID; var title: String; var preset: UUID?; var updated: Date }
    struct ChatMessage: Codable { var id: UUID; var session: UUID; var role: String; var content: String
        var image: String?; var created: Date }

    var cycles: [Cycle] = []
    var dayLogs: [DayLog] = []
    var cycleSettings: CycleSet?
    var sites: [Site] = []
    var media: [Media] = []
    var clips: [Clip] = []
    var heatmaps: [Heat] = []
    var kegel: [Kegel] = []
    var edging: [Edge] = []
    var trainerSettings: TrainerSet?
    var libido: [Libido] = []
    var energy: Energy?
    var presets: [Preset] = []
    var challenges: [Challenge] = []
    var scenarios: [Scenario] = []
    var chatSessions: [ChatSession] = []
    var chatMessages: [ChatMessage] = []

    var recordCount: Int {
        cycles.count + dayLogs.count + sites.count + media.count + clips.count + heatmaps.count + kegel.count
            + edging.count + libido.count + presets.count + challenges.count
            + scenarios.count + chatSessions.count + chatMessages.count
    }

    init() {}

    // 나중에 칸이 늘어도 예전 백업이 읽히게
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "DropFill"
        cycles = try c.decodeIfPresent([Cycle].self, forKey: .cycles) ?? []
        dayLogs = try c.decodeIfPresent([DayLog].self, forKey: .dayLogs) ?? []
        cycleSettings = try c.decodeIfPresent(CycleSet.self, forKey: .cycleSettings)
        sites = try c.decodeIfPresent([Site].self, forKey: .sites) ?? []
        media = try c.decodeIfPresent([Media].self, forKey: .media) ?? []
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        heatmaps = try c.decodeIfPresent([Heat].self, forKey: .heatmaps) ?? []
        kegel = try c.decodeIfPresent([Kegel].self, forKey: .kegel) ?? []
        edging = try c.decodeIfPresent([Edge].self, forKey: .edging) ?? []
        trainerSettings = try c.decodeIfPresent(TrainerSet.self, forKey: .trainerSettings)
        libido = try c.decodeIfPresent([Libido].self, forKey: .libido) ?? []
        energy = try c.decodeIfPresent(Energy.self, forKey: .energy)
        presets = try c.decodeIfPresent([Preset].self, forKey: .presets) ?? []
        challenges = try c.decodeIfPresent([Challenge].self, forKey: .challenges) ?? []
        scenarios = try c.decodeIfPresent([Scenario].self, forKey: .scenarios) ?? []
        chatSessions = try c.decodeIfPresent([ChatSession].self, forKey: .chatSessions) ?? []
        chatMessages = try c.decodeIfPresent([ChatMessage].self, forKey: .chatMessages) ?? []
    }

    private static func all<T: PersistentModel>(_ ctx: ModelContext, _ t: T.Type) -> [T] {
        (try? ctx.fetch(FetchDescriptor<T>())) ?? []
    }

    @MainActor
    static func collect(_ ctx: ModelContext) -> BackupPayload {
        var p = BackupPayload()
        p.cycles = all(ctx, CycleRecord.self).map { .init(id: $0.id, start: $0.startDate, end: $0.endDate, note: $0.note) }
        p.dayLogs = all(ctx, CycleDailyLog.self).map {
            .init(date: $0.date, intimacy: $0.hadIntimacy, pms: $0.pmsSeverity, memo: $0.memo, bbt: $0.basalTemperature, lh: $0.lhPositive)
        }
        p.cycleSettings = all(ctx, CycleSettings.self).first.map {
            .init(cycle: $0.defaultCycleLength, period: $0.defaultPeriodLength, notify: $0.notificationsEnabled,
                  pmsDays: $0.pmsAlertDaysBefore, excludeOutliers: $0.excludeOutliers)
        }
        p.sites = all(ctx, BookmarkSite.self).map {
            .init(id: $0.id, title: $0.title, url: $0.urlString, category: $0.category, tags: $0.tags, vpn: $0.requiresVPN,
                  ua: $0.customUserAgent, order: $0.sortOrder, fav: $0.isFavorite, visited: $0.lastVisitedAt)
        }
        p.media = all(ctx, VaultMediaItem.self).map {
            .init(id: $0.id, title: $0.title, file: $0.localFileName, hls: $0.isHLS, duration: $0.durationSec,
                  thumb: $0.thumbnailFileName, tags: $0.tags, rating: $0.rating, site: $0.sourceSiteName,
                  source: $0.sourceURL, created: $0.createdAt, played: $0.lastPlayedAt)
        }
        p.clips = all(ctx, MediaClip.self).map {
            .init(id: $0.id, media: $0.mediaID, label: $0.label, start: $0.startSec, end: $0.endSec,
                  rating: $0.rating, tags: $0.tags, played: $0.lastPlayedAt, count: $0.playCount)
        }
        p.heatmaps = all(ctx, MediaWatchHeatmap.self).map { .init(media: $0.mediaID, buckets: $0.buckets, updated: $0.updatedAt) }
        p.kegel = all(ctx, PFMTSessionLog.self).map {
            .init(id: $0.id, date: $0.date, week: $0.programWeek, slow: $0.slowReps, fast: $0.fastReps, reverse: $0.reverseReps, done: $0.completed)
        }
        p.edging = all(ctx, EdgingSessionLog.self).map {
            .init(id: $0.id, date: $0.date, stage: $0.stage, sec: $0.totalDurationSec, stops: $0.stopCycleCount,
                  release: $0.finishedWithRelease, relax: $0.relaxationScore)
        }
        p.trainerSettings = all(ctx, TrainerSettings.self).first.map {
            .init(week: $0.currentProgramWeek, start: $0.programStartDate, cooldown: $0.cooldownSec, scale: $0.hapticIntensityScale,
                  hours: $0.dailyReminderHours, audio: $0.audioPulseMode, volume: $0.audioPulseVolume, stage: $0.edgingStage)
        }
        p.libido = all(ctx, LibidoLog.self).map {
            .init(id: $0.id, at: $0.timestamp, type: $0.type, score: $0.conditionScore, stim: $0.stimulationLevel, count: $0.count, time: $0.timeOfDay)
        }
        p.energy = all(ctx, EnergySaveConfig.self).first.map {
            .init(hours: $0.targetSaveHours, lead: $0.leadDaysBeforeLowRisk, limit: $0.weeklySoloLimit,
                  cooldown: $0.softLockCooldownSec, weekends: $0.includeWeekends, dates: $0.customTargetDates)
        }
        p.presets = all(ctx, RhythmPresetConfig.self).map {
            .init(id: $0.id, name: $0.name, mode: $0.mode, min: $0.minBPM, max: $0.maxBPM, minutes: $0.durationMin,
                  edge: $0.enableEdgePulse, haptic: $0.enableHaptic, audio: $0.enableAudio)
        }
        p.challenges = all(ctx, ChallengeSessionLog.self).map {
            .init(id: $0.id, date: $0.date, category: $0.category, title: $0.title, minutes: $0.targetMinutes,
                  done: $0.completed, rating: $0.rating)
        }
        p.scenarios = all(ctx, ScenarioPreset.self).map {
            .init(id: $0.id, title: $0.title, system: $0.systemPrompt, persona: $0.persona, style: $0.speechStyle,
                  examples: $0.fewShotExamples, korean: $0.forceKorean, thinking: $0.thinking, temperature: $0.temperature,
                  topP: $0.topP, repetition: $0.repetitionPenalty, maxTokens: $0.maxTokens, updated: $0.updatedAt)
        }
        // 휘발성 세션은 원래 DB에 없지만 혹시 남은 것도 빼고 저장
        let kept = all(ctx, LocalChatSession.self).filter { !$0.isEphemeral }
        p.chatSessions = kept.map { .init(id: $0.id, title: $0.title, preset: $0.presetID, updated: $0.updatedAt) }
        let keptIDs = Set(kept.map(\.id))
        p.chatMessages = all(ctx, LocalChatMessage.self).filter { keptIDs.contains($0.sessionID) }.map {
            .init(id: $0.id, session: $0.sessionID, role: $0.role, content: $0.content,
                  image: $0.linkedImageFileName, created: $0.createdAt)
        }
        return p
    }

    /// overwrite: 지금 기록을 모두 지우고 백업으로 바꿈. merge: 같은 UUID(또는 같은 날짜)는 건너뛰고 없는 것만 추가
    @MainActor
    func apply(to ctx: ModelContext, mode: VaultBackupManager.RestoreMode) {
        let over = mode == .overwrite
        func wipe<T: PersistentModel>(_ t: T.Type) { for o in BackupPayload.all(ctx, t) { ctx.delete(o) } }
        if over {
            wipe(CycleRecord.self); wipe(CycleDailyLog.self); wipe(CycleSettings.self)
            wipe(BookmarkSite.self); wipe(VaultMediaItem.self); wipe(MediaClip.self); wipe(MediaWatchHeatmap.self)
            wipe(PFMTSessionLog.self); wipe(EdgingSessionLog.self); wipe(TrainerSettings.self)
            wipe(LibidoLog.self); wipe(EnergySaveConfig.self); wipe(RhythmPresetConfig.self); wipe(ChallengeSessionLog.self)
            wipe(ScenarioPreset.self); wipe(LocalChatSession.self); wipe(LocalChatMessage.self)
        }
        let cal = Calendar.current

        let haveCycles = Set(BackupPayload.all(ctx, CycleRecord.self).map(\.id))
        for c in cycles where !haveCycles.contains(c.id) {
            let r = CycleRecord(startDate: c.start, endDate: c.end, note: c.note)
            r.id = c.id
            ctx.insert(r)
        }
        let haveDays = BackupPayload.all(ctx, CycleDailyLog.self).map(\.date)
        for d in dayLogs where !haveDays.contains(where: { cal.isDate($0, inSameDayAs: d.date) }) {
            let l = CycleDailyLog(date: d.date)
            l.hadIntimacy = d.intimacy; l.pmsSeverity = d.pms; l.memo = d.memo; l.basalTemperature = d.bbt; l.lhPositive = d.lh
            ctx.insert(l)
        }
        if let s = cycleSettings, BackupPayload.all(ctx, CycleSettings.self).isEmpty {
            let n = CycleSettings()
            n.defaultCycleLength = s.cycle; n.defaultPeriodLength = s.period; n.notificationsEnabled = s.notify
            n.pmsAlertDaysBefore = s.pmsDays; n.excludeOutliers = s.excludeOutliers
            ctx.insert(n)
        }

        let haveSites = Set(BackupPayload.all(ctx, BookmarkSite.self).map(\.id))
        for s in sites where !haveSites.contains(s.id) {
            let n = BookmarkSite(title: s.title, urlString: s.url, category: s.category, tags: s.tags, requiresVPN: s.vpn, sortOrder: s.order)
            n.id = s.id; n.customUserAgent = s.ua; n.isFavorite = s.fav; n.lastVisitedAt = s.visited
            ctx.insert(n)
        }
        // 영상 기록은 기기에 파일이 남아 있을 때만 되살림 (재설치 후에는 파일이 없음)
        let haveMedia = Set(BackupPayload.all(ctx, VaultMediaItem.self).map(\.id))
        for m in media where !haveMedia.contains(m.id)
            && FileManager.default.fileExists(atPath: VaultFiles.media.appendingPathComponent(m.file).path) {
            let n = VaultMediaItem(title: m.title, localFileName: m.file, isHLS: m.hls)
            n.id = m.id; n.durationSec = m.duration; n.thumbnailFileName = m.thumb; n.tags = m.tags; n.rating = m.rating
            n.sourceSiteName = m.site; n.sourceURL = m.source; n.createdAt = m.created; n.lastPlayedAt = m.played
            ctx.insert(n)
        }
        let haveClips = Set(BackupPayload.all(ctx, MediaClip.self).map(\.id))
        for c in clips where !haveClips.contains(c.id) {
            let n = MediaClip(mediaID: c.media, label: c.label, startSec: c.start, endSec: c.end)
            n.id = c.id; n.rating = c.rating; n.tags = c.tags; n.lastPlayedAt = c.played; n.playCount = c.count
            ctx.insert(n)
        }
        let haveHeat = Set(BackupPayload.all(ctx, MediaWatchHeatmap.self).map(\.mediaID))
        for h in heatmaps where !haveHeat.contains(h.media) {
            let n = MediaWatchHeatmap(mediaID: h.media)
            n.buckets = h.buckets; n.updatedAt = h.updated
            ctx.insert(n)
        }

        let haveKegel = Set(BackupPayload.all(ctx, PFMTSessionLog.self).map(\.id))
        for k in kegel where !haveKegel.contains(k.id) {
            let n = PFMTSessionLog(programWeek: k.week)
            n.id = k.id; n.date = k.date; n.slowReps = k.slow; n.fastReps = k.fast; n.reverseReps = k.reverse; n.completed = k.done
            ctx.insert(n)
        }
        let haveEdge = Set(BackupPayload.all(ctx, EdgingSessionLog.self).map(\.id))
        for e in edging where !haveEdge.contains(e.id) {
            let n = EdgingSessionLog(stage: e.stage)
            n.id = e.id; n.date = e.date; n.totalDurationSec = e.sec; n.stopCycleCount = e.stops
            n.finishedWithRelease = e.release; n.relaxationScore = e.relax
            ctx.insert(n)
        }
        if let t = trainerSettings, BackupPayload.all(ctx, TrainerSettings.self).isEmpty {
            let n = TrainerSettings()
            n.currentProgramWeek = t.week; n.programStartDate = t.start; n.cooldownSec = t.cooldown
            n.hapticIntensityScale = t.scale; n.dailyReminderHours = t.hours; n.audioPulseMode = t.audio
            n.audioPulseVolume = t.volume; n.edgingStage = t.stage
            ctx.insert(n)
        }

        let haveLibido = Set(BackupPayload.all(ctx, LibidoLog.self).map(\.id))
        for l in libido where !haveLibido.contains(l.id) {
            let n = LibidoLog(kind: LibidoLog.Kind(rawValue: l.type) ?? .soloRelease, at: l.at, count: l.count)
            n.id = l.id; n.conditionScore = l.score; n.stimulationLevel = l.stim; n.timeOfDay = l.time
            ctx.insert(n)
        }
        if let e = energy, BackupPayload.all(ctx, EnergySaveConfig.self).isEmpty {
            let n = EnergySaveConfig()
            n.targetSaveHours = e.hours; n.leadDaysBeforeLowRisk = e.lead; n.weeklySoloLimit = e.limit
            n.softLockCooldownSec = e.cooldown; n.includeWeekends = e.weekends; n.customTargetDates = e.dates
            ctx.insert(n)
        }
        let havePresets = Set(BackupPayload.all(ctx, RhythmPresetConfig.self).map(\.id))
        for p in presets where !havePresets.contains(p.id) {
            let n = RhythmPresetConfig(name: p.name, mode: RhythmPreset(rawValue: p.mode) ?? .gradualBuild)
            n.id = p.id; n.minBPM = p.min; n.maxBPM = p.max; n.durationMin = p.minutes
            n.enableEdgePulse = p.edge; n.enableHaptic = p.haptic; n.enableAudio = p.audio
            ctx.insert(n)
        }
        let haveChallenges = Set(BackupPayload.all(ctx, ChallengeSessionLog.self).map(\.id))
        for c in challenges where !haveChallenges.contains(c.id) {
            let n = ChallengeSessionLog(category: c.category, title: c.title, targetMinutes: c.minutes)
            n.id = c.id; n.date = c.date; n.completed = c.done; n.rating = c.rating
            ctx.insert(n)
        }
        let haveScenarios = Set(BackupPayload.all(ctx, ScenarioPreset.self).map(\.id))
        for x in scenarios where !haveScenarios.contains(x.id) {
            let n = ScenarioPreset(title: x.title)
            n.id = x.id; n.systemPrompt = x.system; n.persona = x.persona; n.speechStyle = x.style
            n.fewShotExamples = x.examples; n.forceKorean = x.korean; n.thinking = x.thinking
            n.temperature = x.temperature; n.topP = x.topP; n.repetitionPenalty = x.repetition
            n.maxTokens = x.maxTokens; n.updatedAt = x.updated
            ctx.insert(n)
        }
        let haveSessions = Set(BackupPayload.all(ctx, LocalChatSession.self).map(\.id))
        for x in chatSessions where !haveSessions.contains(x.id) {
            let n = LocalChatSession(title: x.title, presetID: x.preset)
            n.id = x.id; n.updatedAt = x.updated
            ctx.insert(n)
        }
        let haveMessages = Set(BackupPayload.all(ctx, LocalChatMessage.self).map(\.id))
        for x in chatMessages where !haveMessages.contains(x.id) {
            let n = LocalChatMessage(sessionID: x.session, role: x.role, content: x.content)
            n.id = x.id; n.linkedImageFileName = x.image; n.createdAt = x.created
            ctx.insert(n)
        }
    }
}
