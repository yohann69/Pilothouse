import Foundation

/// A rung of a quality profile's ladder: one quality, or a group of equivalent qualities.
public struct ArrQualityTier: Sendable, Hashable {
    /// Quality id for a single quality, group id for a group.
    public var id: Int
    public var name: String
    public var qualities: [ArrQualityInfo]
    public var allowed: Bool
    /// The best quality of the tier (what an upgrade would land on).
    public var representative: ArrQualityInfo? { qualities.last }
}

public extension ArrQualityProfile {
    /// Tiers ordered worst → best.
    var tiers: [ArrQualityTier] {
        (items ?? []).compactMap { item in
            let members = item.items ?? []
            if !members.isEmpty {
                let qualities = members.compactMap(\.quality)
                return ArrQualityTier(id: item.id ?? qualities.first?.id ?? -1, name: item.name ?? qualities.last?.name ?? "Group",
                                      qualities: qualities, allowed: item.allowed ?? false)
            }
            guard let q = item.quality else { return nil }
            return ArrQualityTier(id: q.id ?? -1, name: q.name ?? "Unknown", qualities: [q], allowed: item.allowed ?? false)
        }
    }

    /// Position of a quality in the ladder (nil if the profile doesn't list it).
    func rank(ofQuality qualityId: Int?) -> Int? {
        guard let qualityId else { return nil }
        return tiers.firstIndex { $0.qualities.contains { $0.id == qualityId } }
    }

    var cutoffRank: Int? {
        guard let cutoff else { return nil }
        let t = tiers
        return t.firstIndex { $0.id == cutoff && $0.qualities.count > 1 } ?? t.firstIndex { $0.id == cutoff }
    }

    var cutoffTier: ArrQualityTier? { cutoffRank.map { tiers[$0] } }

    /// Number of allowed tiers between a quality and the cutoff (0 when already at or above it).
    func tierGap(fromQuality qualityId: Int?) -> Int {
        let t = tiers
        guard let cutoff = cutoffRank else { return 0 }
        let current = rank(ofQuality: qualityId) ?? -1
        guard current < cutoff else { return 0 }
        return t[(current + 1)...cutoff].filter(\.allowed).count
    }
}

/// Human-readable description of what an upgrade buys.
public enum ArrQualityGain {
    public static func sourceLabel(_ q: ArrQualityInfo?) -> String? {
        guard let q else { return nil }
        if let m = q.modifier?.lowercased(), m == "remux" { return "Remux" }
        if let m = q.modifier?.lowercased(), m == "brdisk" { return "BR-DISK" }
        switch (q.source ?? "").lowercased() {
        case "webdl", "web": return "WEB-DL"
        case "webrip": return "WEBRip"
        case "tv", "television": return "HDTV"
        case "televisionraw", "rawhd": return "Raw-HD"
        case "bluray": return "Blu-ray"
        case "blurayraw": return "Remux"
        case "dvd": return "DVD"
        case "cam", "telesync", "telecine", "workprint": return "Pre-release"
        case "", "unknown": return nil
        default: return q.source
        }
    }

    /// Relative quality of a source (higher is better).
    static func sourceScore(_ q: ArrQualityInfo?) -> Int {
        switch sourceLabel(q) {
        case "Remux", "BR-DISK": 6
        case "Blu-ray": 5
        case "WEB-DL": 4
        case "WEBRip": 3
        case "HDTV", "Raw-HD": 2
        case "DVD": 1
        default: 0
        }
    }

    public static func resolutionLabel(_ r: Int?) -> String? {
        guard let r, r > 0 else { return nil }
        return r >= 2160 ? "4K" : "\(r)p"
    }

    /// Short hints such as "1080p → 4K", "WEB-DL → Blu-ray", "Lossless remux".
    public static func hints(from current: ArrQualityInfo?, to target: ArrQualityInfo?) -> [String] {
        guard let target else { return [] }
        var out: [String] = []
        let cr = current?.resolution ?? 0, tr = target.resolution ?? 0
        if tr > cr, let t = resolutionLabel(tr) {
            out.append(resolutionLabel(cr).map { "\($0) → \(t)" } ?? "Up to \(t)")
            if tr >= 2160 && cr < 2160 { out.append("4× the pixels") }
        }
        let cs = sourceLabel(current), ts = sourceLabel(target)
        if let ts, ts != cs, sourceScore(target) > sourceScore(current) {
            out.append(cs.map { "\($0) → \(ts)" } ?? ts)
            if ts == "Remux" { out.append("Lossless video & audio") }
            else if ts == "Blu-ray" { out.append("Higher bitrate") }
        }
        if out.isEmpty { out.append("Better release of the same tier") }
        return out
    }
}
