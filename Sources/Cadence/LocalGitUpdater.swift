import AppKit
import Foundation

enum CadenceUpdateState: Equatable {
    case idle
    case checking
    case upToDate(commit: String)
    case available(count: Int, summary: String, remoteCommit: String, blockedReason: String?)
    case updating(String)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .checking, .updating: return true
        default: return false
        }
    }

    var showsBanner: Bool {
        switch self {
        case .available, .updating, .failed: return true
        case .idle, .checking, .upToDate: return false
        }
    }

    var hasAvailableUpdate: Bool {
        if case .available = self { return true }
        return false
    }
}

final class CadenceLocalUpdater {
    var onChange: ((CadenceUpdateState) -> Void)?

    private(set) var state: CadenceUpdateState = .idle {
        didSet {
            guard oldValue != state else { return }
            let next = state
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(next)
            }
        }
    }

    private(set) var installedCommitFull: String = ""
    var installedCommitShort: String { String(installedCommitFull.prefix(7)) }

    private var lastCheckedAt: Date?
    private let cooldown: TimeInterval = 600 // 10분
    private let workQueue = DispatchQueue(label: "local.cadence.updater", qos: .utility)

    init() {
        let repo = resolveRepoPath()
        if let repo {
            let commitFile = (repo as NSString).appendingPathComponent(".build/release/Cadence.commit")
            if let saved = try? String(contentsOfFile: commitFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
                installedCommitFull = saved
            } else {
                let head = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", "HEAD"], timeout: 5)
                if head.code == 0 {
                    installedCommitFull = head.out.trimmed
                }
            }
        }
    }

    var repoPath: String? { resolveRepoPath() }

    private func resolveRepoPath() -> String? {
        let fm = FileManager.default
        let exePath = URL(fileURLWithPath: CommandLine.arguments.first ?? "").standardizedFileURL.path
        if let range = exePath.range(of: "/.build/") {
            let candidate = String(exePath[..<range.lowerBound])
            if fm.fileExists(atPath: (candidate as NSString).appendingPathComponent(".git")) {
                return candidate
            }
        }
        let fallback = fm.homeDirectoryForCurrentUser.appendingPathComponent("Developer/cadence").path
        if fm.fileExists(atPath: (fallback as NSString).appendingPathComponent(".git")) {
            return fallback
        }
        return nil
    }

    func checkIfDue() {
        guard repoPath != nil, !state.isBusy else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < cooldown { return }
        checkNow(manual: false)
    }

    func checkNow(manual: Bool) {
        guard !state.isBusy else { return }
        guard let repo = repoPath else {
            if manual { state = .failed("로컬 저장소를 찾지 못했어요.") }
            return
        }

        let prev = state
        if manual { state = .checking }
        let instFull = installedCommitFull

        workQueue.async { [weak self] in
            guard let self else { return }
            let fetch = Self.run(
                "/usr/bin/git",
                ["-C", repo, "fetch", "-q", "origin"],
                env: ["GIT_TERMINAL_PROMPT": "0"],
                timeout: 15
            )
            guard fetch.code == 0 else {
                self.state = manual
                    ? .failed(fetch.timedOut ? "GitHub 연결 시간 초과" : "GitHub 확인 실패")
                    : prev
                return
            }

            let head = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", "HEAD"]).out.trimmed
            let upstream = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", "--abbrev-ref", "@{u}"]).out.trimmed
            let remoteRef = upstream.isEmpty ? "origin/main" : upstream
            let remote = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", remoteRef]).out.trimmed
            guard !head.isEmpty, !remote.isEmpty else {
                self.state = manual ? .failed("Git 상태를 읽지 못했어요.") : prev
                return
            }

            let (ahead, behind) = Self.parseLR(
                Self.run("/usr/bin/git", ["-C", repo, "rev-list", "--left-right", "--count", "HEAD...\(remoteRef)"]).out
            )
            let dirty = !Self.run("/usr/bin/git", ["-C", repo, "status", "--porcelain"]).out.trimmed.isEmpty

            let baseRef: String
            if !instFull.isEmpty,
               Self.run("/usr/bin/git", ["-C", repo, "cat-file", "-e", "\(instFull)^{commit}"]).code == 0 {
                baseRef = instFull
            } else {
                baseRef = "HEAD"
            }

            let countRaw = Self.run("/usr/bin/git", ["-C", repo, "rev-list", "--count", "\(baseRef)..\(remoteRef)"]).out.trimmed
            let sinceInstalled = Int(countRaw) ?? behind
            let effectiveNew = (baseRef == remote) ? 0 : max(sinceInstalled, behind)

            self.lastCheckedAt = Date()

            if effectiveNew <= 0 {
                self.state = .upToDate(commit: String((instFull.isEmpty ? head : instFull).prefix(7)))
                return
            }

            var blocked: String? = nil
            if behind > 0 && dirty {
                blocked = "저장소에 커밋 안 한 변경이 있어요."
            } else if behind > 0 && ahead > 0 {
                blocked = "브랜치가 분기됨 (앞 \(ahead) / 뒤 \(behind))"
            }

            let rawSubject = Self.run("/usr/bin/git", ["-C", repo, "log", "--no-merges", "--pretty=%s", "-n", "1", "\(baseRef)..\(remoteRef)"]).out.trimmed
            let summary = Self.cleanSubject(rawSubject)
            self.state = .available(
                count: effectiveNew,
                summary: summary.isEmpty ? "새 커밋 \(effectiveNew)개" : summary,
                remoteCommit: String(remote.prefix(7)),
                blockedReason: blocked
            )
        }
    }

    func installUpdate() {
        guard !state.isBusy else { return }
        guard let repo = repoPath else {
            state = .failed("로컬 저장소를 찾지 못했어요.")
            return
        }

        state = .updating("새 코드 받는 중…")
        workQueue.async { [weak self] in
            guard let self else { return }
            let dirty = !Self.run("/usr/bin/git", ["-C", repo, "status", "--porcelain"]).out.trimmed.isEmpty
            let upstream = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", "--abbrev-ref", "@{u}"]).out.trimmed
            let remoteRef = upstream.isEmpty ? "origin/main" : upstream
            let (ahead, behind) = Self.parseLR(
                Self.run("/usr/bin/git", ["-C", repo, "rev-list", "--left-right", "--count", "HEAD...\(remoteRef)"]).out
            )

            if behind > 0 {
                if dirty {
                    self.state = .failed("커밋 안 한 변경이 있어 자동 받기를 멈췄어요.")
                    return
                }
                if ahead > 0 {
                    self.state = .failed("로컬과 원격 브랜치가 분기되어 있어요.")
                    return
                }
                let pull = Self.run(
                    "/usr/bin/git",
                    ["-C", repo, "pull", "--ff-only"],
                    env: ["GIT_TERMINAL_PROMPT": "0"],
                    timeout: 30
                )
                guard pull.code == 0 else {
                    self.state = .failed("git pull 실패")
                    return
                }
            }

            self.state = .updating("새 버전 빌드 중… (계속 사용 가능)")
            let build = Self.run(
                "/usr/bin/swift",
                ["build", "-c", "release"],
                cwd: repo,
                timeout: 180
            )
            let builtBin = (repo as NSString).appendingPathComponent(".build/release/Cadence")
            guard build.code == 0, FileManager.default.isExecutableFile(atPath: builtBin) else {
                let errLine = build.err.components(separatedBy: .newlines).last(where: { !$0.trimmed.isEmpty }) ?? "빌드 실패"
                self.state = .failed("빌드 실패: \(String(errLine.prefix(64)))")
                return
            }

            let newHead = Self.run("/usr/bin/git", ["-C", repo, "rev-parse", "HEAD"]).out.trimmed
            if !newHead.isEmpty {
                let commitFile = (repo as NSString).appendingPathComponent(".build/release/Cadence.commit")
                try? (newHead + "\n").write(toFile: commitFile, atomically: true, encoding: .utf8)
            }

            self.state = .updating("새 버전으로 재시작 중…")
            let uid = getuid()
            let qBin = "'" + builtBin.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let plistPath = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents/local.cadence.plist").path
            let qPlist = "'" + plistPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
            // 새 바이너리는 ad-hoc CDHash가 바뀌므로 kickstart만 하면 macOS LWCR(OS_REASON_CODESIGNING)에 막힌다.
            // 반드시 bootout → bootstrap으로 다시 올려 launchd의 LWCR을 갱신한다.
            let restartScript = """
            codesign --force -s - \(qBin) >/dev/null 2>&1 || true
            if [ -f \(qPlist) ]; then
              launchctl bootout "gui/\(uid)/local.cadence" 2>/dev/null || true
              sleep 0.6
              launchctl bootstrap "gui/\(uid)" \(qPlist)
            else
              sleep 0.4
              nohup \(qBin) >/dev/null 2>&1 &
            fi
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", restartScript]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    NSApp.terminate(nil)
                }
            } catch {
                self.state = .failed("재시작 실패: \(error.localizedDescription)")
            }
        }
    }

    private struct CmdResult {
        let code: Int32
        let out: String
        let err: String
        let timedOut: Bool
    }

    private static func run(
        _ exec: String,
        _ args: [String],
        cwd: String? = nil,
        env extraEnv: [String: String]? = nil,
        timeout: TimeInterval = 20
    ) -> CmdResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exec)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }

        var env = ProcessInfo.processInfo.environment
        let basePath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = (env["PATH"].map { "\(basePath):\($0)" }) ?? basePath
        if let extraEnv {
            for (k, v) in extraEnv { env[k] = v }
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return CmdResult(code: 127, out: "", err: error.localizedDescription, timedOut: false)
        }

        let grp = DispatchGroup()
        var outData = Data()
        var errData = Data()
        grp.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            grp.leave()
        }
        grp.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            grp.leave()
        }

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }

        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            proc.terminate()
            _ = done.wait(timeout: .now() + 2)
        }
        grp.wait()

        return CmdResult(
            code: timedOut ? 124 : proc.terminationStatus,
            out: String(data: outData, encoding: .utf8) ?? "",
            err: String(data: errData, encoding: .utf8) ?? "",
            timedOut: timedOut
        )
    }

    private static func parseLR(_ raw: String) -> (Int, Int) {
        let parts = raw.trimmed.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2, let a = Int(parts[0]), let b = Int(parts[1]) else { return (0, 0) }
        return (a, b)
    }

    private static func cleanSubject(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let pattern = #"^(?:feat|fix|refactor|perf|ui|ux|style|chore|docs|test|build)(?:\([^)]*\))?!?:\s*"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            let s = regex.stringByReplacingMatches(in: raw, range: range, withTemplate: "").trimmed
            if !s.isEmpty { return s }
        }
        return raw
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
