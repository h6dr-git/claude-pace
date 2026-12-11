import Foundation

// Everything the menu says about Gemini (Antigravity `agy usage --json`),
// without AppKit: compiled alongside Claude's pure files in the unit tests.

final class GeminiSnapshotStore {
    static let shared = GeminiSnapshotStore()
    let url: URL

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Cadence/gemini-snapshot.json")) {
        self.url = url
    }

    func load(at now: Date = Date()) -> GeminiSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GeminiSnapshot.self, from: data).droppingEndedWindows(at: now)
    }
}

// MARK: - Gemini menu-bar ring selection

/// The "geminiRing" value in settings.json.
enum GeminiRingSetting: Equatable {
    /// Concentric double ring: outer = weekly, inner = 5-hour (or secondary bucket).
    case double
    /// Single ring: the usable Gemini bucket closest to exhaustion.
    case auto
    /// Pinned to a specific bucket ID (e.g. "gemini-weekly", "gemini-5h").
    case pinned(String)

    private static let bucketPrefix = "bucket:"

    init?(rawValue: String) {
        switch rawValue {
        case "double":
            self = .double
            return
        case "auto":
            self = .auto
            return
        default:
            break
        }
        guard rawValue.hasPrefix(GeminiRingSetting.bucketPrefix) else { return nil }
        let id = String(rawValue.dropFirst(GeminiRingSetting.bucketPrefix.count))
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self = .pinned(id)
    }

    var rawValue: String {
        switch self {
        case .double: return "double"
        case .auto: return "auto"
        case .pinned(let id): return GeminiRingSetting.bucketPrefix + id
        }
    }
}

struct GeminiRingOption: Equatable {
    let title: String
    let setting: GeminiRingSetting
    let isSelected: Bool
    var isEnabled: Bool = true
}

struct GeminiRingCandidate: Equatable {
    let bucketId: String
    let label: String
    /// 0...100.
    let used: Double
    /// Elapsed fraction of the window (0...1), or nil for unopened / unknown-length windows.
    let pace: Double?

    static func all(in snapshot: GeminiSnapshot, at now: Date) -> [GeminiRingCandidate] {
        let reading = snapshot.droppingEndedWindows(at: now)
        guard reading.isOfficial else { return [] }
        var candidates: [GeminiRingCandidate] = []
        for (group, bucket, display) in GeminiBucketLayout.orderedBuckets(in: reading) {
            _ = group
            guard bucket.isUsable, let used = bucket.effectiveUsedPercentage else { continue }
            var pace: Double?
            if let reset = bucket.resets_at, reset.isFinite, reset > 0,
               let length = bucket.windowKind.length {
                let calc = WindowCalc(
                    used: used,
                    resetsAt: Date(timeIntervalSince1970: reset),
                    length: length,
                    now: now
                )
                pace = calc.elapsedFrac
            }
            candidates.append(GeminiRingCandidate(
                bucketId: bucket.id,
                label: display.ringLabel,
                used: used,
                pace: pace
            ))
        }
        return candidates
    }
}

struct GeminiRingChoice: Equatable {
    let display: RingDisplay<GeminiRingCandidate>
    /// The pinned bucket ID that has no reading right now, so auto picked
    /// instead. nil for double, auto, or a usable pin.
    let fellBackFrom: String?

    var candidate: GeminiRingCandidate {
        switch display {
        case .single(let c):
            return c
        case .concentric(let outer, let inner):
            return outer.candidate ?? inner.candidate!
        }
    }

    var bucketId: String { candidate.bucketId }

    var isConcentric: Bool {
        if case .concentric = display { return true }
        return false
    }

    var outerCandidate: GeminiRingCandidate? {
        if case .concentric(let outer, _) = display { return outer.candidate }
        return nil
    }

    var innerCandidate: GeminiRingCandidate? {
        if case .concentric(_, let inner) = display { return inner.candidate }
        return nil
    }

    func headerSuffix(forBucketId bucketId: String) -> String? {
        switch display {
        case .single(let c):
            return c.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame ? " · 링" : nil
        case .concentric(let outer, let inner):
            if let o = outer.candidate, o.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame {
                return " · 겉 링"
            }
            if let i = inner.candidate, i.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame {
                return " · 안 링"
            }
            return nil
        }
    }

    static func choose(_ setting: GeminiRingSetting, in snapshot: GeminiSnapshot?, at now: Date) -> GeminiRingChoice? {
        guard let snapshot else { return nil }
        let candidates = GeminiRingCandidate.all(in: snapshot, at: now)
        switch setting {
        case .double:
            return chooseConcentric(candidates: candidates, in: snapshot, at: now)
        case .auto:
            return closestToExhaustion(candidates).map {
                GeminiRingChoice(display: .single($0), fellBackFrom: nil)
            }
        case .pinned(let targetId):
            if let pinned = candidates.first(where: { $0.bucketId.caseInsensitiveCompare(targetId) == .orderedSame }) {
                return GeminiRingChoice(display: .single(pinned), fellBackFrom: nil)
            }
            return closestToExhaustion(candidates).map {
                GeminiRingChoice(display: .single($0), fellBackFrom: targetId)
            }
        }
    }

    /// Outer = primary weekly bucket; inner = primary 5-hour bucket (or
    /// tightest remaining bucket). An ended/unavailable partner stays `.missing`
    /// so the ring draws a dashed track rather than faking 0%; a snapshot with
    /// only one bucket collapses cleanly to `.single`.
    private static func chooseConcentric(
        candidates: [GeminiRingCandidate],
        in snapshot: GeminiSnapshot,
        at now: Date
    ) -> GeminiRingChoice? {
        guard !candidates.isEmpty else { return nil }
        let reading = snapshot.droppingEndedWindows(at: now)
        let ordered = GeminiBucketLayout.orderedBuckets(in: reading)
        func candidate(for bucketId: String) -> GeminiRingCandidate? {
            candidates.first { $0.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame }
        }

        let weeklyItem = ordered.first { $0.1.windowKind == .weekly }
        let outerLayer: ConcentricLayer<GeminiRingCandidate>?
        if let (_, bucket, _) = weeklyItem {
            outerLayer = candidate(for: bucket.id).map { .value($0) } ?? .missing
        } else {
            outerLayer = nil
        }

        let fiveItem = ordered.first { item in
            item.1.windowKind == .fiveHour
                && item.1.id.caseInsensitiveCompare(weeklyItem?.1.id ?? "") != .orderedSame
        }
        let innerLayer: ConcentricLayer<GeminiRingCandidate>?
        if let (_, bucket, _) = fiveItem {
            innerLayer = candidate(for: bucket.id).map { .value($0) } ?? .missing
        } else {
            let remaining = candidates.filter { cand in
                cand.bucketId.caseInsensitiveCompare(weeklyItem?.1.id ?? "") != .orderedSame
            }
            innerLayer = closestToExhaustion(remaining).map { .value($0) }
        }

        if let outer = outerLayer, let inner = innerLayer,
           outer.candidate != nil || inner.candidate != nil {
            return GeminiRingChoice(display: .concentric(outer: outer, inner: inner), fellBackFrom: nil)
        }
        if let only = outerLayer?.candidate ?? innerLayer?.candidate ?? closestToExhaustion(candidates) {
            return GeminiRingChoice(display: .single(only), fellBackFrom: nil)
        }
        return nil
    }

    static func closestToExhaustion(_ candidates: [GeminiRingCandidate]) -> GeminiRingCandidate? {
        var best: GeminiRingCandidate?
        for candidate in candidates {
            if let current = best, candidate.used <= current.used { continue }
            best = candidate
        }
        return best
    }

    static func options(
        for setting: GeminiRingSetting,
        in snapshot: GeminiSnapshot?,
        at now: Date
    ) -> [GeminiRingOption] {
        var options = [
            GeminiRingOption(title: "이중 링 (겉: 주간 · 안: 보조)", setting: .double, isSelected: setting == .double),
            GeminiRingOption(title: "자동 (가장 많이 쓴 한도)", setting: .auto, isSelected: setting == .auto)
        ]
        let candidates = snapshot.map { GeminiRingCandidate.all(in: $0, at: now) } ?? []
        for candidate in candidates {
            var selected = false
            if case .pinned(let pinned) = setting {
                selected = pinned.caseInsensitiveCompare(candidate.bucketId) == .orderedSame
            }
            options.append(GeminiRingOption(
                title: candidate.label,
                setting: .pinned(candidate.bucketId),
                isSelected: selected
            ))
        }
        if case .pinned(let pinned) = setting,
           !candidates.contains(where: { $0.bucketId.caseInsensitiveCompare(pinned) == .orderedSame }) {
            let label = GeminiBucketLayout.label(forBucketId: pinned, in: snapshot)
            options.append(GeminiRingOption(
                title: "\(label) (지금 값 없음)",
                setting: setting,
                isSelected: true,
                isEnabled: false
            ))
        }
        return options
    }
}

// MARK: - Bucket ordering & labels

struct GeminiBucketDisplay: Equatable {
    let sectionTitle: String
    let ringLabel: String
}

enum GeminiBucketLayout {
    static func orderedGroups(in snapshot: GeminiSnapshot) -> [GeminiQuotaGroup] {
        snapshot.visibleGroups.sorted { left, right in
            if left.isPrimaryGeminiGroup != right.isPrimaryGeminiGroup {
                return left.isPrimaryGeminiGroup
            }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
    }

    static func orderedBuckets(in snapshot: GeminiSnapshot) -> [(GeminiQuotaGroup, GeminiQuotaBucket, GeminiBucketDisplay)] {
        var result: [(GeminiQuotaGroup, GeminiQuotaBucket, GeminiBucketDisplay)] = []
        let groups = orderedGroups(in: snapshot)
        let multiplePrimary = groups.filter(\.isPrimaryGeminiGroup).count > 1

        for group in groups {
            let sortedBuckets = group.buckets.sorted { left, right in
                if left.windowKind.sortOrder != right.windowKind.sortOrder {
                    return left.windowKind.sortOrder < right.windowKind.sortOrder
                }
                return left.id.localizedCaseInsensitiveCompare(right.id) == .orderedAscending
            }
            var kindCounts: [String: Int] = [:]
            for bucket in sortedBuckets {
                let key = "\(bucket.windowKind)"
                kindCounts[key, default: 0] += 1
            }
            for bucket in sortedBuckets {
                let display = displayNames(
                    group: group,
                    bucket: bucket,
                    includeGroupPrefix: !group.isPrimaryGeminiGroup || multiplePrimary,
                    disambiguateKind: (kindCounts["\(bucket.windowKind)"] ?? 0) > 1
                )
                result.append((group, bucket, display))
            }
        }
        return result
    }

    static func label(forBucketId bucketId: String, in snapshot: GeminiSnapshot?) -> String {
        if let snapshot {
            for (_, bucket, display) in orderedBuckets(in: snapshot) {
                if bucket.id.caseInsensitiveCompare(bucketId) == .orderedSame {
                    return display.ringLabel
                }
            }
            // Even if the group was hidden (e.g. partner group now idle), check all stored groups.
            for group in snapshot.groups ?? [] {
                if let bucket = group.buckets.first(where: { $0.id.caseInsensitiveCompare(bucketId) == .orderedSame }) {
                    let display = displayNames(
                        group: group,
                        bucket: bucket,
                        includeGroupPrefix: !group.isPrimaryGeminiGroup,
                        disambiguateKind: false
                    )
                    return display.ringLabel
                }
            }
        }
        let kind = GeminiBucketWindow.parse(window: nil, id: bucketId)
        if kind != .unknown, bucketId.lowercased().hasPrefix("gemini") {
            return kind.shortLabel(fallback: bucketId)
        }
        return bucketId
    }

    private static func displayNames(
        group: GeminiQuotaGroup,
        bucket: GeminiQuotaBucket,
        includeGroupPrefix: Bool,
        disambiguateKind: Bool
    ) -> GeminiBucketDisplay {
        let fallback = bucket.name.flatMap { $0.isEmpty ? nil : $0 } ?? bucket.id
        var section = bucket.windowKind.sectionLabel(fallback: fallback)
        var short = bucket.windowKind.shortLabel(fallback: fallback)
        if disambiguateKind {
            section += " (\(bucket.id))"
            short += " (\(bucket.id))"
        }
        if includeGroupPrefix {
            let groupName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !groupName.isEmpty {
                section = "\(groupName) · \(section)"
                short = "\(groupName) \(short)"
            }
        }
        return GeminiBucketDisplay(sectionTitle: section, ringLabel: short)
    }
}

// MARK: - Presentation

struct GeminiUsageView {
    let snapshot: GeminiSnapshot?
    let polled: Bool
    let now: Date
    let ring: GeminiRingChoice?
    /// In dual mode Claude already prints the pace-tick legend; omit duplicate.
    let includeLegend: Bool

    init(
        snapshot: GeminiSnapshot?,
        polled: Bool = true,
        now: Date = Date(),
        ring: GeminiRingChoice? = nil,
        includeLegend: Bool = true
    ) {
        self.snapshot = snapshot?.droppingEndedWindows(at: now)
        self.polled = polled
        self.now = now
        self.ring = ring
        self.includeLegend = includeLegend
    }

    var toolTip: String {
        guard let snapshot else { return "AI Usage · Gemini 조회 대기" }
        var parts: [String] = []
        if let ring {
            switch ring.display {
            case .single(let c):
                parts.append("링 \(c.label) \(geminiPct(c.used))")
            case .concentric(let outer, let inner):
                let outerText = outer.candidate.map { "\($0.label) \(geminiPct($0.used))" } ?? "?"
                let innerText = inner.candidate.map { "\($0.label) \(geminiPct($0.used))" } ?? "?"
                parts.append("겉 \(outerText)")
                parts.append("안 \(innerText)")
            }
        }
        let shownInRing: (String) -> Bool = { bucketId in
            guard let ring else { return false }
            switch ring.display {
            case .single(let c):
                return c.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame
            case .concentric(let outer, let inner):
                return outer.candidate?.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame
                    || inner.candidate?.bucketId.caseInsensitiveCompare(bucketId) == .orderedSame
            }
        }
        for (_, bucket, display) in GeminiBucketLayout.orderedBuckets(in: snapshot) {
            guard bucket.isUsable, let used = bucket.effectiveUsedPercentage else { continue }
            if shownInRing(bucket.id) { continue }
            switch bucket.windowKind {
            case .weekly: parts.append("주 \(geminiPct(used))")
            case .fiveHour: parts.append("5h \(geminiPct(used))")
            default: parts.append("\(display.ringLabel) \(geminiPct(used))")
            }
            if parts.count >= 3 { break }
        }
        guard !parts.isEmpty else { return "AI Usage · Gemini 한도 미확인" }
        return "AI Usage · Gemini · " + parts.joined(separator: " · ")
    }

    var entries: [MenuEntry] {
        guard let snapshot else {
            return [.line("스냅샷 없음"), .line("터미널에서 `agy` 로그인 후 조회됩니다")]
        }
        var entries: [MenuEntry] = []
        let items = GeminiBucketLayout.orderedBuckets(in: snapshot)

        for (_, bucket, display) in items {
            let reading = snapshot.reading(for: bucket, at: now)
            let headerTitle = display.sectionTitle + (ring?.headerSuffix(forBucketId: bucket.id) ?? "")

            switch reading {
            case .current(let used, let resetsAt):
                entries.append(.separator)
                entries.append(.header(headerTitle))
                let resetDate = Date(timeIntervalSince1970: resetsAt)
                if let length = bucket.windowKind.length {
                    let calc = WindowCalc(used: used, resetsAt: resetDate, length: length, now: now)
                    if bucket.windowKind.isWeekly {
                        var detail = "사용 \(geminiPct(calc.used))"
                        if let projected = calc.projected {
                            detail += " · 예상 \(geminiPct(projected)) \(geminiVerdict(calc.verdict))"
                        }
                        entries.append(.bar(used: calc.used / 100, pace: calc.elapsedFrac, text: detail))
                        entries.append(.line("리셋까지 \(geminiDur(calc.remaining)) (\(geminiClock(calc.resetsAt))) · 경과 \(geminiPct(calc.elapsedFrac * 100))"))
                        if let plan = UsageView.planningLine(used: calc.used, remaining: calc.remaining) {
                            entries.append(.line(plan))
                        }
                    } else {
                        entries.append(.bar(used: calc.used / 100, pace: calc.elapsedFrac, text: "사용 \(geminiPct(calc.used))"))
                        entries.append(.line("리셋까지 \(geminiDur(calc.remaining)) (\(geminiClock(calc.resetsAt)))"))
                    }
                } else {
                    entries.append(.bar(used: used / 100, pace: nil, text: "사용 \(geminiPct(used))"))
                    let remaining = max(resetsAt - now.timeIntervalSince1970, 0)
                    entries.append(.line("리셋까지 \(geminiDur(remaining)) (\(geminiClock(resetDate)))"))
                }

            case .unopened:
                entries.append(.separator)
                entries.append(.header(headerTitle))
                entries.append(.bar(used: 0, pace: nil, text: "사용 0% · 지금 열린 창 없음"))
                entries.append(.line("다음 메시지부터 새로 시작"))

            case .endedSinceLastPoll(let endedAt):
                entries.append(.separator)
                entries.append(.header(display.sectionTitle))
                let when = geminiClock(Date(timeIntervalSince1970: endedAt))
                let next = polled ? "새 값은 다음 조회 때" : "이 모드에선 새로 조회하지 않음"
                let text = bucket.windowKind.isWeekly
                    ? "\(when)에 리셋됨 · \(next)"
                    : "\(when)에 창 끝남 · \(next)"
                entries.append(.line(text))

            case .noOpenWindow(let endedAt):
                entries.append(.separator)
                entries.append(.header(display.sectionTitle))
                let when = geminiClock(Date(timeIntervalSince1970: endedAt))
                if polled && !bucket.windowKind.isWeekly {
                    entries.append(.line("지금 열린 창 없음 (\(when)에 끝남) · 다음 메시지부터 새로 시작"))
                } else {
                    let next = polled ? "새 값은 다음 조회 때" : "이 모드에선 새로 조회하지 않음"
                    let text = bucket.windowKind.isWeekly
                        ? "\(when)에 리셋됨 · \(next)"
                        : "\(when)에 창 끝남 · \(next)"
                    entries.append(.line(text))
                }

            case .disabled:
                entries.append(.separator)
                entries.append(.header(display.sectionTitle))
                entries.append(.line("사용 불가 — 한도가 비활성화됨"))

            case .unavailable:
                entries.append(.separator)
                entries.append(.header(display.sectionTitle))
                entries.append(.line("사용률 값 없음 — 조회값에 유효한 잔여율이 없음"))
            }
        }

        if items.isEmpty {
            entries.append(.line("한도 값 없음 — 공식 조회에서 쿼터를 받지 못함"))
        }

        if includeLegend {
            entries.append(.separator)
            entries.append(.line("│ 세로선 = 지금 페이스 (여기까지면 딱 맞음)"))
        }
        if let pinnedId = ring?.fellBackFrom {
            if !includeLegend { entries.append(.separator) }
            let label = GeminiBucketLayout.label(forBucketId: pinnedId, in: snapshot)
            entries.append(.line("링: \(label) 지금 값 없음 · 자동으로 표시"))
        }
        if let capturedAt = snapshot.capturedAt {
            if !includeLegend && ring?.fellBackFrom == nil {
                entries.append(.separator)
            }
            entries.append(.line("\(geminiDur(now.timeIntervalSince1970 - capturedAt)) 전 갱신"))
        }
        return GeminiUsageView.withoutStraySeparators(entries)
    }

    private static func withoutStraySeparators(_ entries: [MenuEntry]) -> [MenuEntry] {
        var kept: [MenuEntry] = []
        for entry in entries {
            if entry == .separator, kept.last == nil || kept.last == .separator { continue }
            kept.append(entry)
        }
        return kept
    }
}

// MARK: - Formatting helpers (mirrors Usage.swift)

private func geminiPct(_ x: Double) -> String {
    guard x.isFinite, abs(x) < 1e6 else { return "?" }
    return "\(Int(x.rounded()))%"
}

private func geminiVerdict(_ v: PaceVerdict) -> String {
    switch v {
    case .under:  return "→ 더 써도 됨"
    case .onpace: return "→ 딱 맞음"
    case .over:   return "→ 아껴 써"
    case .warmup: return ""
    }
}

private func geminiDur(_ s: TimeInterval) -> String {
    guard s.isFinite, abs(s) < 100 * 365 * 24 * 3600 else { return "?" }
    if s < 0 { return s >= -60 ? "0초" : "?" }
    let t = Int(s.rounded())
    if t < 60 { return "\(t)초" }
    let m = t / 60
    if m < 60 { return "\(m)분" }
    let h = m / 60, mm = m % 60
    if h < 24 { return mm > 0 ? "\(h)시간 \(mm)분" : "\(h)시간" }
    let d = h / 24, hh = h % 24
    return hh > 0 ? "\(d)일 \(hh)시간" : "\(d)일"
}

private func geminiClock(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "M/d HH:mm"
    let text = f.string(from: d)
    return text.isEmpty ? "?" : text
}
