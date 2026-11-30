import CommonCrypto
import Foundation

/// HLS(.m3u8) 재생목록 해석 (순수 계산, 테스트 가능)
struct HLSPlaylist: Sendable {
    struct Variant: Hashable, Sendable {
        var url: URL
        var bandwidth: Int
        var resolution: String?
        var audioGroup: String?
        var height: Int {
            guard let r = resolution, let h = r.split(separator: "x").last else { return 0 }
            return Int(h) ?? 0
        }
    }

    struct Rendition: Hashable, Sendable {
        var groupID: String
        var url: URL
        var isDefault: Bool
        var language: String?
    }

    struct Key: Hashable, Sendable {
        var method: String
        var uri: URL?
        var iv: Data?
        var keyFormat: String?

        /// FairPlay·Widevine 같은 DRM이면 저장하지 않는다
        var isDRM: Bool {
            let m = method.uppercased()
            if m.hasPrefix("SAMPLE-AES") { return true }
            if let f = keyFormat?.lowercased(), f != "identity" { return true }
            if let s = uri?.scheme?.lowercased(), s == "skd" || s == "data" && m != "AES-128" { return true }
            return false
        }
    }

    struct ByteRange: Hashable, Sendable {
        var length: Int
        var offset: Int
        var header: String { "bytes=\(offset)-\(offset + length - 1)" }
    }

    struct Segment: Hashable, Sendable {
        var url: URL
        var duration: Double
        var sequence: Int
        var key: Key?
        var range: ByteRange?
    }

    var variants: [Variant] = []
    var audio: [Rendition] = []
    var segments: [Segment] = []
    var initSegment: URL?
    var initRange: ByteRange?
    var endList = false

    var isMaster: Bool { !variants.isEmpty }
    var totalDuration: Double { segments.reduce(0) { $0 + $1.duration } }
    var usesDRM: Bool { segments.contains { $0.key?.isDRM == true } }

    /// 화질 높은 순
    var sortedVariants: [Variant] {
        variants.sorted { ($0.height, $0.bandwidth) > ($1.height, $1.bandwidth) }
    }

    func audioRendition(for v: Variant) -> Rendition? {
        guard let g = v.audioGroup else { return nil }
        let group = audio.filter { $0.groupID == g }
        return group.first(where: \.isDefault) ?? group.first
    }

    static func parse(_ text: String, base: URL) -> HLSPlaylist {
        var p = HLSPlaylist()
        var pendingInf: [String: String]?
        var duration = 0.0
        var sequence = 0
        var key: Key?
        var range: ByteRange?
        var lastRangeEnd = 0
        let lines = text.replacingOccurrences(of: "\r", with: "").split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        for line in lines where !line.isEmpty {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingInf = attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let a = attributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
                if a["TYPE"] == "AUDIO", let g = a["GROUP-ID"], let u = a["URI"], let url = URL(string: u, relativeTo: base)?.absoluteURL {
                    p.audio.append(.init(groupID: g, url: url, isDefault: a["DEFAULT"] == "YES", language: a["LANGUAGE"]))
                }
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line.hasPrefix("#EXTINF:") {
                let v = line.dropFirst("#EXTINF:".count).split(separator: ",").first.map(String.init) ?? "0"
                duration = Double(v) ?? 0
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let a = attributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                let method = a["METHOD"] ?? "NONE"
                if method == "NONE" {
                    key = nil
                } else {
                    key = Key(method: method,
                              uri: a["URI"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL },
                              iv: a["IV"].flatMap(hexData),
                              keyFormat: a["KEYFORMAT"])
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                p.initSegment = a["URI"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
                if let br = a["BYTERANGE"] { p.initRange = byteRange(br, previousEnd: 0) }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                range = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)), previousEnd: lastRangeEnd)
            } else if line == "#EXT-X-ENDLIST" {
                p.endList = true
            } else if line.hasPrefix("#") {
                continue
            } else if let url = URL(string: line, relativeTo: base)?.absoluteURL {
                if let inf = pendingInf {
                    p.variants.append(.init(url: url, bandwidth: Int(inf["BANDWIDTH"] ?? "") ?? 0,
                                            resolution: inf["RESOLUTION"], audioGroup: inf["AUDIO"]))
                    pendingInf = nil
                } else {
                    p.segments.append(.init(url: url, duration: duration, sequence: sequence, key: key, range: range))
                    if let r = range { lastRangeEnd = r.offset + r.length }
                    sequence += 1
                    duration = 0
                    range = nil
                }
            }
        }
        return p
    }

    /// KEY=VALUE,KEY="VALUE, with comma" 형식
    static func attributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() {
            let k = key.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = value }
            key = ""; value = ""; inKey = true
        }
        for ch in s {
            if inKey {
                if ch == "=" { inKey = false } else if ch == "," { flush() } else { key.append(ch) }
            } else if ch == "\"" {
                quoted.toggle()
            } else if ch == "," && !quoted {
                flush()
            } else {
                value.append(ch)
            }
        }
        flush()
        return out
    }

    static func byteRange(_ s: String, previousEnd: Int) -> ByteRange? {
        let parts = s.split(separator: "@")
        guard let len = Int(parts[0]) else { return nil }
        let off = parts.count > 1 ? Int(parts[1]) ?? previousEnd : previousEnd
        return ByteRange(length: len, offset: off)
    }

    static func hexData(_ s: String) -> Data? {
        var hex = s.lowercased()
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        guard hex.count % 2 == 0 else { return nil }
        var d = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        return d
    }

    /// IV가 없으면 미디어 순번을 16바이트 빅엔디언으로 (HLS 규격)
    static func defaultIV(sequence: Int) -> Data {
        var d = Data(count: 16)
        var n = UInt64(max(0, sequence)).bigEndian
        withUnsafeBytes(of: &n) { d.replaceSubrange(8..<16, with: $0) }
        return d
    }

    /// AES-128-CBC 복호화 (PKCS7)
    static func decryptAES128(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, key.count, v.baseAddress,
                                i.baseAddress, data.count, o.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = moved
        return out
    }
}
