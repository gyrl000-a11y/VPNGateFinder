import Foundation
import Observation
import Security
import SwiftData

/// 없앤 기능이 남긴 파일 정리 + 앱 저장 공간 보기.
/// v2.6의 로컬 AI가 받아 둔 모델(Application Support/Vault/AIModels)이 수십 GB를 차지해서
/// v3.0 첫 실행 때 한 번 자동으로 지우고, 설정 → 저장 공간에서도 언제든 지울 수 있게 한다.
@MainActor
@Observable
final class StorageJanitor {
    static let shared = StorageJanitor()
    private static let doneKey = "janitor.v3.done"

    struct Usage: Equatable {
        var media: Int64 = 0
        var privateStore: Int64 = 0
        var leftovers: Int64 = 0
        var caches: Int64 = 0
        var total: Int64 { media + privateStore + leftovers + caches }
    }

    private(set) var usage = Usage()
    private(set) var measuring = false
    private(set) var cleaning = false
    /// 마지막 정리 결과 문구
    private(set) var lastResult: String?

    nonisolated static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// 없앤 기능의 폴더 (AI 모델·생성 이미지·필름 카메라 프리셋)
    nonisolated static var leftoverFolders: [URL] {
        let vault = appSupport.appendingPathComponent("Vault", isDirectory: true)
        return [vault.appendingPathComponent("AIModels", isDirectory: true),
                vault.appendingPathComponent("Generated", isDirectory: true),
                appSupport.appendingPathComponent("FilmCamera", isDirectory: true)]
    }

    nonisolated static var cacheFolders: [URL] {
        [FileManager.default.temporaryDirectory,
         FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]]
    }

    /// 앱을 켤 때 한 번만: 남은 AI 모델·이미지·카메라 파일과 Drive 로그인 정보를 지운다
    func runOnceAfterUpdate() {
        guard !UserDefaults.standard.bool(forKey: Self.doneKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        Self.forgetGoogleDrive()
        Task {
            await removeLeftovers()
            Self.purgeLegacyRows()
        }
    }

    /// AI 모델·생성 이미지·카메라 프리셋 폴더 삭제
    func removeLeftovers() async {
        cleaning = true
        let freed = await Task.detached(priority: .utility) { () -> Int64 in
            var total: Int64 = 0
            for d in StorageJanitor.leftoverFolders where FileManager.default.fileExists(atPath: d.path) {
                total += StorageJanitor.size(of: d)
                try? FileManager.default.removeItem(at: d)
            }
            return total
        }.value
        cleaning = false
        lastResult = freed > 0 ? "\(Self.format(freed)) 비웠어요" : "지울 파일이 없어요"
        await measure()
    }

    /// 임시 파일·캐시 비우기 (보관함 영상·기록·설정은 건드리지 않음)
    func clearCaches() async {
        cleaning = true
        let freed = await Task.detached(priority: .utility) { () -> Int64 in
            var total: Int64 = 0
            let fm = FileManager.default
            for d in StorageJanitor.cacheFolders {
                for u in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] {
                    total += StorageJanitor.size(of: u)
                    try? fm.removeItem(at: u)
                }
            }
            return total
        }.value
        cleaning = false
        lastResult = freed > 0 ? "\(Self.format(freed)) 비웠어요" : "지울 파일이 없어요"
        await measure()
    }

    func measure() async {
        measuring = true
        let media = PrivateStore.directory.deletingLastPathComponent()
            .appendingPathComponent("Vault/Media", isDirectory: true)
        let store = PrivateStore.directory
        usage = await Task.detached(priority: .utility) {
            Usage(media: StorageJanitor.size(of: media),
                  privateStore: StorageJanitor.size(of: store),
                  leftovers: StorageJanitor.leftoverFolders.map(StorageJanitor.size(of:)).reduce(0, +),
                  caches: StorageJanitor.cacheFolders.map(StorageJanitor.size(of:)).reduce(0, +))
        }.value
        measuring = false
    }

    nonisolated static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        if !isDir.boolValue {
            let v = try? url.resourceValues(forKeys: Set(keys))
            return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        return total
    }

    nonisolated static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 예전 Google Drive 로그인 토큰·자동 백업 비밀번호·클라이언트 ID 삭제
    nonisolated static func forgetGoogleDrive() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "app.personal.dropfill.backup"]
        SecItemDelete(q as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "googleClientID")
    }

    /// 없앤 기능의 저장 줄(AI 모델 목록·대화·생성 이미지 기록) 삭제
    static func purgeLegacyRows() {
        guard let c = PrivateStore.container else { return }
        let ctx = c.mainContext
        try? ctx.delete(model: InstalledAIModel.self)
        try? ctx.delete(model: ScenarioPreset.self)
        try? ctx.delete(model: LocalChatSession.self)
        try? ctx.delete(model: LocalChatMessage.self)
        try? ctx.delete(model: GeneratedImageItem.self)
        for s in (try? ctx.fetch(FetchDescriptor<BackupSettings>())) ?? [] {
            s.googleDriveAutoBackupEnabled = false
            s.driveFileID = nil
            s.driveFolderID = nil
        }
        try? ctx.save()
    }
}
