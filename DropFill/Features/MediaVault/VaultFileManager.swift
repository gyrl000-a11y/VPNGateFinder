import AVFoundation
import Foundation
import Observation
import UIKit

/// 보관함 폴더: 앱 샌드박스 Application Support/Vault (사진첩 권한 안 씀, iCloud 백업 제외, 잠금 중 읽기 불가)
enum VaultFiles {
    static let root: URL = PrivateStore.directory.deletingLastPathComponent().appendingPathComponent("Vault", isDirectory: true)
    static let media = root.appendingPathComponent("Media", isDirectory: true)
    static let thumbs = root.appendingPathComponent("Thumbs", isDirectory: true)

    static func prepare() {
        let fm = FileManager.default
        for d in [root, media, thumbs] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        }
        excludeFromBackup(root)
    }

    static func excludeFromBackup(_ url: URL) {
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
    }

    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        excludeFromBackup(url)
    }

    static func delete(_ item: VaultMediaItem) {
        try? FileManager.default.removeItem(at: item.fileURL)
        if let t = item.thumbnailURL { try? FileManager.default.removeItem(at: t) }
    }

    /// 길이와 썸네일(10% 지점)을 만들어 item에 채움
    static func finalize(_ item: VaultMediaItem) async {
        let asset = AVURLAsset(url: item.fileURL)
        let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let duration = dur.isFinite ? dur : 0
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        // 정확한 프레임을 고집하면 키프레임이 먼 영상에서 실패해 썸네일이 안 생김 → 근처 프레임 허용
        gen.requestedTimeToleranceBefore = CMTime(seconds: 3, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 3, preferredTimescale: 600)
        let at = CMTime(seconds: max(min(1, duration), duration * 0.1), preferredTimescale: 600)
        var thumbName: String?
        if let cg = try? await gen.image(at: at).image,
           let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.7) {
            let name = item.id.uuidString + ".jpg"
            let url = thumbs.appendingPathComponent(name)
            if (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil {
                excludeFromBackup(url)
                thumbName = name
            }
        }
        await MainActor.run {
            item.durationSec = duration
            if let thumbName { item.thumbnailFileName = thumbName }
        }
    }

    /// 파일 앱에서 고른 영상을 보관함으로 복사
    static func importFile(_ src: URL) throws -> String {
        prepare()
        let ext = src.pathExtension.isEmpty ? "mp4" : src.pathExtension.lowercased()
        let name = UUID().uuidString + "." + ext
        let dst = media.appendingPathComponent(name)
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: src, to: dst)
        protect(dst)
        return name
    }
}

