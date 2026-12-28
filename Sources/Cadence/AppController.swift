import AppKit
import SwiftUI

final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private let popover = NSPopover()
    private var viewModel: PopoverViewModel?
    private let updater = CadenceLocalUpdater()
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    private let primaryProviderMode = PrimaryUsageProviderMode.from(
        environment: ProcessInfo.processInfo.environment
    )
    /// settings.json: which Claude / Gemini window the menu-bar ring shows.
    private let settings = CadenceSettingsStore(
        home: FileManager.default.homeDirectoryForCurrentUser.path
    )

    // Sleep and wake are timed on systemUptime, which stops while the Mac
    // sleeps and never jumps with clock changes.
    /// Set at "will sleep": nothing should start a poll until the wake notice,
    /// since the timer can fire on the way back before it arrives.
    private var sleepingSinceUptime: TimeInterval?
    private var wokeAtUptime: TimeInterval?
    /// Bumped on every sleep and wake, so a wake poll scheduled before a newer
    /// sleep does not fire after it.
    private var wakeGeneration = 0
    /// Wi-Fi usually needs a few seconds after wake; a poll before that fails
    /// and would flash "⚠ 수집 중단" until the next regular poll.
    private static let wakePollDelay: TimeInterval = 8
    /// One more try when the first poll after waking did not come back ok.
    private static let wakeRetryDelay: TimeInterval = 30
    /// If a wake notice were ever missed, regular polls resume after this much
    /// awake time instead of staying held for good.
    private static let missedWakeGrace: TimeInterval = 60

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        updater.onChange = { [weak self] _ in
            self?.render()
        }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.updater.checkIfDue()
        }

        let t = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        t.tolerance = 5                       // let macOS coalesce wake-ups (energy)
        timer = t

        // A sleeping Mac runs no polls, so the first thing on screen after
        // waking is an old reading. Poll again as soon as the network is back.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(systemWillSleep(_:)),
            name: NSWorkspace.willSleepNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    // MARK: - Popover lifecycle

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        // Opening the popover is itself proof the Mac is awake.
        sleepingSinceUptime = nil
        refresh()
        updater.checkIfDue()

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        installMonitors()
    }

    private func closePopover() {
        popover.performClose(nil)
        removeMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        viewModel?.hoveredID = nil
        viewModel?.showRingSettings = false
        removeMonitors()
    }

    private func installMonitors() {
        removeMonitors()
        // Dismiss immediately on clicks in other applications even when our
        // accessory app is not frontmost.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            self.closePopover()
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if event.keyCode == 53 { // Escape
                self.closePopover()
                return nil
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
                if key == "r" {
                    self.manualRefresh()
                    return nil
                }
                if key == "q" {
                    self.quit()
                    return nil
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    // MARK: - Polling & refresh

    private func refresh() {
        if pollsAllowed() {
            if primaryProviderMode.shouldPollClaude {
                ClaudeUsagePoller.shared.refreshIfDue { [weak self] _ in
                    self?.render()
                }
            }
            if primaryProviderMode.shouldPollGemini {
                GeminiUsagePoller.shared.refreshIfDue { [weak self] _ in
                    self?.render()
                }
            }
            if primaryProviderMode.shouldPollCodex {
                CodexUsagePoller.shared.refreshIfDue { [weak self] _ in
                    self?.render()
                }
            }
        }
        let sources = historySources
        if !sources.isEmpty {
            UsageHistoryStore.shared.ingestSessionsIfDue(sources: sources)
        }
        render()
    }

    /// Session logs the current provider mode may feed into the "기록" ledger.
    private var historySources: [SessionIngest.Source] {
        var sources: [SessionIngest.Source] = []
        if primaryProviderMode.shouldIngestClaudeHistory { sources.append(.claude) }
        if primaryProviderMode.shouldIngestCodexHistory { sources.append(.codex) }
        return sources
    }

    /// Regular polls wait while the Mac sleeps and for a moment after it
    /// wakes; the wake handler starts the first one itself.
    private func pollsAllowed() -> Bool {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let since = sleepingSinceUptime {
            // Uptime does not advance during sleep, so this only grows while
            // the Mac is awake.
            if uptime - since < AppController.missedWakeGrace { return false }
            sleepingSinceUptime = nil
        }
        if let woke = wokeAtUptime, uptime - woke < AppController.wakePollDelay { return false }
        return true
    }

    @objc private func systemWillSleep(_ notification: Notification) {
        sleepingSinceUptime = ProcessInfo.processInfo.systemUptime
        wakeGeneration += 1
    }

    @objc private func systemDidWake(_ notification: Notification) {
        sleepingSinceUptime = nil
        wokeAtUptime = ProcessInfo.processInfo.systemUptime
        wakeGeneration += 1
        let generation = wakeGeneration
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + AppController.wakePollDelay) { [weak self] in
            self?.pollAfterWake(retrying: true, generation: generation)
        }
    }

    /// The first poll after waking runs right away rather than on the 180s
    /// cadence — unless the reading is still newer than one regular interval
    /// (a short nap), when the cadence just carries on. If it does not come
    /// back ok — the network is often still returning — it is tried once more
    /// shortly after. Nothing scheduled here survives a later sleep or wake.
    private func pollAfterWake(retrying: Bool, generation: Int) {
        guard generation == wakeGeneration else { return }
        if primaryProviderMode.shouldPollClaude,
           !AppController.isWithinOnePoll(SnapshotStore.shared.load()?.capturedAt) {
            ClaudeUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                guard let self else { return }
                self.render()
                let status = ClaudeCollectorStateStore.shared.load()?.parsedStatus
                if retrying, status != .ok {
                    DispatchQueue.main.asyncAfter(deadline: .now() + AppController.wakeRetryDelay) { [weak self] in
                        self?.pollAfterWake(retrying: false, generation: generation)
                    }
                }
            }
        }
        if primaryProviderMode.shouldPollGemini,
           !AppController.isWithinOnePoll(GeminiSnapshotStore.shared.load()?.capturedAt) {
            GeminiUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                guard let self else { return }
                self.render()
                let status = GeminiCollectorStateStore.shared.load()?.parsedStatus
                if retrying, status != .ok {
                    DispatchQueue.main.asyncAfter(deadline: .now() + AppController.wakeRetryDelay) { [weak self] in
                        self?.pollAfterWake(retrying: false, generation: generation)
                    }
                }
            }
        }
        if primaryProviderMode.shouldPollCodex,
           !AppController.isWithinOnePoll(CodexSnapshotStore.shared.load()?.capturedAt) {
            CodexUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                self?.render()
            }
        }
        render()
    }

    /// Captured less than one regular 180s poll ago.
    private static func isWithinOnePoll(_ capturedAt: Double?) -> Bool {
        guard let capturedAt, capturedAt.isFinite else { return false }
        let age = Date().timeIntervalSince1970 - capturedAt
        return age >= 0 && age < 180
    }

    // MARK: - Rendering

    /// Reads everything the UI shows, lets MenuComposition decide what it says,
    /// and applies that: status-bar ring image, tooltip, and SwiftUI popover.
    private func render() {
        let codexSnapshot = CodexSnapshotStore.shared.load()
        let codexView = CodexUsageView(snapshot: codexSnapshot)
        let claudePollStatus = ClaudeUsagePoller.shared.status
        let geminiPollStatus = GeminiUsagePoller.shared.status

        let composition = MenuComposition.compose(
            providerMode: primaryProviderMode,
            claudeSnapshot: SnapshotStore.shared.load(),
            codexSnapshot: codexSnapshot,
            // Autoclosures: worked out only in Codex mode, so a leftover
            // codex-snapshot.json costs the other modes nothing.
            codexEntries: codexView.entries,
            codexToolTip: codexView.toolTip,
            collectorState: ClaudeCollectorStateStore.shared.load(),
            pollStatus: claudePollStatus,
            geminiSnapshot: GeminiSnapshotStore.shared.load(),
            geminiCollectorState: GeminiCollectorStateStore.shared.load(),
            geminiPollStatus: geminiPollStatus,
            history: MenuHistory(UsageHistoryStore.shared.loadSummary()),
            ringSetting: settings.loadRing(),
            geminiRingSetting: settings.loadGeminiRing(),
            now: Date()
        )

        statusItem.button?.image = statusImage(
            composition.image, codexView: codexView, toolTip: composition.toolTip
        )
        statusItem.button?.toolTip = updater.state.hasAvailableUpdate
            ? "\(composition.toolTip)\n새 버전 업데이트 있음"
            : composition.toolTip

        let isPolling = (primaryProviderMode.shouldPollClaude && claudePollStatus.runningFor != nil)
            || (primaryProviderMode.shouldPollGemini && geminiPollStatus.runningFor != nil)

        if let viewModel {
            viewModel.update(
                composition: composition,
                isPolling: isPolling,
                updateState: updater.state,
                installedCommit: updater.installedCommitShort
            )
        } else {
            let vm = PopoverViewModel(
                composition: composition,
                isPolling: isPolling,
                updateState: updater.state,
                installedCommit: updater.installedCommitShort,
                onChooseRing: { [weak self] ring in self?.applyRingSetting(ring) },
                onChooseGeminiRing: { [weak self] ring in self?.applyGeminiRingSetting(ring) },
                onRefresh: { [weak self] in self?.manualRefresh() },
                onCheckUpdate: { [weak self] in self?.updater.checkNow(manual: true) },
                onInstallUpdate: { [weak self] in self?.updater.installUpdate() },
                onQuit: { [weak self] in self?.quit() }
            )
            self.viewModel = vm
            let hosting = NSHostingController(rootView: PopoverRootView(viewModel: vm))
            hosting.sizingOptions = [.preferredContentSize]
            popover.contentViewController = hosting
        }
    }

    /// Geometry-first ring rendering (Bar); a reading that stopped updating is
    /// drawn faded.
    private func statusImage(_ image: MenuBarImage, codexView: CodexUsageView, toolTip: String) -> NSImage? {
        switch image {
        case .claudeRing(let ring):
            return Bar.ringImage(used: ring.used / 100, pace: ring.pace, dimmed: ring.dimmed, accent: .claude)
        case .claudeConcentric(let ring):
            return Bar.concentricRingImage(ring, accent: .claude, accessibilityDescription: toolTip)
        case .geminiRing(let ring):
            return Bar.ringImage(used: ring.used / 100, pace: ring.pace, dimmed: ring.dimmed, accent: .gemini)
        case .geminiConcentric(let ring):
            return Bar.concentricRingImage(ring, accent: .gemini, accessibilityDescription: toolTip)
        case .dualRings(let claude, let gemini):
            return Bar.dualRingImage(claude: claude, gemini: gemini, accessibilityDescription: toolTip)
        case .codexRing:
            return codexView.menuBarImage ?? unavailableStatusImage(
                accessibilityDescription: "Codex 사용량 확인 불가"
            )
        case .unavailable(let description):
            return unavailableStatusImage(accessibilityDescription: description)
        }
    }

    private func unavailableStatusImage(accessibilityDescription: String) -> NSImage? {
        let image = NSImage(
            systemSymbolName: "questionmark.circle",
            accessibilityDescription: accessibilityDescription
        )
        image?.isTemplate = true
        return image
    }

    // MARK: - User actions

    private func applyRingSetting(_ ring: RingSetting) {
        // settings.json is written only when the choice actually changes.
        if ring != settings.loadRing() {
            settings.saveRing(ring)
        }
        render()
    }

    private func applyGeminiRingSetting(_ ring: GeminiRingSetting) {
        if ring != settings.loadGeminiRing() {
            settings.saveGeminiRing(ring)
        }
        render()
    }

    @objc private func manualRefresh() {
        let sources = historySources
        if !sources.isEmpty {
            UsageHistoryStore.shared.ingestSessionsIfDue(sources: sources, force: true)
        }
        if primaryProviderMode.shouldPollClaude {
            ClaudeUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                self?.render()
            }
        }
        if primaryProviderMode.shouldPollGemini {
            GeminiUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                self?.render()
            }
        }
        if primaryProviderMode.shouldPollCodex {
            CodexUsagePoller.shared.refreshIfDue(force: true) { [weak self] _ in
                self?.render()
            }
        }
        render()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
