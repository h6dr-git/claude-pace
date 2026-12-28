import AppKit
import SwiftUI

// MARK: - View Model

final class PopoverViewModel: ObservableObject {
    @Published var document: PopoverDocument
    @Published var isPolling: Bool
    @Published var ringOptions: [RingOption]
    @Published var geminiRingOptions: [GeminiRingOption]
    @Published var showRingSettings: Bool
    @Published var hoveredID: String?
    @Published var updateState: CadenceUpdateState
    @Published var installedCommit: String
    @Published var dismissedUpdateCommit: String?

    let onChooseRing: (RingSetting) -> Void
    let onChooseGeminiRing: (GeminiRingSetting) -> Void
    let onRefresh: () -> Void
    let onCheckUpdate: () -> Void
    let onInstallUpdate: () -> Void
    let onQuit: () -> Void

    init(
        composition: MenuComposition,
        isPolling: Bool,
        showRingSettings: Bool = false,
        updateState: CadenceUpdateState = .idle,
        installedCommit: String = "",
        onChooseRing: @escaping (RingSetting) -> Void,
        onChooseGeminiRing: @escaping (GeminiRingSetting) -> Void,
        onRefresh: @escaping () -> Void,
        onCheckUpdate: @escaping () -> Void = {},
        onInstallUpdate: @escaping () -> Void = {},
        onQuit: @escaping () -> Void
    ) {
        self.document = PopoverDocument(composition: composition)
        self.isPolling = isPolling
        self.ringOptions = composition.ringOptions
        self.geminiRingOptions = composition.geminiRingOptions
        self.showRingSettings = showRingSettings
        self.hoveredID = nil
        self.updateState = updateState
        self.installedCommit = installedCommit
        self.dismissedUpdateCommit = nil
        self.onChooseRing = onChooseRing
        self.onChooseGeminiRing = onChooseGeminiRing
        self.onRefresh = onRefresh
        self.onCheckUpdate = onCheckUpdate
        self.onInstallUpdate = onInstallUpdate
        self.onQuit = onQuit
    }

    func update(
        composition: MenuComposition,
        isPolling: Bool,
        updateState: CadenceUpdateState? = nil,
        installedCommit: String? = nil
    ) {
        self.document = PopoverDocument(composition: composition)
        self.isPolling = isPolling
        self.ringOptions = composition.ringOptions
        self.geminiRingOptions = composition.geminiRingOptions
        if let updateState {
            if case .available(_, _, let remote, _) = updateState, dismissedUpdateCommit != remote {
                dismissedUpdateCommit = nil
            }
            self.updateState = updateState
        }
        if let installedCommit {
            self.installedCommit = installedCommit
        }
    }

    var shouldShowUpdateBanner: Bool {
        switch updateState {
        case .updating, .failed:
            return true
        case .available(_, _, let remote, _):
            return dismissedUpdateCommit != remote
        case .idle, .checking, .upToDate:
            return false
        }
    }

    func dismissUpdateBanner() {
        if case .available(_, _, let remote, _) = updateState {
            dismissedUpdateCommit = remote
        }
    }

    func setHover(_ id: String, active: Bool) {
        if active {
            hoveredID = id
        } else if hoveredID == id {
            hoveredID = nil
        }
    }

    var hasRingSettings: Bool {
        !ringOptions.isEmpty || !geminiRingOptions.isEmpty
    }
}

// MARK: - Structured Popover Document (derived purely from MenuComposition)

enum PopoverProviderBrand: Equatable {
    case claude
    case gemini
    case codex
    case grok
    case neutral

    var outerColorLight: Color {
        switch self {
        case .claude: return Color(red: 0.80, green: 0.40, blue: 0.25) // #CC6640
        case .gemini: return Color(red: 0.24, green: 0.47, blue: 0.88) // #3D78E0
        case .codex, .grok, .neutral: return Color(white: 0.26)
        }
    }

    var outerColorDark: Color {
        switch self {
        case .claude: return Color(red: 0.89, green: 0.51, blue: 0.36) // #E3825C
        case .gemini: return Color(red: 0.44, green: 0.65, blue: 1.00) // #70A6FF
        case .codex, .grok, .neutral: return Color(white: 0.78)
        }
    }

    var innerColorLight: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.56, blue: 0.24) // slightly deeper amber for light readability
        case .gemini: return Color(red: 0.14, green: 0.60, blue: 0.74) // crisp sky cyan
        case .codex, .grok, .neutral: return Color(white: 0.42)
        }
    }

    var innerColorDark: Color {
        switch self {
        case .claude: return Color(red: 0.95, green: 0.71, blue: 0.43) // #F2B46E
        case .gemini: return Color(red: 0.36, green: 0.82, blue: 0.93) // #5CD0EE
        case .codex, .grok, .neutral: return Color(white: 0.62)
        }
    }

    func outerColor(dark: Bool) -> Color { dark ? outerColorDark : outerColorLight }
    func innerColor(dark: Bool) -> Color { dark ? innerColorDark : innerColorLight }
}

enum PopoverRingRole: Equatable {
    case outer
    case inner
    case single

    var badgeTitle: String {
        switch self {
        case .outer: return "겉 링"
        case .inner: return "안 링"
        case .single: return "링"
        }
    }
}

enum PopoverVerdict: Equatable {
    case under(String)
    case onPace(String)
    case over(String)

    var label: String {
        switch self {
        case .under(let s), .onPace(let s), .over(let s): return s
        }
    }

    func foreground(dark: Bool) -> Color {
        switch self {
        case .under:
            return dark ? Color(red: 0.38, green: 0.84, blue: 0.70) : Color(red: 0.08, green: 0.54, blue: 0.40)
        case .onPace:
            return dark ? Color(red: 0.46, green: 0.82, blue: 0.98) : Color(red: 0.12, green: 0.48, blue: 0.74)
        case .over:
            return dark ? Color(red: 1.00, green: 0.50, blue: 0.44) : Color(red: 0.82, green: 0.24, blue: 0.18)
        }
    }

    func background(dark: Bool) -> Color {
        foreground(dark: dark).opacity(dark ? 0.17 : 0.11)
    }
}

enum PopoverAlertTone: Equatable {
    case info
    case warning
    case error

    var symbol: String {
        switch self {
        case .info: return "arrow.triangle.2.circlepath"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    func tint(dark: Bool) -> Color {
        switch self {
        case .info:
            return dark ? Color(red: 0.45, green: 0.72, blue: 1.0) : Color(red: 0.18, green: 0.46, blue: 0.85)
        case .warning:
            return dark ? Color(red: 0.98, green: 0.74, blue: 0.30) : Color(red: 0.78, green: 0.48, blue: 0.04)
        case .error:
            return dark ? Color(red: 1.00, green: 0.48, blue: 0.44) : Color(red: 0.80, green: 0.22, blue: 0.18)
        }
    }
}

struct PopoverAlert: Equatable, Identifiable {
    let id: String
    let tone: PopoverAlertTone
    let title: String
    let lines: [String]
}

struct PopoverMetric: Equatable, Identifiable {
    let id: String
    let title: String
    let role: PopoverRingRole?
    let used: Double?
    let pace: Double?
    let percentText: String?
    let projectedText: String?
    let verdict: PopoverVerdict?
    let barStatusText: String?
    let detailLines: [String]
}

struct PopoverProviderCard: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let brand: PopoverProviderBrand
    let updatedText: String?
    let isStale: Bool
    let alerts: [PopoverAlert]
    let metrics: [PopoverMetric]
    let noticeLines: [String]
    let footnotes: [String]
}

struct PopoverHistoryCard: Equatable {
    let totalText: String
    let breakdownText: String?
    let lastRecordText: String?
}

struct PopoverDocument: Equatable {
    let providers: [PopoverProviderCard]
    let showPaceLegend: Bool
    let history: PopoverHistoryCard?

    init(composition: MenuComposition) {
        var providers: [PopoverProviderCard] = []
        var showPaceLegend = false
        var history: PopoverHistoryCard?

        // Split top-level blocks by provider/history headers.
        struct RawBlock {
            let header: String
            var entries: [MenuEntry]
        }

        var blocks: [RawBlock] = []
        for entry in composition.entries {
            if case .header(let title) = entry, PopoverDocument.isTopLevelHeader(title) {
                blocks.append(RawBlock(header: title, entries: []))
            } else if !blocks.isEmpty {
                blocks[blocks.count - 1].entries.append(entry)
            }
        }

        for (index, block) in blocks.enumerated() {
            if block.header == "기록" {
                history = PopoverDocument.parseHistory(block.entries)
                continue
            }
            let (card, hadLegend) = PopoverDocument.parseProviderCard(
                id: "\(index)-\(block.header)",
                header: block.header,
                entries: block.entries
            )
            if hadLegend { showPaceLegend = true }
            providers.append(card)
        }

        self.providers = providers
        self.showPaceLegend = showPaceLegend
        self.history = history
    }

    private static func isTopLevelHeader(_ title: String) -> Bool {
        title == "Claude"
            || title == "Claude · 전환 보조"
            || title == "Gemini"
            || title == "Grok"
            || title == "기록"
            || title == "Codex"
            || title.hasPrefix("Codex · ")
    }

    private static func brand(for header: String) -> (PopoverProviderBrand, String, String?) {
        if header == "Claude" { return (.claude, "Claude", nil) }
        if header == "Claude · 전환 보조" { return (.claude, "Claude", "전환 보조") }
        if header == "Gemini" { return (.gemini, "Gemini", nil) }
        if header == "Grok" { return (.grok, "Grok", nil) }
        if header == "Codex" { return (.codex, "Codex", nil) }
        if header.hasPrefix("Codex · ") {
            let plan = String(header.dropFirst("Codex · ".count))
            return (.codex, "Codex", plan)
        }
        return (.neutral, header, nil)
    }

    private static func parseProviderCard(
        id: String,
        header: String,
        entries: [MenuEntry]
    ) -> (PopoverProviderCard, Bool) {
        let (brand, displayTitle, subtitle) = Self.brand(for: header)

        // Split entries inside a provider block by `.separator`.
        var segments: [[MenuEntry]] = []
        var current: [MenuEntry] = []
        for entry in entries {
            if entry == .separator {
                if !current.isEmpty {
                    segments.append(current)
                    current = []
                }
            } else {
                current.append(entry)
            }
        }
        if !current.isEmpty { segments.append(current) }

        var alerts: [PopoverAlert] = []
        var metrics: [PopoverMetric] = []
        var noticeLines: [String] = []
        var footnotes: [String] = []
        var updatedText: String?
        var isStale = false
        var hadLegend = false

        for (segIdx, segment) in segments.enumerated() {
            if case .header(let segHeader) = segment.first {
                let body = Array(segment.dropFirst())
                if let tone = alertTone(for: segHeader) {
                    if segHeader.contains("갱신 멈춤") || segHeader.contains("조회가 멈춤") {
                        isStale = true
                    }
                    let cleanTitle = stripLeadingSymbol(segHeader)
                    let lines = body.compactMap { entry -> String? in
                        if case .line(let s) = entry { return s }
                        return nil
                    }
                    alerts.append(PopoverAlert(id: "\(id)-alert-\(segIdx)", tone: tone, title: cleanTitle, lines: lines))
                } else {
                    let metric = parseMetric(id: "\(id)-metric-\(segIdx)", header: segHeader, body: body)
                    metrics.append(metric)
                }
            } else {
                // Headerless segment: legend, footer, account notes, or unavailable notice.
                for entry in segment {
                    guard case .line(let text) = entry else { continue }
                    if text.hasPrefix("│ 세로선 = 지금 페이스") {
                        hadLegend = true
                    } else if isUpdatedTimestampLine(text) {
                        updatedText = text
                    } else if text.hasPrefix("5시간 한도 없는 계정")
                                || text.hasPrefix("링:")
                                || text.hasPrefix("마지막 값 ") {
                        footnotes.append(text)
                    } else {
                        noticeLines.append(text)
                    }
                }
            }
        }

        let card = PopoverProviderCard(
            id: id,
            title: displayTitle,
            subtitle: subtitle,
            brand: brand,
            updatedText: updatedText,
            isStale: isStale,
            alerts: alerts,
            metrics: metrics,
            noticeLines: noticeLines,
            footnotes: footnotes
        )
        return (card, hadLegend)
    }

    private static func alertTone(for header: String) -> PopoverAlertTone? {
        if header.hasPrefix("↻ ") { return .info }
        if header.hasPrefix("⚠ 수집 중단") || header.hasPrefix("⚠ 조회가 멈춤") { return .error }
        if header.hasPrefix("⚠ ") { return .warning }
        return nil
    }

    private static func stripLeadingSymbol(_ text: String) -> String {
        for prefix in ["⚠ ", "↻ "] where text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count))
        }
        return text
    }

    private static func isUpdatedTimestampLine(_ text: String) -> Bool {
        text.contains("전 갱신")
    }

    private static func parseMetric(id: String, header: String, body: [MenuEntry]) -> PopoverMetric {
        var title = header
        var role: PopoverRingRole?
        if title.hasSuffix(" · 겉 링") {
            title = String(title.dropLast(" · 겉 링".count))
            role = .outer
        } else if title.hasSuffix(" · 안 링") {
            title = String(title.dropLast(" · 안 링".count))
            role = .inner
        } else if title.hasSuffix(" · 링") {
            title = String(title.dropLast(" · 링".count))
            role = .single
        }

        var used: Double?
        var pace: Double?
        var percentText: String?
        var projectedText: String?
        var verdict: PopoverVerdict?
        var barStatusText: String?
        var detailLines: [String] = []

        for entry in body {
            switch entry {
            case .bar(let u, let p, let text):
                used = u
                pace = p
                let parsed = parseBarText(text)
                percentText = parsed.percent
                projectedText = parsed.projected
                verdict = parsed.verdict
                barStatusText = parsed.status
            case .line(let s):
                detailLines.append(s)
            case .header(let s):
                detailLines.append(s)
            case .separator:
                break
            }
        }

        return PopoverMetric(
            id: id,
            title: title,
            role: role,
            used: used,
            pace: pace,
            percentText: percentText,
            projectedText: projectedText,
            verdict: verdict,
            barStatusText: barStatusText,
            detailLines: detailLines
        )
    }

    private static func parseBarText(
        _ text: String
    ) -> (percent: String?, projected: String?, verdict: PopoverVerdict?, status: String?) {
        var remaining = text.trimmingCharacters(in: .whitespaces)
        var verdict: PopoverVerdict?

        if let arrow = remaining.range(of: "→") {
            let verdictWord = remaining[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            remaining = remaining[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            if verdictWord.contains("더 써도 됨") {
                verdict = .under(verdictWord)
            } else if verdictWord.contains("딱 맞음") {
                verdict = .onPace(verdictWord)
            } else if verdictWord.contains("아껴 써") {
                verdict = .over(verdictWord)
            } else if !verdictWord.isEmpty {
                verdict = .onPace(verdictWord)
            }
        }

        let parts = remaining
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var percent: String?
        var projected: String?
        var status: String?

        for part in parts {
            if part.hasPrefix("사용 ") {
                percent = String(part.dropFirst("사용 ".count))
            } else if part.hasPrefix("예상 ") {
                projected = part
            } else {
                status = status.map { "\($0) · \(part)" } ?? part
            }
        }
        return (percent, projected, verdict, status)
    }

    private static func parseHistory(_ entries: [MenuEntry]) -> PopoverHistoryCard? {
        let lines = entries.compactMap { entry -> String? in
            if case .line(let s) = entry { return s }
            return nil
        }
        guard !lines.isEmpty else { return nil }
        let summaryParts = lines[0].components(separatedBy: " · ")
        let totalRaw = summaryParts.first ?? lines[0]
        let totalFormatted = formatGroupedIntegers(in: totalRaw)
        let breakdownRaw = summaryParts.dropFirst().joined(separator: " · ")
        let breakdownFormatted = breakdownRaw.isEmpty ? nil : formatGroupedIntegers(in: breakdownRaw)
        let lastRaw = lines.count > 1 ? lines[1] : nil
        let lastClean = lastRaw.map {
            $0.hasPrefix("마지막 기록 ") ? String($0.dropFirst("마지막 기록 ".count)) : $0
        }
        return PopoverHistoryCard(
            totalText: totalFormatted,
            breakdownText: breakdownFormatted,
            lastRecordText: lastClean
        )
    }

    private static func formatGroupedIntegers(in text: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        let pattern = try? NSRegularExpression(pattern: "\\d{4,}")
        let ns = text as NSString
        guard let matches = pattern?.matches(in: text, range: NSRange(location: 0, length: ns.length)),
              !matches.isEmpty else {
            return text
        }
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result),
                  let number = Int(result[range]),
                  let formatted = formatter.string(from: NSNumber(value: number)) else { continue }
            result.replaceSubrange(range, with: formatted)
        }
        return result
    }
}

// MARK: - SwiftUI Popover Root View

struct PopoverRootView: View {
    @ObservedObject var viewModel: PopoverViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    static let popoverWidth: CGFloat = 368

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.showRingSettings && viewModel.hasRingSettings {
                RingSettingsScreen(viewModel: viewModel, isDark: isDark)
                    .padding(.horizontal, 12)
                    .padding(.top, 11)
                    .padding(.bottom, 10)
            } else {
                VStack(spacing: 10) {
                    ForEach(viewModel.document.providers) { card in
                        ProviderCardView(card: card, isDark: isDark)
                    }

                    if viewModel.document.showPaceLegend {
                        PaceLegendView(isDark: isDark)
                    }

                    if let history = viewModel.document.history {
                        HistoryCardView(history: history, isDark: isDark)
                    }

                    if viewModel.shouldShowUpdateBanner {
                        CadenceUpdateBannerView(viewModel: viewModel, isDark: isDark)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }

            Divider()
                .opacity(isDark ? 0.25 : 0.45)

            PopoverFooterBar(
                viewModel: viewModel,
                isDark: isDark
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(width: Self.popoverWidth)
        .fixedSize(horizontal: true, vertical: true)
    }
}

// MARK: - Provider Card

private struct ProviderCardView: View {
    let card: PopoverProviderCard
    let isDark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Card header: Brand badge + Name + Updated pill
            HStack(spacing: 7) {
                ProviderEmblem(brand: card.brand, isDark: isDark)

                HStack(spacing: 5) {
                    Text(card.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    if let subtitle = card.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(isDark ? 0.10 : 0.06))
                            )
                    }
                }

                Spacer(minLength: 6)

                if let updated = card.updatedText {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(
                                card.isStale
                                    ? Color.orange
                                    : Color(red: 0.20, green: 0.76, blue: 0.46)
                            )
                            .frame(width: 5.5, height: 5.5)
                        Text(updated)
                            .font(.system(size: 10.5, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            // Alerts (freshness warnings / collector blocks)
            if !card.alerts.isEmpty {
                VStack(spacing: 6) {
                    ForEach(card.alerts) { alert in
                        AlertBannerView(alert: alert, isDark: isDark)
                    }
                }
            }

            // Unavailable / general notices
            if !card.noticeLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(card.noticeLines.enumerated()), id: \.offset) { idx, line in
                        Text(line)
                            .font(.system(size: idx == 0 ? 12 : 11, weight: idx == 0 ? .medium : .regular))
                            .foregroundStyle(idx == 0 ? .primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isDark ? 0.05 : 0.035))
                )
            }

            // Usage window metrics
            if !card.metrics.isEmpty {
                VStack(spacing: 11) {
                    ForEach(Array(card.metrics.enumerated()), id: \.element.id) { idx, metric in
                        if idx > 0 {
                            Divider().opacity(isDark ? 0.18 : 0.35)
                        }
                        MetricRowView(metric: metric, brand: card.brand, isDark: isDark)
                    }
                }
            }

            // Footnotes (no-5h account note, ring fallback notice, secondary note)
            if !card.footnotes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Divider().opacity(isDark ? 0.16 : 0.30)
                    ForEach(Array(card.footnotes.enumerated()), id: \.offset) { _, note in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: note.hasPrefix("링:") ? "info.circle" : "checkmark.seal")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                            Text(note)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(CardSurface(isDark: isDark))
    }
}

// MARK: - Provider Emblem (mini concentric accent mark)

private struct ProviderEmblem: View {
    let brand: PopoverProviderBrand
    let isDark: Bool

    var body: some View {
        switch brand {
        case .claude, .gemini:
            ZStack {
                Circle()
                    .stroke(brand.outerColor(dark: isDark), lineWidth: 2.1)
                    .frame(width: 13.5, height: 13.5)
                Circle()
                    .stroke(brand.innerColor(dark: isDark), lineWidth: 1.8)
                    .frame(width: 6.5, height: 6.5)
            }
            .frame(width: 16, height: 16)
        case .codex:
            Image(systemName: "terminal.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        case .grok, .neutral:
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
        }
    }
}

// MARK: - Metric Row

private struct MetricRowView: View {
    let metric: PopoverMetric
    let brand: PopoverProviderBrand
    let isDark: Bool

    private var accentColor: Color {
        if metric.role == .inner {
            return brand.innerColor(dark: isDark)
        }
        return brand.outerColor(dark: isDark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top row: Title + Role pill | Projected + Verdict pill + Percentage
            HStack(alignment: .center, spacing: 5) {
                Text(metric.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let role = metric.role {
                    Text(role.badgeTitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(accentColor.opacity(isDark ? 0.20 : 0.13))
                        )
                        .fixedSize()
                }

                Spacer(minLength: 4)

                if let projected = metric.projectedText {
                    Text(projected)
                        .font(.system(size: 10.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }

                if let verdict = metric.verdict {
                    Text(verdict.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(verdict.foreground(dark: isDark))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(verdict.background(dark: isDark))
                        )
                        .fixedSize()
                }

                if let pct = metric.percentText {
                    Text(pct)
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
            }

            // Progress bar with pace tick (when usable)
            if let used = metric.used {
                PaceGaugeBar(
                    used: used,
                    pace: metric.pace,
                    accent: accentColor,
                    isDark: isDark
                )
            }

            // Secondary metadata: status, reset, planning rate
            if metric.barStatusText != nil || !metric.detailLines.isEmpty {
                VStack(alignment: .leading, spacing: 2.5) {
                    if let status = metric.barStatusText {
                        Text(status)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    ForEach(Array(metric.detailLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - Full-Width Progress Bar with Pace Tick

private struct PaceGaugeBar: View {
    let used: Double
    let pace: Double?
    let accent: Color
    let isDark: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let barH: CGFloat = 7.5
            let clampedUsed = max(0, min(1, used))
            let fillW = clampedUsed > 0 ? max(barH, w * CGFloat(clampedUsed)) : 0

            ZStack(alignment: .leading) {
                // Track
                Capsule()
                    .fill(Color.primary.opacity(isDark ? 0.11 : 0.085))
                    .frame(height: barH)

                // Fill
                if fillW > 0 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.84), accent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: min(w, fillW), height: barH)
                }

                // Pace tick (extends cleanly above and below with subtle contrast halo)
                if let pace, pace.isFinite, pace >= 0, pace <= 1 {
                    let x = max(1.5, min(w - 1.5, w * CGFloat(pace)))
                    ZStack {
                        Capsule()
                            .fill(isDark ? Color.black.opacity(0.55) : Color.white.opacity(0.75))
                            .frame(width: 3.6, height: barH + 5.5)
                        Capsule()
                            .fill(isDark ? Color.white.opacity(0.92) : Color(white: 0.14).opacity(0.88))
                            .frame(width: 1.8, height: barH + 4)
                    }
                    .position(x: x, y: geo.size.height / 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 13)
    }
}

// MARK: - Alert Banner

private struct AlertBannerView: View {
    let alert: PopoverAlert
    let isDark: Bool

    var body: some View {
        let tint = alert.tone.tint(dark: isDark)
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: alert.tone.symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
                ForEach(Array(alert.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(isDark ? 0.13 : 0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(tint.opacity(isDark ? 0.25 : 0.20), lineWidth: 0.5)
                )
        )
    }
}

// MARK: - Compact Pace Legend & History Strip

private struct PaceLegendView: View {
    let isDark: Bool

    var body: some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(isDark ? Color.white.opacity(0.70) : Color(white: 0.22).opacity(0.70))
                .frame(width: 1.8, height: 9)
            Text("세로선 = 현재 경과 페이스 (여기까지면 리셋에 딱 맞음)")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
    }
}

private struct HistoryCardView: View {
    let history: PopoverHistoryCard
    let isDark: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text("기록")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("·")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(history.totalText)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                if let breakdown = history.breakdownText {
                    Text(breakdown)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            if let last = history.lastRecordText {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("마지막")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                    Text(last)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(CardSurface(isDark: isDark))
    }
}

// MARK: - Control-Center Style Ring Settings Screen

private struct RingSettingsScreen: View {
    @ObservedObject var viewModel: PopoverViewModel
    let isDark: Bool

    private var claudeOptions: [RingOption] { viewModel.ringOptions }
    private var geminiOptions: [GeminiRingOption] { viewModel.geminiRingOptions }
    private var dual: Bool { !claudeOptions.isEmpty && !geminiOptions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Navigation header
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewModel.showRingSettings = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("돌아가기")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(viewModel.hoveredID == "ring-back"
                                ? Color.primary.opacity(isDark ? 0.09 : 0.06)
                                : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { viewModel.setHover("ring-back", active: $0) }

                Spacer()

                Text("메뉴바 링 설정")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                // Balance back button width so title stays centered
                Color.clear.frame(width: 60, height: 1)
            }

            if !claudeOptions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ProviderEmblem(brand: .claude, isDark: isDark)
                        Text(dual ? "Claude · 왼쪽 링" : "Claude")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                    ForEach(Array(claudeOptions.enumerated()), id: \.offset) { idx, option in
                        let rowID = "claude-opt-\(idx)"
                        RingOptionRow(
                            title: option.title,
                            isSelected: option.isSelected,
                            isEnabled: option.isEnabled,
                            isHovered: viewModel.hoveredID == rowID,
                            accent: PopoverProviderBrand.claude.outerColor(dark: isDark),
                            isDark: isDark,
                            onHover: { viewModel.setHover(rowID, active: $0) }
                        ) {
                            viewModel.onChooseRing(option.setting)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(CardSurface(isDark: isDark))
            }

            if !geminiOptions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ProviderEmblem(brand: .gemini, isDark: isDark)
                        Text(dual ? "Gemini · 오른쪽 링" : "Gemini")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                    ForEach(Array(geminiOptions.enumerated()), id: \.offset) { idx, option in
                        let rowID = "gemini-opt-\(idx)"
                        RingOptionRow(
                            title: option.title,
                            isSelected: option.isSelected,
                            isEnabled: option.isEnabled,
                            isHovered: viewModel.hoveredID == rowID,
                            accent: PopoverProviderBrand.gemini.outerColor(dark: isDark),
                            isDark: isDark,
                            onHover: { viewModel.setHover(rowID, active: $0) }
                        ) {
                            viewModel.onChooseGeminiRing(option.setting)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(CardSurface(isDark: isDark))
            }

            // App Update Card inside Settings
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("앱 업데이트")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        if !viewModel.installedCommit.isEmpty {
                            Text(viewModel.installedCommit)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(updateSettingsSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                if case .available(_, _, _, let blocked) = viewModel.updateState, blocked == nil {
                    Button("업데이트") {
                        viewModel.onInstallUpdate()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .buttonStyle(.plain)
                } else {
                    Button {
                        viewModel.onCheckUpdate()
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.updateState.isBusy {
                                ProgressView().controlSize(.mini).scaleEffect(0.75)
                            }
                            Text(viewModel.updateState == .checking ? "확인 중…" : "확인")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(isDark ? 0.10 : 0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.updateState.isBusy)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background(CardSurface(isDark: isDark))
        }
    }

    private var updateSettingsSubtitle: String {
        switch viewModel.updateState {
        case .idle: return "GitHub 새 커밋 자동 확인"
        case .checking: return "GitHub에서 확인 중…"
        case .upToDate(let c): return "최신 버전이에요 (\(c))"
        case .available(let n, let s, _, let blocked): return blocked ?? "새 커밋 \(n)개 · \(s)"
        case .updating(let msg): return msg
        case .failed(let msg): return msg
        }
    }
}

private struct CadenceUpdateBannerView: View {
    @ObservedObject var viewModel: PopoverViewModel
    let isDark: Bool

    var body: some View {
        HStack(spacing: 8) {
            if case .updating = viewModel.updateState {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
            } else {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isError ? Color.orange : Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(headline)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if case .available(_, _, _, let blocked) = viewModel.updateState {
                if blocked == nil {
                    Button("업데이트") {
                        viewModel.onInstallUpdate()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .buttonStyle(.plain)
                }
                Button {
                    viewModel.dismissUpdateBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
            } else if case .failed = viewModel.updateState {
                Button("재시도") {
                    viewModel.onCheckUpdate()
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isDark ? 0.12 : 0.07))
                )
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.accentColor.opacity(isDark ? 0.14 : 0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.accentColor.opacity(isDark ? 0.32 : 0.24), lineWidth: 0.75)
                )
        )
    }

    private var isError: Bool {
        if case .failed = viewModel.updateState { return true }
        return false
    }

    private var headline: String {
        switch viewModel.updateState {
        case .available(let count, _, _, _): return "새 버전 있어요 (\(count)개)"
        case .updating: return "업데이트 중…"
        case .failed: return "업데이트 실패"
        default: return ""
        }
    }

    private var detail: String {
        switch viewModel.updateState {
        case .available(_, let summary, _, let blocked): return blocked ?? summary
        case .updating(let msg): return msg
        case .failed(let msg): return msg
        default: return ""
        }
    }
}

private struct RingOptionRow: View {
    let title: String
    let isSelected: Bool
    let isEnabled: Bool
    let isHovered: Bool
    let accent: Color
    let isDark: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        isSelected
                            ? accent
                            : Color.secondary.opacity(isEnabled ? 0.55 : 0.30)
                    )
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(isDark ? 0.16 : 0.10)
                            : (isHovered && isEnabled ? Color.primary.opacity(isDark ? 0.07 : 0.05) : .clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover(perform: onHover)
    }
}

// MARK: - Footer Toolbar

private struct PopoverFooterBar: View {
    @ObservedObject var viewModel: PopoverViewModel
    let isDark: Bool

    var body: some View {
        HStack(spacing: 6) {
            if viewModel.hasRingSettings {
                if viewModel.showRingSettings {
                    FooterActionButton(
                        icon: "chevron.left",
                        title: "대시보드",
                        isActive: true,
                        isHovered: viewModel.hoveredID == "footer-ring",
                        isDark: isDark,
                        onHover: { viewModel.setHover("footer-ring", active: $0) }
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.showRingSettings = false
                        }
                    }
                } else {
                    FooterActionButton(
                        icon: "circle.circle",
                        title: "링 설정",
                        trailingIcon: "chevron.right",
                        isActive: false,
                        isHovered: viewModel.hoveredID == "footer-ring",
                        isDark: isDark,
                        onHover: { viewModel.setHover("footer-ring", active: $0) }
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.showRingSettings = true
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            FooterActionButton(
                icon: "arrow.clockwise",
                title: viewModel.isPolling ? "갱신 중…" : "지금 갱신",
                shortcut: "⌘R",
                isSpinning: viewModel.isPolling,
                isHovered: viewModel.hoveredID == "footer-refresh",
                isDark: isDark,
                onHover: { viewModel.setHover("footer-refresh", active: $0) },
                action: viewModel.onRefresh
            )

            FooterActionButton(
                icon: "power",
                title: "종료",
                isDestructiveHover: true,
                isHovered: viewModel.hoveredID == "footer-quit",
                isDark: isDark,
                onHover: { viewModel.setHover("footer-quit", active: $0) },
                action: viewModel.onQuit
            )
        }
    }
}

private struct FooterActionButton: View {
    let icon: String
    let title: String
    var trailingIcon: String? = nil
    var shortcut: String? = nil
    var isActive: Bool = false
    var isSpinning: Bool = false
    var isDestructiveHover: Bool = false
    let isHovered: Bool
    let isDark: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if isSpinning {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.78)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                }
                if let trailingIcon {
                    Image(systemName: trailingIcon)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(
                isDestructiveHover && isHovered
                    ? Color(red: 0.90, green: 0.30, blue: 0.25)
                    : .primary
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isActive
                            ? Color.primary.opacity(isDark ? 0.14 : 0.09)
                            : (isHovered ? Color.primary.opacity(isDark ? 0.09 : 0.06) : .clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }
}

// MARK: - Shared Card Surface

private struct CardSurface: View {
    let isDark: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.055) : Color.white.opacity(0.66))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.075),
                        lineWidth: 0.5
                    )
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.16 : 0.04),
                radius: isDark ? 2 : 3,
                x: 0,
                y: 1
            )
    }
}
