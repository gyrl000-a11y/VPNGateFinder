import Foundation

/// 시청 히트맵 계산 (5초 버킷)
enum HeatmapMath {
    static let bucketSeconds = 5.0

    static func bucket(for t: Double) -> Int { max(0, Int(t / bucketSeconds)) }

    static func record(_ b: Int, into buckets: inout [Int]) {
        if buckets.count <= b { buckets += Array(repeating: 0, count: b - buckets.count + 1) }
        buckets[b] += 1
    }

    /// 많이 본 순서로 상위 n개 지점 (서로 3버킷 = 15초 이상 떨어진 것만)
    static func peaks(_ buckets: [Int], count n: Int = 3, minGap: Int = 3) -> [Int] {
        let order = buckets.indices.filter { buckets[$0] > 0 }.sorted {
            buckets[$0] != buckets[$1] ? buckets[$0] > buckets[$1] : $0 < $1
        }
        var picked: [Int] = []
        for i in order where picked.allSatisfy({ abs($0 - i) >= minGap }) {
            picked.append(i)
            if picked.count == n { break }
        }
        return picked
    }

    /// 버킷 번호 → 그 구간 시작 시각(초)
    static func seconds(of bucket: Int) -> Double { Double(bucket) * bucketSeconds }

    /// 피크 지점 기준 -5초 ~ +25초 구간들, 겹치면 합침 (쇼츠 피드용)
    static func peakRanges(_ buckets: [Int], duration: Double, count n: Int = 3) -> [ClosedRange<Double>] {
        let raw = peaks(buckets, count: n).map { b -> ClosedRange<Double> in
            let c = seconds(of: b)
            let lo = max(0, c - 5)
            let hi = duration > 0 ? min(duration, c + 25) : c + 25
            return lo...max(lo + 1, hi)
        }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for r in raw {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }
}

/// 질림 방지 가중치 셔플: 별점이 높고 오래 안 본 클립일수록 자주, 직전 3개는 제외
struct WeightedHighlightShuffler {
    struct Candidate: Equatable {
        var id: UUID
        var rating: Int
        var lastPlayedAt: Date?
    }

    static let recentExclusion = 3

    static func weight(rating: Int, lastPlayedAt: Date?, now: Date) -> Double {
        let days = lastPlayedAt.map { max(0, now.timeIntervalSince($0) / 86_400) } ?? 30
        return Double(max(1, rating)) * (1.0 + min(days, 30.0) * 0.25)
    }

    /// 다음 클립. random은 0..<1 값을 돌려주는 함수 (테스트에서 고정값을 넣음)
    static func next(from items: [Candidate], recent: [UUID], now: Date = Date(),
                     random: () -> Double = { Double.random(in: 0..<1) }) -> Candidate? {
        let blocked = Set(recent.suffix(recentExclusion))
        var pool = items.filter { !blocked.contains($0.id) }
        if pool.isEmpty { pool = items }
        guard !pool.isEmpty else { return nil }
        let weights = pool.map { weight(rating: $0.rating, lastPlayedAt: $0.lastPlayedAt, now: now) }
        let total = weights.reduce(0, +)
        var r = random() * total
        for (i, w) in weights.enumerated() {
            if r < w { return pool[i] }
            r -= w
        }
        return pool.last
    }
}
