import Foundation

// MARK: - Gemini snapshot (matches what GeminiUsageCollector writes from `agy usage --json`)

/// The reset cadence of one Gemini/Antigravity quota bucket.
enum GeminiBucketWindow: Equatable {
    case weekly
    case fiveHour
    case hours(Int)
    case days(Int)
    case unknown

    static func parse(window: String?, id: String) -> GeminiBucketWindow {
        let candidates = [window, id]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        for raw in candidates {
            if raw == "weekly" || raw == "week" || raw == "7d" || raw.hasSuffix("-weekly") || raw.hasSuffix("_weekly") {
                return .weekly
            }
            if raw == "5h" || raw == "five_hour" || raw == "five-hour" || raw.hasSuffix("-5h") || raw.hasSuffix("_5h") {
                return .fiveHour
            }
            if raw == "daily" || raw == "day" || raw == "24h" || raw == "1d" {
                return .days(1)
            }
            if raw == "hourly" || raw == "1h" {
                return .hours(1)
            }
            if raw.hasSuffix("h"), let n = Int(raw.dropLast()), n > 0, n <= 24 * 31 {
                return n == 5 ? .fiveHour : .hours(n)
            }
            if raw.hasSuffix("d"), let n = Int(raw.dropLast()), n > 0, n <= 365 {
                return n == 7 ? .weekly : .days(n)
            }
        }
        return .unknown
    }

    var length: TimeInterval? {
        switch self {
        case .weekly: return WindowCalc.weekLength
        case .fiveHour: return WindowCalc.fiveHourLength
        case .hours(let n): return TimeInterval(n) * 3600
        case .days(let n): return TimeInterval(n) * 86_400
        case .unknown: return nil
        }
    }

    var isWeekly: Bool { self == .weekly }

    /// Compact name for labels and tooltips ("주간 전체", "5시간").
    func shortLabel(fallback: String) -> String {
        switch self {
        case .weekly: return "주간 전체"
        case .fiveHour: return "5시간"
        case .hours(let n): return "\(n)시간"
        case .days(1): return "일간"
        case .days(let n): return "\(n)일"
        case .unknown: return fallback
        }
    }

    /// Section title for the primary Gemini group ("주간 전체 (7일)", "5시간").
    func sectionLabel(fallback: String) -> String {
        switch self {
        case .weekly: return "주간 전체 (7일)"
        case .fiveHour: return "5시간"
        case .hours(let n): return "\(n)시간"
        case .days(1): return "일간 (24시간)"
        case .days(let n): return "\(n)일"
        case .unknown: return fallback
        }
    }

    /// Sort priority within a group: weekly first, then 5-hour, then shorter/other.
    var sortOrder: Int {
        switch self {
        case .weekly: return 0
        case .fiveHour: return 1
        case .days: return 2
        case .hours: return 3
        case .unknown: return 4
        }
    }
}

struct GeminiQuotaBucket: Codable, Equatable {
    let id: String
    let name: String?
    let window: String?
    /// Official 0...1 remaining fraction from `agy usage --json`.
    let remaining_fraction: Double?
    /// Derived 0...100 used percentage (`(1 - remaining_fraction) * 100`).
    let used_percentage: Double?
    /// Unix epoch seconds when this window resets; nil when unopened or unknown.
    let resets_at: Double?
    /// True when `agy usage --json` reported epoch 0 (`1970-01-01T00:00:00Z`)
    /// with 100% remaining — meaning the quota is full and the window has not
    /// opened yet, rather than an ended window from 1970 or a parse failure.
    let unopened: Bool?
    let disabled: Bool?

    init(
        id: String,
        name: String? = nil,
        window: String? = nil,
        remaining_fraction: Double? = nil,
        used_percentage: Double? = nil,
        resets_at: Double? = nil,
        unopened: Bool? = nil,
        disabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remaining_fraction = remaining_fraction
        self.used_percentage = used_percentage
        self.resets_at = resets_at
        self.unopened = unopened
        self.disabled = disabled
    }

    var windowKind: GeminiBucketWindow {
        GeminiBucketWindow.parse(window: window, id: id)
    }

    var isDisabled: Bool { disabled == true }

    /// Validated 0...100 used percentage, or nil when missing or out of range.
    var effectiveUsedPercentage: Double? {
        if let used = used_percentage {
            return (used.isFinite && (0...100).contains(used)) ? used : nil
        }
        if let remaining = remaining_fraction {
            return (remaining.isFinite && (0...1).contains(remaining))
                ? min(max((1.0 - remaining) * 100.0, 0), 100)
                : nil
        }
        return nil
    }

    /// Official 0% used (100% remaining) whose window has not started yet.
    var isUnopened: Bool {
        guard !isDisabled, unopened == true, resets_at == nil,
              let used = effectiveUsedPercentage else { return false }
        return abs(used) < 1e-6
    }

    func hasEnded(at now: Date = Date()) -> Bool {
        guard let reset = resets_at, reset.isFinite, reset > 0 else { return false }
        return now.timeIntervalSince1970 >= reset
    }

    /// Once a bucket's reset instant has passed, its stored percentage belonged
    /// to the window that ended — drop it so nothing draws a stale number as
    /// current or fakes 0%, while keeping `resets_at` to say when it ended.
    func endingIfPast(at now: Date = Date()) -> GeminiQuotaBucket {
        guard hasEnded(at: now) else { return self }
        return GeminiQuotaBucket(
            id: id,
            name: name,
            window: window,
            remaining_fraction: nil,
            used_percentage: nil,
            resets_at: resets_at,
            unopened: false,
            disabled: disabled
        )
    }

    /// A reset lying further ahead than its window reaches (plus a day of slack)
    /// or non-positive is no reading at all — never crash or draw a fake pace.
    func blankIfOutOfRange(at now: Date = Date()) -> GeminiQuotaBucket {
        guard let reset = resets_at else { return self }
        let maxLength = windowKind.length ?? (31 * 86_400)
        if !reset.isFinite || reset <= 0 || reset - now.timeIntervalSince1970 > maxLength + RLWindow.resetSlack {
            return GeminiQuotaBucket(
                id: id,
                name: name,
                window: window,
                remaining_fraction: nil,
                used_percentage: nil,
                resets_at: nil,
                unopened: false,
                disabled: disabled
            )
        }
        return self
    }

    /// Usable as a live reading: either an open window with a finite 0...100
    /// percentage and a valid future reset, or an officially unopened 0% bucket.
    var isUsable: Bool {
        guard !isDisabled, effectiveUsedPercentage != nil else { return false }
        if isUnopened { return true }
        guard let reset = resets_at, reset.isFinite, reset > 0 else { return false }
        return true
    }
}

struct GeminiQuotaGroup: Codable, Equatable {
    let name: String
    let description: String?
    let buckets: [GeminiQuotaBucket]

    init(name: String, description: String? = nil, buckets: [GeminiQuotaBucket]) {
        self.name = name
        self.description = description
        self.buckets = buckets
    }

    /// The core Gemini model group ("Gemini Models" or bucket IDs prefixed with
    /// "gemini-"). Partner model groups such as "Claude and GPT models" (`3p-*`)
    /// are secondary and shown only when they have activity.
    var isPrimaryGeminiGroup: Bool {
        if name.localizedCaseInsensitiveContains("gemini") { return true }
        return buckets.contains { $0.id.lowercased().hasPrefix("gemini") }
    }

    /// True when at least one bucket is open, used, ended, or otherwise non-idle.
    var hasActivity: Bool {
        buckets.contains { bucket in
            if bucket.isDisabled { return false }
            if bucket.isUnopened { return false }
            return true
        }
    }
}

struct GeminiSnapshot: Codable, Equatable {
    static let expectedSchema = "gemini-usage.v1"
    static let expectedSource = "agy-usage"

    let schema: String?
    let source: String?
    let capturedAt: Double?
    let groups: [GeminiQuotaGroup]?

    init(
        schema: String? = GeminiSnapshot.expectedSchema,
        source: String? = GeminiSnapshot.expectedSource,
        capturedAt: Double?,
        groups: [GeminiQuotaGroup]?
    ) {
        self.schema = schema
        self.source = source
        self.capturedAt = capturedAt
        self.groups = groups
    }

    var isOfficial: Bool {
        schema == GeminiSnapshot.expectedSchema && source == GeminiSnapshot.expectedSource
    }

    func droppingEndedWindows(at now: Date = Date()) -> GeminiSnapshot {
        let updatedGroups = groups?.map { group in
            GeminiQuotaGroup(
                name: group.name,
                description: group.description,
                buckets: group.buckets.map { $0.endingIfPast(at: now).blankIfOutOfRange(at: now) }
            )
        }
        return GeminiSnapshot(
            schema: schema,
            source: source,
            capturedAt: capturedAt,
            groups: updatedGroups
        )
    }

    /// Primary Gemini groups always show; partner groups (e.g. Claude/GPT
    /// inside Antigravity) appear only when active so they don't clutter the
    /// dropdown when completely unused. If no group matches "gemini", every
    /// group stays visible so a future rename never hides data.
    var visibleGroups: [GeminiQuotaGroup] {
        guard let groups, !groups.isEmpty else { return [] }
        let hasPrimary = groups.contains { $0.isPrimaryGeminiGroup }
        guard hasPrimary else { return groups }
        return groups.filter { $0.isPrimaryGeminiGroup || $0.hasActivity }
    }

    var hasUsableWindow: Bool {
        guard isOfficial else { return false }
        return visibleGroups.contains { $0.buckets.contains { $0.isUsable } }
    }

    func hasFreshCapture(at now: Date, maximumAge: TimeInterval, maximumClockSkew: TimeInterval) -> Bool {
        guard let capturedAt, capturedAt.isFinite else { return false }
        let age = now.timeIntervalSince1970 - capturedAt
        return age >= -maximumClockSkew && age <= maximumAge
    }

    func reading(for bucket: GeminiQuotaBucket, at now: Date = Date()) -> GeminiBucketReading {
        if bucket.isDisabled { return .disabled }
        if bucket.hasEnded(at: now), let reset = bucket.resets_at {
            if let capturedAt, capturedAt.isFinite, capturedAt >= reset {
                return .noOpenWindow(endedAt: reset)
            }
            return .endedSinceLastPoll(endedAt: reset)
        }
        if bucket.isUnopened {
            return .unopened
        }
        guard let used = bucket.effectiveUsedPercentage,
              let reset = bucket.resets_at, reset.isFinite, reset > 0 else {
            return .unavailable
        }
        return .current(used: used, resetsAt: reset)
    }
}

enum GeminiBucketReading: Equatable {
    case current(used: Double, resetsAt: Double)
    /// Officially 100% remaining (0% used) before the first message opens the window.
    case unopened
    case endedSinceLastPoll(endedAt: Double)
    case noOpenWindow(endedAt: Double)
    case disabled
    case unavailable
}

// MARK: - Gemini collector state

/// Why the Gemini collector last succeeded or failed. Written by
/// `GeminiUsageCollector` on every poll (`gemini-collector-state.json`).
enum GeminiCollectorStatus: Equatable {
    case ok
    case signedOut
    case noLimits
    case cliMissing
    case cliOutdated
    case emptyOutput
    case parseFailed
    case timedOut
    case unknown(String)

    static func from(rawValue: String?) -> GeminiCollectorStatus? {
        guard let rawValue else { return nil }
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "": return nil
        case "ok": return .ok
        case "signed-out": return .signedOut
        case "no-limits": return .noLimits
        case "cli-missing": return .cliMissing
        case "cli-outdated": return .cliOutdated
        case "empty-output": return .emptyOutput
        case "parse-failed": return .parseFailed
        case "timed-out": return .timedOut
        case let other: return .unknown(other)
        }
    }

    var blocksCollection: Bool {
        switch self {
        case .ok: return false
        case .signedOut, .noLimits, .cliMissing, .cliOutdated, .emptyOutput, .parseFailed, .timedOut, .unknown:
            return true
        }
    }

    var menuDescription: String {
        switch self {
        case .ok: return "수집 정상"
        case .signedOut: return "터미널 agy 로그아웃 — `agy` 실행 후 로그인 필요"
        case .noLimits: return "`agy usage` 출력에 쿼터 한도가 없음"
        case .cliMissing: return "agy 명령을 찾을 수 없음"
        case .cliOutdated: return "agy 버전이 오래되어 `usage` 미지원 — 업그레이드 필요"
        case .emptyOutput: return "`agy usage` 출력이 비어 있음"
        case .parseFailed: return "`agy usage` 출력을 해석하지 못함"
        case .timedOut: return "agy가 응답하지 않음 — 시간 초과로 중단"
        case .unknown(let raw): return "수집기 상태 미상 (\(raw))"
        }
    }
}

struct GeminiCollectorState: Codable, Equatable {
    static let expectedSchema = "gemini-collector-state.v1"

    let schema: String?
    let status: String?
    let capturedAt: Double?
    let detail: String?

    var parsedStatus: GeminiCollectorStatus? {
        guard schema == GeminiCollectorState.expectedSchema else { return nil }
        return GeminiCollectorStatus.from(rawValue: status)
    }
}

final class GeminiCollectorStateStore {
    static let shared = GeminiCollectorStateStore()
    let url: URL

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Cadence/gemini-collector-state.json")) {
        self.url = url
    }

    func load() -> GeminiCollectorState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GeminiCollectorState.self, from: data)
    }
}
