import Foundation
import SwiftData

/// 사용자가 직접 추가하는 사이트 (앱에 하드코딩된 주소 없음)
@Model
final class BookmarkSite {
    var id: UUID = UUID()
    var title: String = ""
    var urlString: String = ""
    var category: String = ""
    var tags: [String] = []
    var requiresVPN: Bool = false
    var customUserAgent: String?
    var sortOrder: Int = 0
    var isFavorite: Bool = false
    var lastVisitedAt: Date?

    init(title: String, urlString: String, category: String = "", tags: [String] = [],
         requiresVPN: Bool = false, sortOrder: Int = 0) {
        self.title = title
        self.urlString = urlString
        self.category = category
        self.tags = tags
        self.requiresVPN = requiresVPN
        self.sortOrder = sortOrder
    }

    var url: URL? { SiteURL.normalize(urlString) }
}

enum SiteURL {
    /// "example.com" → https://example.com
    static func normalize(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let withScheme = t.contains("://") ? t : "https://" + t
        guard let u = URL(string: withScheme), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host != nil else { return nil }
        return u
    }
}

/// 보관함에 저장한 영상 (앱 샌드박스 Vault/Media 안)
@Model
final class VaultMediaItem {
    #Index<VaultMediaItem>([\.createdAt])
    var id: UUID = UUID()
    var title: String = ""
    var localFileName: String = ""
    var isHLS: Bool = false
    var durationSec: Double = 0
    var thumbnailFileName: String?
    var tags: [String] = []
    var rating: Int = 0
    var sourceSiteName: String?
    var sourceURL: String?
    var createdAt: Date = Date()
    var lastPlayedAt: Date?

    init(title: String, localFileName: String, isHLS: Bool = false) {
        self.title = title
        self.localFileName = localFileName
        self.isHLS = isHLS
    }

    var fileURL: URL { VaultFiles.media.appendingPathComponent(localFileName) }
    var thumbnailURL: URL? { thumbnailFileName.map { VaultFiles.thumbs.appendingPathComponent($0) } }
}

/// 영상 안의 A-B 하이라이트 구간
@Model
final class MediaClip {
    #Index<MediaClip>([\.mediaID], [\.id])
    var id: UUID = UUID()
    var mediaID: UUID = UUID()
    var label: String = ""
    var startSec: Double = 0
    var endSec: Double = 0
    var rating: Int = 0
    var tags: [String] = []
    var lastPlayedAt: Date?
    var playCount: Int = 0

    init(mediaID: UUID, label: String, startSec: Double, endSec: Double) {
        self.mediaID = mediaID
        self.label = label
        self.startSec = startSec
        self.endSec = endSec
    }
}

/// 5초 단위 구간별 시청 횟수 (자동 누적)
@Model
final class MediaWatchHeatmap {
    #Index<MediaWatchHeatmap>([\.mediaID])
    var mediaID: UUID = UUID()
    /// 인덱스 = 5초 버킷 번호
    var buckets: [Int] = []
    var updatedAt: Date = Date()

    init(mediaID: UUID) { self.mediaID = mediaID }
}
