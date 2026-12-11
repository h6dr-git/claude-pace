import Foundation

// Which Claude window the menu-bar ring shows. Foundation only, so the
// provider-selection tests compile it next to the snapshot model.

/// A Claude window the ring can show.
enum RingWindow: Equatable {
    /// The all-models weekly window.
    case week
    case five
    /// A per-model weekly bucket, by the name `/usage` printed.
    case model(String)

    /// What the menu calls it ("주간 전체", "5시간", "Fable 주간").
    var label: String {
        switch self {
        case .week: return "주간 전체"
        case .five: return "5시간"
        case .model(let name): return "\(name) 주간"
        }
    }

    /// The same window; model names compare case-insensitively, the way
    /// `Snapshot.modelBuckets` merges them.
    func matches(_ other: RingWindow) -> Bool {
        switch (self, other) {
        case (.week, .week), (.five, .five): return true
        case (.model(let a), .model(let b)): return a.caseInsensitiveCompare(b) == .orderedSame
        default: return false
        }
    }
}

/// The "ring" value in settings.json.
enum RingSetting: Equatable {
    /// Concentric double ring: outer = weekly all-models, inner = highest-used
    /// model bucket (or 5-hour window when no model bucket applies).
    case double
    /// Single ring: the usable window closest to exhaustion.
    case auto
    case pinned(RingWindow)

    private static let modelPrefix = "model:"

    /// "double" | "auto" | "week" | "five" | "model:<bucket name>"; nil for anything else.
    init?(rawValue: String) {
        switch rawValue {
        case "double": self = .double
        case "auto": self = .auto
        case "week": self = .pinned(.week)
        case "five": self = .pinned(.five)
        default:
            guard rawValue.hasPrefix(RingSetting.modelPrefix) else { return nil }
            let name = String(rawValue.dropFirst(RingSetting.modelPrefix.count))
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self = .pinned(.model(name))
        }
    }

    var rawValue: String {
        switch self {
        case .double: return "double"
        case .auto: return "auto"
        case .pinned(.week): return "week"
        case .pinned(.five): return "five"
        case .pinned(.model(let name)): return RingSetting.modelPrefix + name
        }
    }
}

/// One layer (outer or inner) of a concentric ring: either a live reading or
/// an expected window that has no usable reading right now (drawn as a dashed
/// track, never faked as 0%).
enum ConcentricLayer<Candidate: Equatable>: Equatable {
    case value(Candidate)
    case missing

    var candidate: Candidate? {
        if case .value(let candidate) = self { return candidate }
        return nil
    }
}

/// What one provider's menu-bar ring displays: a single arc or two concentric arcs.
enum RingDisplay<Candidate: Equatable>: Equatable {
    case single(Candidate)
    case concentric(outer: ConcentricLayer<Candidate>, inner: ConcentricLayer<Candidate>)
}

/// A window with a real reading right now, as the ring would draw it.
struct RingCandidate: Equatable {
    let window: RingWindow
    /// 0...100, as read.
    let used: Double
    /// Elapsed fraction of the window (0...1): the pace tick.
    let pace: Double

    /// Every usable window of `snapshot` (as read at `now`) in tie-break
    /// order: weekly, 5-hour, then the model buckets by name.
    static func all(in snapshot: Snapshot, at now: Date) -> [RingCandidate] {
        let reading = snapshot.droppingEndedWindows(at: now)
        var candidates: [RingCandidate] = []
        func add(_ window: RingWindow, _ rl: RLWindow?, length: TimeInterval) {
            guard let rl, rl.isUsable, let used = rl.used_percentage, let reset = rl.resets_at else { return }
            let calc = WindowCalc(used: used, resetsAt: Date(timeIntervalSince1970: reset), length: length, now: now)
            candidates.append(RingCandidate(window: window, used: used, pace: calc.elapsedFrac))
        }
        add(.week, reading.usableSevenDay, length: WindowCalc.weekLength)
        add(.five, reading.usableFiveHour, length: WindowCalc.fiveHourLength)
        for bucket in reading.usableModelBuckets {
            add(.model(bucket.name), bucket.window, length: WindowCalc.weekLength)
        }
        return candidates
    }
}

/// The window(s) the ring shows, and whether that was the setting's own pick.
struct RingChoice: Equatable {
    let display: RingDisplay<RingCandidate>
    /// The pinned window that has no reading right now, so auto picked
    /// instead. nil for double, auto, or a usable pin.
    let fellBackFrom: RingWindow?

    /// Primary candidate: the single ring's candidate, or the outer (else inner)
    /// candidate of a concentric ring.
    var candidate: RingCandidate {
        switch display {
        case .single(let c):
            return c
        case .concentric(let outer, let inner):
            return outer.candidate ?? inner.candidate!
        }
    }

    var window: RingWindow { candidate.window }

    var isConcentric: Bool {
        if case .concentric = display { return true }
        return false
    }

    var outerCandidate: RingCandidate? {
        if case .concentric(let outer, _) = display { return outer.candidate }
        return nil
    }

    var innerCandidate: RingCandidate? {
        if case .concentric(_, let inner) = display { return inner.candidate }
        return nil
    }

    /// Suffix for the matching dropdown section header (" · 링", " · 겉 링", " · 안 링").
    func headerSuffix(for window: RingWindow) -> String? {
        switch display {
        case .single(let c):
            return c.window.matches(window) ? " · 링" : nil
        case .concentric(let outer, let inner):
            if let o = outer.candidate, o.window.matches(window) { return " · 겉 링" }
            if let i = inner.candidate, i.window.matches(window) { return " · 안 링" }
            return nil
        }
    }

    /// nil when nothing is usable: the ring then draws "?", never 0%.
    static func choose(_ setting: RingSetting, in snapshot: Snapshot?, at now: Date) -> RingChoice? {
        guard let snapshot else { return nil }
        let candidates = RingCandidate.all(in: snapshot, at: now)
        switch setting {
        case .double:
            return chooseConcentric(candidates: candidates, in: snapshot, at: now)
        case .auto:
            return closestToExhaustion(candidates).map {
                RingChoice(display: .single($0), fellBackFrom: nil)
            }
        case .pinned(let window):
            if let pinned = candidates.first(where: { $0.window.matches(window) }) {
                return RingChoice(display: .single(pinned), fellBackFrom: nil)
            }
            return closestToExhaustion(candidates).map {
                RingChoice(display: .single($0), fellBackFrom: window)
            }
        }
    }

    /// Outer = weekly all-models; inner = tightest per-model weekly bucket,
    /// falling back to 5-hour when no model bucket applies. When one side has
    /// an expected window with no reading right now (ended/blanked), it stays
    /// `.missing` so the renderer draws a dashed track instead of faking 0%.
    /// When only one limit exists on the account, collapses cleanly to `.single`.
    private static func chooseConcentric(
        candidates: [RingCandidate],
        in snapshot: Snapshot,
        at now: Date
    ) -> RingChoice? {
        guard !candidates.isEmpty else { return nil }
        let reading = snapshot.droppingEndedWindows(at: now)
        let weekCandidate = candidates.first { $0.window == .week }
        let modelCandidates = candidates.filter {
            if case .model = $0.window { return true }
            return false
        }
        let bestModel = closestToExhaustion(modelCandidates)
        let fiveCandidate = candidates.first { $0.window == .five }

        let outerLayer: ConcentricLayer<RingCandidate>?
        if let weekCandidate {
            outerLayer = .value(weekCandidate)
        } else if reading.sevenDay?.resets_at != nil {
            outerLayer = .missing
        } else {
            outerLayer = nil
        }

        let hasVisibleEndedModelBucket = reading.modelBuckets.contains { bucket in
            switch reading.reading(bucket.window, at: now) {
            case .endedSinceLastPoll:
                return true
            case .noOpenWindow(let endedAt):
                return UsageView.printedBeforeReset(endedAt, capturedAt: reading.capturedAt)
            case .current, .unavailable:
                return false
            }
        }
        let hasExpectableFiveHour: Bool = {
            guard !reading.hasNoFiveHourLimit else { return false }
            if fiveCandidate != nil { return true }
            guard let fiveHour = reading.fiveHour else { return false }
            switch reading.reading(fiveHour, at: now) {
            case .current, .endedSinceLastPoll, .noOpenWindow:
                return true
            case .unavailable:
                return UsageView.fiveHourWithoutNumberLine(reading, at: now) != nil
            }
        }()

        let innerLayer: ConcentricLayer<RingCandidate>?
        if let bestModel {
            innerLayer = .value(bestModel)
        } else if hasVisibleEndedModelBucket {
            innerLayer = fiveCandidate.map { .value($0) } ?? .missing
        } else if let fiveCandidate {
            innerLayer = .value(fiveCandidate)
        } else if hasExpectableFiveHour {
            innerLayer = .missing
        } else {
            innerLayer = nil
        }

        if let outer = outerLayer, let inner = innerLayer,
           outer.candidate != nil || inner.candidate != nil {
            return RingChoice(display: .concentric(outer: outer, inner: inner), fellBackFrom: nil)
        }
        if let only = outerLayer?.candidate ?? innerLayer?.candidate ?? closestToExhaustion(candidates) {
            return RingChoice(display: .single(only), fellBackFrom: nil)
        }
        return nil
    }

    /// Highest used% wins; on a tie the earlier candidate (weekly, then
    /// 5-hour, then buckets by name).
    static func closestToExhaustion(_ candidates: [RingCandidate]) -> RingCandidate? {
        var best: RingCandidate?
        for candidate in candidates {
            if let current = best, candidate.used <= current.used { continue }
            best = candidate
        }
        return best
    }

    /// The "메뉴바 링" submenu: double ring, auto, then every window that has a
    /// reading right now (the all-models week, the 5-hour window, each bucket),
    /// the same windows the ring itself can draw.
    static func options(for setting: RingSetting, in snapshot: Snapshot?, at now: Date) -> [RingOption] {
        var options = [
            RingOption(title: "이중 링 (겉: 주간 · 안: 보조)", setting: .double, isSelected: setting == .double),
            RingOption(title: "자동 (가장 많이 쓴 한도)", setting: .auto, isSelected: setting == .auto)
        ]
        var windows: [RingWindow] = []
        if let reading = snapshot?.droppingEndedWindows(at: now) {
            if reading.usableSevenDay != nil { windows.append(.week) }
            if reading.usableFiveHour != nil { windows.append(.five) }
            windows += reading.usableModelBuckets.map { RingWindow.model($0.name) }
        }
        for window in windows {
            var selected = false
            if case .pinned(let pinned) = setting { selected = pinned.matches(window) }
            options.append(RingOption(title: window.label, setting: .pinned(window), isSelected: selected))
        }
        // A pinned window with no reading right now stays visible, checked
        // and greyed out, so the current setting is never missing from the
        // list (the ring meanwhile falls back to auto and the menu says so).
        if case .pinned(let pinned) = setting, !windows.contains(where: { $0.matches(pinned) }) {
            options.append(RingOption(
                title: "\(pinned.label) (지금 값 없음)", setting: setting, isSelected: true, isEnabled: false
            ))
        }
        return options
    }
}

/// One item of the "메뉴바 링" submenu.
struct RingOption: Equatable {
    let title: String
    let setting: RingSetting
    /// Checkmark: this is the current setting.
    let isSelected: Bool
    /// False for a pinned window that has no reading right now: shown so the
    /// setting stays visible, but there is nothing to switch to.
    var isEnabled: Bool = true
}

// MARK: - settings.json

/// ~/Library/Application Support/Cadence/settings.json:
/// {"schema":"cadence-settings.v1","ring":"double","geminiRing":"double"}
enum CadenceSettings {
    static let schema = "cadence-settings.v1"
    private static let acceptedSchemas: Set<String> = [schema, "claudepace-settings.v1"]

    /// Missing, unreadable, another schema or an unknown value all read as
    /// double ring: a settings problem must never blank the ring.
    static func ring(from data: Data?) -> RingSetting {
        guard let object = settingsObject(data),
              let raw = object["ring"] as? String,
              let setting = RingSetting(rawValue: raw) else { return .double }
        return setting
    }

    /// The file with `ring` set. Other keys of a v1 file are kept, so a
    /// newer build's settings survive this one changing the ring.
    static func data(setting ring: RingSetting, over existing: Data?) -> Data? {
        var object = settingsObject(existing) ?? [:]
        object["schema"] = schema
        object["ring"] = ring.rawValue
        guard var data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Missing, unreadable, another schema or an unknown value all read as double ring.
    static func geminiRing(from data: Data?) -> GeminiRingSetting {
        guard let object = settingsObject(data),
              let raw = object["geminiRing"] as? String,
              let setting = GeminiRingSetting(rawValue: raw) else { return .double }
        return setting
    }

    /// The file with `geminiRing` set, keeping `ring` and any other v1 keys.
    static func data(setting geminiRing: GeminiRingSetting, over existing: Data?) -> Data? {
        var object = settingsObject(existing) ?? [:]
        object["schema"] = schema
        object["geminiRing"] = geminiRing.rawValue
        guard var data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }
        data.append(0x0A)
        return data
    }

    private static func settingsObject(_ data: Data?) -> [String: Any]? {
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let foundSchema = object["schema"] as? String,
              acceptedSchemas.contains(foundSchema) else { return nil }
        return object
    }
}

struct CadenceSettingsStore {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(home: String) {
        url = URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/Cadence/settings.json")
    }

    func loadRing() -> RingSetting {
        CadenceSettings.ring(from: try? Data(contentsOf: url))
    }

    func loadGeminiRing() -> GeminiRingSetting {
        CadenceSettings.geminiRing(from: try? Data(contentsOf: url))
    }

    /// Written only when the user changes the ring, through a temporary
    /// file renamed into place: a reader never sees half a file.
    @discardableResult
    func saveRing(_ ring: RingSetting) -> Bool {
        writeSettings(CadenceSettings.data(setting: ring, over: try? Data(contentsOf: url)))
    }

    @discardableResult
    func saveGeminiRing(_ ring: GeminiRingSetting) -> Bool {
        writeSettings(CadenceSettings.data(setting: ring, over: try? Data(contentsOf: url)))
    }

    private func writeSettings(_ data: Data?) -> Bool {
        guard let data else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
