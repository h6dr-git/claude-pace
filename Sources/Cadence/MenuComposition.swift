import Foundation

// What the menu bar shows, as one pure function of what was read: no AppKit,
// no singletons, no clock of its own. AppController applies the result (ring
// image, tooltip, menu items); `Cadence menu-preview` prints it.

/// The "기록" block's numbers, as the menu shows them.
struct MenuHistory: Equatable {
    let totalRecords: Int
    let claudeRecords: Int
    let codexRecords: Int
    /// The newest record's time as the menu shows it ("8/17 20:56").
    let lastRecord: String?

    static let empty = MenuHistory(totalRecords: 0, claudeRecords: 0, codexRecords: 0, lastRecord: nil)

    var hasRecords: Bool { totalRecords > 0 }
}

/// The Claude window drawn as the menu-bar ring.
struct ClaudeRing: Equatable {
    let window: RingWindow
    /// 0...100.
    let used: Double
    /// Elapsed fraction of the window (0...1): the pace tick.
    let pace: Double
    /// The reading stopped updating: the ring is drawn faded.
    let dimmed: Bool
}

/// One provider's menu-bar ring (used in Gemini mode and dual-ring mode).
struct ProviderRing: Equatable {
    let label: String
    /// 0...100.
    let used: Double
    /// Elapsed fraction of the window (0...1), or nil for unopened / unknown-length windows.
    let pace: Double?
    /// The reading stopped updating: the ring is drawn faded.
    let dimmed: Bool
}

/// One arc inside a concentric double ring.
struct RingArc: Equatable {
    let label: String
    /// 0...100.
    let used: Double
    /// Elapsed fraction of the window (0...1), or nil for unopened / unknown-length windows.
    let pace: Double?
}

/// Concentric double ring for one provider: outer = weekly, inner = secondary
/// (Claude model bucket or 5-hour; Gemini 5-hour).
struct ConcentricRing: Equatable {
    let outer: ConcentricLayer<RingArc>
    let inner: ConcentricLayer<RingArc>
    /// The reading stopped updating: both rings are drawn faded.
    let dimmed: Bool
}

/// One side of a dual-ring menu bar icon.
enum DualRingSlot: Equatable {
    case ring(ProviderRing)
    case concentric(ConcentricRing)
    case unavailable
}

/// What the status item draws.
enum MenuBarImage: Equatable {
    case claudeRing(ClaudeRing)
    case claudeConcentric(ConcentricRing)
    case geminiRing(ProviderRing)
    case geminiConcentric(ConcentricRing)
    /// Two rings side by side: Claude on the left, Gemini on the right.
    case dualRings(claude: DualRingSlot, gemini: DualRingSlot)
    /// The Codex view's own ring (`CodexUsageSnapshot.menuBarWindow`).
    case codexRing(used: Double)
    /// The question mark: nothing trustworthy to draw.
    case unavailable(accessibilityDescription: String)
}

struct MenuComposition: Equatable {
    /// Dropdown rows, top to bottom. The app adds the fixed items after them
    /// ("메뉴바 링" when ring options are not empty, "지금 갱신", "종료").
    let entries: [MenuEntry]
    let image: MenuBarImage
    let toolTip: String
    /// The Claude "메뉴바 링" choices; empty unless Claude is an active provider.
    let ringOptions: [RingOption]
    /// The Gemini "메뉴바 링" choices; empty unless Gemini is an active provider.
    let geminiRingOptions: [GeminiRingOption]

    /// The Claude window the ring shows in single-ring Claude mode; nil otherwise.
    var ring: ClaudeRing? {
        if case .claudeRing(let ring) = image { return ring }
        return nil
    }

    /// The Claude concentric double ring in single Claude or dual mode; nil otherwise.
    var claudeConcentric: ConcentricRing? {
        switch image {
        case .claudeConcentric(let ring): return ring
        case .dualRings(.concentric(let ring), _): return ring
        default: return nil
        }
    }

    /// The Gemini single ring shown in single Gemini or dual mode; nil otherwise.
    var geminiRing: ProviderRing? {
        switch image {
        case .geminiRing(let ring):
            return ring
        case .dualRings(_, .ring(let ring)):
            return ring
        default:
            return nil
        }
    }

    /// The Gemini concentric double ring in single Gemini or dual mode; nil otherwise.
    var geminiConcentric: ConcentricRing? {
        switch image {
        case .geminiConcentric(let ring): return ring
        case .dualRings(_, .concentric(let ring)): return ring
        default: return nil
        }
    }

    /// The whole menu bar state for one moment. Snapshots may be passed as
    /// stored: windows whose reset has passed by `now` are read as ended.
    /// Codex's rows and tooltip come in ready-made (`CodexUsageView`), and
    /// are only worked out when Codex is what the menu shows: a leftover
    /// codex-snapshot.json is never even formatted under another provider.
    static func compose(
        providerMode: PrimaryUsageProviderMode,
        claudeSnapshot storedClaudeSnapshot: Snapshot?,
        codexSnapshot: CodexUsageSnapshot? = nil,
        codexEntries: @autoclosure () -> [MenuEntry] = [],
        codexToolTip: @autoclosure () -> String = "",
        collectorState: ClaudeCollectorState? = nil,
        pollStatus: ClaudePollStatus = ClaudePollStatus(runningFor: nil, lastAttempt: nil),
        geminiSnapshot storedGeminiSnapshot: GeminiSnapshot? = nil,
        geminiCollectorState: GeminiCollectorState? = nil,
        geminiPollStatus: ClaudePollStatus = ClaudePollStatus(runningFor: nil, lastAttempt: nil),
        history: MenuHistory = .empty,
        ringSetting: RingSetting = .double,
        geminiRingSetting: GeminiRingSetting = .double,
        now: Date
    ) -> MenuComposition {
        let claudeSnapshot = storedClaudeSnapshot?.droppingEndedWindows(at: now)
        let geminiSnapshot = storedGeminiSnapshot?.droppingEndedWindows(at: now)
        let decision = PrimaryUsageSelector.decide(
            providerMode: providerMode,
            codexSnapshot: codexSnapshot,
            claudeSnapshot: claudeSnapshot,
            claudeCollectorState: collectorState,
            geminiSnapshot: geminiSnapshot,
            geminiCollectorState: geminiCollectorState,
            now: now
        )
        var entries: [MenuEntry]
        let image: MenuBarImage
        let toolTip: String
        var ringOptions: [RingOption] = []
        var geminiRingOptions: [GeminiRingOption] = []

        switch decision {
        case .claude:
            let built = buildClaudeBlock(
                decision: .claude,
                snapshot: claudeSnapshot,
                collectorState: collectorState,
                pollStatus: pollStatus,
                ringSetting: ringSetting,
                now: now
            )
            entries = built.entries
            if let concentric = built.concentric {
                image = .claudeConcentric(concentric)
            } else if let ring = built.ring {
                image = .claudeRing(ring)
            } else {
                image = .unavailable(accessibilityDescription: "Claude 사용량 확인 불가")
            }
            toolTip = built.singleToolTip
            ringOptions = RingChoice.options(for: ringSetting, in: claudeSnapshot, at: now)

        case .claudeUnavailable(let reason):
            let built = buildClaudeBlock(
                decision: .claudeUnavailable(reason),
                snapshot: claudeSnapshot,
                collectorState: collectorState,
                pollStatus: pollStatus,
                ringSetting: ringSetting,
                now: now
            )
            entries = built.entries
            image = .unavailable(accessibilityDescription: "Claude 사용량 확인 불가")
            toolTip = built.singleToolTip
            ringOptions = RingChoice.options(for: ringSetting, in: nil, at: now)

        case .gemini:
            let built = buildGeminiBlock(
                decision: .gemini,
                snapshot: geminiSnapshot,
                collectorState: geminiCollectorState,
                pollStatus: geminiPollStatus,
                ringSetting: geminiRingSetting,
                includeLegend: true,
                now: now
            )
            entries = built.entries
            if let concentric = built.concentric {
                image = .geminiConcentric(concentric)
            } else if let ring = built.ring {
                image = .geminiRing(ring)
            } else {
                image = .unavailable(accessibilityDescription: "Gemini 사용량 확인 불가")
            }
            toolTip = built.singleToolTip
            geminiRingOptions = GeminiRingChoice.options(for: geminiRingSetting, in: geminiSnapshot, at: now)

        case .geminiUnavailable(let reason):
            let built = buildGeminiBlock(
                decision: .unavailable(reason),
                snapshot: geminiSnapshot,
                collectorState: geminiCollectorState,
                pollStatus: geminiPollStatus,
                ringSetting: geminiRingSetting,
                includeLegend: true,
                now: now
            )
            entries = built.entries
            image = .unavailable(accessibilityDescription: "Gemini 사용량 확인 불가")
            toolTip = built.singleToolTip
            geminiRingOptions = GeminiRingChoice.options(for: geminiRingSetting, in: nil, at: now)

        case .claudeAndGemini:
            let claudeDecision = PrimaryUsageSelector.decideClaude(
                snapshot: claudeSnapshot,
                collectorState: collectorState,
                now: now
            )
            let geminiDecision = PrimaryUsageSelector.decideGemini(
                snapshot: geminiSnapshot,
                collectorState: geminiCollectorState,
                now: now
            )
            let claudeBuilt = buildClaudeBlock(
                decision: claudeDecision,
                snapshot: claudeSnapshot,
                collectorState: collectorState,
                pollStatus: pollStatus,
                ringSetting: ringSetting,
                now: now
            )
            let geminiBuilt = buildGeminiBlock(
                decision: geminiDecision,
                snapshot: geminiSnapshot,
                collectorState: geminiCollectorState,
                pollStatus: geminiPollStatus,
                ringSetting: geminiRingSetting,
                includeLegend: claudeDecision != .claude,
                now: now
            )
            entries = claudeBuilt.entries + [.separator] + geminiBuilt.entries
            let claudeSlot: DualRingSlot
            if let concentric = claudeBuilt.concentric {
                claudeSlot = .concentric(concentric)
            } else if let ring = claudeBuilt.ring {
                claudeSlot = .ring(ProviderRing(label: ring.window.label, used: ring.used, pace: ring.pace, dimmed: ring.dimmed))
            } else {
                claudeSlot = .unavailable
            }
            let geminiSlot: DualRingSlot
            if let concentric = geminiBuilt.concentric {
                geminiSlot = .concentric(concentric)
            } else if let ring = geminiBuilt.ring {
                geminiSlot = .ring(ring)
            } else {
                geminiSlot = .unavailable
            }
            image = .dualRings(claude: claudeSlot, gemini: geminiSlot)
            toolTip = "AI Usage · \(claudeBuilt.dualToolTipPart) · \(geminiBuilt.dualToolTipPart)"
            ringOptions = RingChoice.options(
                for: ringSetting,
                in: claudeDecision == .claude ? claudeSnapshot : nil,
                at: now
            )
            geminiRingOptions = GeminiRingChoice.options(
                for: geminiRingSetting,
                in: geminiDecision == .gemini ? geminiSnapshot : nil,
                at: now
            )

        case .codex:
            if let used = codexSnapshot?.menuBarWindow?.usedPercent {
                image = .codexRing(used: used)
            } else {
                image = .unavailable(accessibilityDescription: "Codex 사용량 확인 불가")
            }
            toolTip = codexToolTip()
            entries = codexEntries()

        case .grokUnavailable(let reason):
            image = .unavailable(accessibilityDescription: "Grok 사용량 확인 불가")
            toolTip = GrokUsageUnavailablePresentation.toolTip
            entries = grokUnavailableEntries(reason: reason)
        }

        // Claude stays a secondary readout under the other providers; under
        // Claude or dual mode it is already a primary block above.
        if !providerMode.shouldPollClaude, isWithinADay(claudeSnapshot, now: now) {
            entries.append(.separator)
            entries.append(.header("Claude · 전환 보조"))
            entries.append(contentsOf: FreshnessPresentation.secondaryEntries(snapshot: claudeSnapshot, now: now))
            entries.append(contentsOf: UsageView(snapshot: claudeSnapshot, polled: false, now: now).entries)
        }

        if history.hasRecords {
            entries.append(.separator)
            entries.append(.header("기록"))
            entries.append(.line("총 \(history.totalRecords)건 · Claude \(history.claudeRecords) · Codex \(history.codexRecords)"))
            if let last = history.lastRecord {
                entries.append(.line("마지막 기록 \(last)"))
            }
        }

        return MenuComposition(
            entries: entries,
            image: image,
            toolTip: toolTip,
            ringOptions: ringOptions,
            geminiRingOptions: geminiRingOptions
        )
    }

    private struct BuiltClaudeBlock {
        let entries: [MenuEntry]
        let ring: ClaudeRing?
        let concentric: ConcentricRing?
        let singleToolTip: String
        let dualToolTipPart: String
    }

    private static func buildClaudeBlock(
        decision: PrimaryUsageDecision,
        snapshot: Snapshot?,
        collectorState: ClaudeCollectorState?,
        pollStatus: ClaudePollStatus,
        ringSetting: RingSetting,
        now: Date
    ) -> BuiltClaudeBlock {
        switch decision {
        case .claude:
            let stale = SnapshotFreshness.of(snapshot, at: now).isStale
            let choice = RingChoice.choose(ringSetting, in: snapshot, at: now)
            let view = UsageView(snapshot: snapshot, polled: true, now: now, ring: choice)
            var ring: ClaudeRing?
            var concentric: ConcentricRing?
            if let choice {
                switch choice.display {
                case .single(let c):
                    ring = ClaudeRing(window: c.window, used: c.used, pace: c.pace, dimmed: stale)
                case .concentric(let outer, let inner):
                    func toArc(_ layer: ConcentricLayer<RingCandidate>) -> ConcentricLayer<RingArc> {
                        switch layer {
                        case .value(let c):
                            return .value(RingArc(label: c.window.label, used: c.used, pace: c.pace))
                        case .missing:
                            return .missing
                        }
                    }
                    concentric = ConcentricRing(outer: toArc(outer), inner: toArc(inner), dimmed: stale)
                }
            }
            var entries: [MenuEntry] = [.header("Claude")]
            // Say up front when the numbers below are old, before any of them.
            let freshness = FreshnessPresentation.entries(
                snapshot: snapshot, poll: pollStatus, numbersShown: true, now: now
            )
            if !freshness.isEmpty {
                entries.append(contentsOf: freshness)
                entries.append(.separator)
            }
            entries.append(contentsOf: view.entries)
            entries.append(contentsOf: collectorWarningEntries(collectorState))
            let dualPart: String
            if let concentric {
                dualPart = "Claude \(concentricDualSummary(concentric))" + (stale ? " (갱신 멈춤)" : "")
            } else if let ring {
                dualPart = "Claude \(ring.window.label) \(percent(ring.used))" + (stale ? " (갱신 멈춤)" : "")
            } else {
                dualPart = "Claude 확인 불가"
            }
            return BuiltClaudeBlock(
                entries: entries,
                ring: ring,
                concentric: concentric,
                singleToolTip: view.toolTip + (stale ? " · 갱신 멈춤" : ""),
                dualToolTipPart: dualPart
            )
        case .claudeUnavailable(let reason):
            var entries = claudeUnavailableEntries(reason: reason)
            let freshness = FreshnessPresentation.entries(
                snapshot: snapshot, poll: pollStatus, numbersShown: false, now: now
            )
            if !freshness.isEmpty {
                entries.insert(contentsOf: freshness + [MenuEntry.separator], at: 1)
            }
            return BuiltClaudeBlock(
                entries: entries,
                ring: nil,
                concentric: nil,
                singleToolTip: ClaudeUsageUnavailablePresentation.toolTip,
                dualToolTipPart: "Claude 확인 불가"
            )
        default:
            return BuiltClaudeBlock(
                entries: claudeUnavailableEntries(reason: .missingSnapshot),
                ring: nil,
                concentric: nil,
                singleToolTip: ClaudeUsageUnavailablePresentation.toolTip,
                dualToolTipPart: "Claude 확인 불가"
            )
        }
    }

    private struct BuiltGeminiBlock {
        let entries: [MenuEntry]
        let ring: ProviderRing?
        let concentric: ConcentricRing?
        let singleToolTip: String
        let dualToolTipPart: String
    }

    private static func buildGeminiBlock(
        decision: GeminiUsageDecision,
        snapshot: GeminiSnapshot?,
        collectorState: GeminiCollectorState?,
        pollStatus: ClaudePollStatus,
        ringSetting: GeminiRingSetting,
        includeLegend: Bool,
        now: Date
    ) -> BuiltGeminiBlock {
        switch decision {
        case .gemini:
            let stale = SnapshotFreshness.of(capturedAt: snapshot?.capturedAt, at: now).isStale
            let choice = GeminiRingChoice.choose(ringSetting, in: snapshot, at: now)
            let view = GeminiUsageView(
                snapshot: snapshot, polled: true, now: now, ring: choice, includeLegend: includeLegend
            )
            var ring: ProviderRing?
            var concentric: ConcentricRing?
            if let choice {
                switch choice.display {
                case .single(let c):
                    ring = ProviderRing(label: c.label, used: c.used, pace: c.pace, dimmed: stale)
                case .concentric(let outer, let inner):
                    func toArc(_ layer: ConcentricLayer<GeminiRingCandidate>) -> ConcentricLayer<RingArc> {
                        switch layer {
                        case .value(let c):
                            return .value(RingArc(label: c.label, used: c.used, pace: c.pace))
                        case .missing:
                            return .missing
                        }
                    }
                    concentric = ConcentricRing(outer: toArc(outer), inner: toArc(inner), dimmed: stale)
                }
            }
            var entries: [MenuEntry] = [.header("Gemini")]
            let freshness = FreshnessPresentation.entries(
                capturedAt: snapshot?.capturedAt, poll: pollStatus, numbersShown: true, now: now
            )
            if !freshness.isEmpty {
                entries.append(contentsOf: freshness)
                entries.append(.separator)
            }
            entries.append(contentsOf: view.entries)
            entries.append(contentsOf: geminiCollectorWarningEntries(collectorState))
            let dualPart: String
            if let concentric {
                dualPart = "Gemini \(concentricDualSummary(concentric))" + (stale ? " (갱신 멈춤)" : "")
            } else if let ring {
                dualPart = "Gemini \(ring.label) \(percent(ring.used))" + (stale ? " (갱신 멈춤)" : "")
            } else {
                dualPart = "Gemini 확인 불가"
            }
            return BuiltGeminiBlock(
                entries: entries,
                ring: ring,
                concentric: concentric,
                singleToolTip: view.toolTip + (stale ? " · 갱신 멈춤" : ""),
                dualToolTipPart: dualPart
            )

        case .unavailable(let reason):
            var entries = geminiUnavailableEntries(reason: reason)
            let freshness = FreshnessPresentation.entries(
                capturedAt: snapshot?.capturedAt, poll: pollStatus, numbersShown: false, now: now
            )
            if !freshness.isEmpty {
                entries.insert(contentsOf: freshness + [MenuEntry.separator], at: 1)
            }
            return BuiltGeminiBlock(
                entries: entries,
                ring: nil,
                concentric: nil,
                singleToolTip: GeminiUsageUnavailablePresentation.toolTip,
                dualToolTipPart: "Gemini 확인 불가"
            )
        }
    }

    private static func concentricDualSummary(_ concentric: ConcentricRing) -> String {
        let outer = concentric.outer.candidate.map { "\($0.label) \(percent($0.used))" } ?? "?"
        let inner = concentric.inner.candidate.map { "\($0.label) \(percent($0.used))" } ?? "?"
        return "\(outer) / \(inner)"
    }

    private static func isWithinADay(_ snapshot: Snapshot?, now: Date) -> Bool {
        guard let captured = snapshot?.capturedAt else { return false }
        return now.timeIntervalSince1970 - captured <= 24 * 3600
    }

    /// A displayed percentage plus a broken collector means the number is real
    /// but frozen — say so instead of letting it read as current.
    private static func collectorWarningEntries(_ state: ClaudeCollectorState?) -> [MenuEntry] {
        guard let status = state?.parsedStatus, status.blocksCollection else { return [] }
        var entries: [MenuEntry] = [.separator, .header("⚠ 수집 중단")]
        entries.append(.line(status.menuDescription))
        if let detail = state?.detail, !detail.isEmpty {
            entries.append(.line(detail))
        }
        return entries
    }

    private static func geminiCollectorWarningEntries(_ state: GeminiCollectorState?) -> [MenuEntry] {
        guard let status = state?.parsedStatus, status.blocksCollection else { return [] }
        var entries: [MenuEntry] = [.separator, .header("⚠ 수집 중단")]
        entries.append(.line(status.menuDescription))
        if let detail = state?.detail, !detail.isEmpty {
            entries.append(.line(detail))
        }
        return entries
    }

    private static func claudeUnavailableEntries(
        reason: ClaudeUsageUnavailableReason
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .header("Claude"),
            .line("사용량: 공식 조회값 없음"),
            .line("한도를 추정하거나 화면에서 긁어오지 않음")
        ]

        switch reason {
        case .missingSnapshot:
            entries.append(.line("스냅샷 없음 · 아직 한 번도 수집되지 않음"))
        case .staleSnapshot:
            entries.append(.line("마지막 수집이 24시간을 넘어 표시에서 제외"))
        case .noUsableWindow:
            entries.append(.line("지금 쓸 수 있는 한도 값 없음 — 리셋이 지났거나 조회값에 퍼센트가 없음"))
        case .collectorBlocked(let status):
            entries.append(.line(status.menuDescription))
        }
        return entries
    }

    private static func geminiUnavailableEntries(
        reason: GeminiUsageUnavailableReason
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .header("Gemini"),
            .line("사용량: 공식 조회값 없음"),
            .line("한도를 추정하거나 화면에서 긁어오지 않음")
        ]

        switch reason {
        case .missingSnapshot:
            entries.append(.line("스냅샷 없음 · 아직 한 번도 수집되지 않음"))
        case .staleSnapshot:
            entries.append(.line("마지막 수집이 24시간을 넘어 표시에서 제외"))
        case .noUsableWindow:
            entries.append(.line("지금 쓸 수 있는 한도 값 없음 — 리셋이 지났거나 조회값에 유효한 잔여율이 없음"))
        case .collectorBlocked(let status):
            entries.append(.line(status.menuDescription))
        }
        return entries
    }

    private static func grokUnavailableEntries(
        reason: PrimaryUsageUnavailableReason
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .header("Grok"),
            .line("사용량: 공식 기계판독 불가"),
            .line("주간 한도를 추정하거나 화면에서 긁어오지 않음")
        ]

        switch reason {
        case .providerTransition:
            entries.append(.line("Codex 스냅샷은 공급자 전환으로 기본 링에서 제외"))
        case .missingCodexSnapshot:
            entries.append(.line("Codex 스냅샷 없음 · 기본 링에서 제외"))
        case .staleCodexSnapshot:
            entries.append(.line("Codex 스냅샷이 10분을 넘어 기본 링에서 제외"))
        case .invalidCodexEntitlement:
            entries.append(.line("Codex 사용 권한을 확인할 수 없어 기본 링에서 제외"))
        }
        return entries
    }
}

// MARK: - Plain text

extension MenuComposition {
    /// The menu as text, for `Cadence menu-preview`: headers and lines as
    /// they are, bars as ten cells, separators as "—", then the ring and the
    /// tooltip.
    var previewText: String {
        var lines = entries.map { entry -> String in
            switch entry {
            case .header(let text), .line(let text): return text
            case .separator: return "—"
            case .bar(let used, _, let text): return "[\(MenuComposition.cells(used))] \(text)"
            }
        }
        if !ringOptions.isEmpty && !geminiRingOptions.isEmpty {
            lines.append("—")
            let claudeItems = ringOptions.map { ($0.isSelected ? "✓" : "") + $0.title }
            let geminiItems = geminiRingOptions.map { ($0.isSelected ? "✓" : "") + $0.title }
            lines.append("메뉴바 링 (Claude) ▸ " + claudeItems.joined(separator: " | "))
            lines.append("메뉴바 링 (Gemini) ▸ " + geminiItems.joined(separator: " | "))
        } else if !ringOptions.isEmpty {
            lines.append("—")
            let items = ringOptions.map { ($0.isSelected ? "✓" : "") + $0.title }
            lines.append("메뉴바 링 ▸ " + items.joined(separator: " | "))
        } else if !geminiRingOptions.isEmpty {
            lines.append("—")
            let items = geminiRingOptions.map { ($0.isSelected ? "✓" : "") + $0.title }
            lines.append("메뉴바 링 ▸ " + items.joined(separator: " | "))
        }
        lines.append("ring: " + ringText)
        lines.append("tooltip: " + toolTip)
        return lines.joined(separator: "\n")
    }

    private var ringText: String {
        switch image {
        case .claudeRing(let ring):
            return "\(ring.window.label) \(MenuComposition.percent(ring.used))"
        case .claudeConcentric(let ring):
            return MenuComposition.concentricText(ring)
        case .geminiRing(let ring):
            return "Gemini \(ring.label) \(MenuComposition.percent(ring.used))"
        case .geminiConcentric(let ring):
            return "Gemini \(MenuComposition.concentricText(ring))"
        case .dualRings(let claude, let gemini):
            return "Claude \(MenuComposition.slotText(claude)) | Gemini \(MenuComposition.slotText(gemini))"
        case .codexRing(let used):
            return "Codex \(MenuComposition.percent(used))"
        case .unavailable:
            return "?"
        }
    }

    private static func slotText(_ slot: DualRingSlot) -> String {
        switch slot {
        case .ring(let ring): return "\(ring.label) \(percent(ring.used))"
        case .concentric(let ring): return concentricText(ring)
        case .unavailable: return "?"
        }
    }

    private static func concentricText(_ ring: ConcentricRing) -> String {
        let outer = ring.outer.candidate.map { "\($0.label) \(percent($0.used))" } ?? "?"
        let inner = ring.inner.candidate.map { "\($0.label) \(percent($0.used))" } ?? "?"
        return "겉 \(outer) / 안 \(inner)"
    }

    private static func percent(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1e6 else { return "?" }
        return "\(Int(value.rounded()))%"
    }

    /// `used` (0...1) as ten cells, like the dropdown's bar.
    private static func cells(_ used: Double) -> String {
        let filled = used.isFinite ? Int(min(max((used * 10).rounded(), 0), 10)) : 0
        return String(repeating: "■", count: filled) + String(repeating: "□", count: 10 - filled)
    }
}
