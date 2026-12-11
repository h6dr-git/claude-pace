import Foundation

/// Reads real Gemini / Antigravity account quota percentages through the
/// official `agy usage --json` subcommand (agy 1.5.22+) and writes
/// `gemini-snapshot.json` and `gemini-collector-state.json`.
///
/// `agy usage --json` is a read-only quota query: it does not start a
/// conversation or consume quota. Official CLI only — no private endpoints,
/// cookie scraping, or direct OAuth token reuse. On any failure the last good
/// snapshot is left untouched and the cause is recorded in
/// `gemini-collector-state.json`.
enum GeminiUsageCollector {
    struct Context {
        let home: String
        /// The environment `agy` runs with (and whose PATH finds it).
        let environment: [String: String]
        /// AGY_BIN: use exactly this executable when set.
        let agyBin: String?
    }

    static func poll(_ context: Context, io: CommandIO) -> Int32 {
        let paths = AppPaths(home: context.home)
        Shell.makeDirectories(paths.appDir)

        let agy: String
        if let override = context.agyBin, !override.isEmpty {
            agy = override
        } else {
            agy = CollectorEnvironment.which("agy", path: context.environment["PATH"])
                ?? [
                    "/opt/homebrew/bin/agy",
                    "/usr/local/bin/agy",
                    context.home + "/.local/bin/agy",
                    context.home + "/.antigravity/bin/agy"
                ].first(where: Shell.isExecutable)
                ?? "/opt/homebrew/bin/agy"
        }
        guard Shell.isExecutable(agy) else {
            writeState(paths, "cli-missing", "agy 실행 파일을 찾지 못했습니다")
            io.err("agy cli not found")
            return 0
        }

        // Empty scratch directory avoids walking $HOME (and avoids macOS TCC prompts).
        let directory = Shell.makeDirectories(paths.scratch) ? paths.scratch : "/"

        let timeoutSetting = Shell.setting(context.environment, "GEMINI_USAGE_TIMEOUT")
            ?? Shell.setting(context.environment, "AGY_USAGE_TIMEOUT")
        let seconds = min(max(Shell.digits(timeoutSetting, default: 60), 1), 86_400)
        let timeout = TimeInterval(seconds)

        let result = ChildProcess.captureOutputAndError(
            agy,
            ["usage", "--json"],
            environment: context.environment,
            directory: directory,
            timeout: timeout
        )

        switch result.outcome {
        case .timedOut:
            writeState(paths, "timed-out", "`agy usage` 조회가 \(seconds)초 안에 끝나지 않았습니다")
            io.err("gemini usage query timed out after \(seconds)s, keeping snapshot")
            return 0
        case .notStarted(let error):
            writeState(paths, "cli-missing", "agy 실행을 시작하지 못했습니다: \(error.localizedDescription)")
            io.err("could not start agy: \(error.localizedDescription)")
            return 0
        case .exited(let exitCode):
            let stdoutText = String(decoding: result.stdout, as: UTF8.self)
            let stderrText = String(decoding: result.stderr, as: UTF8.self)
            let rawToSave = !result.stdout.isEmpty ? result.stdout : result.stderr
            Shell.replaceAtomically(rawToSave, at: paths.geminiUsageRaw)

            let combined = stdoutText + "\n" + stderrText
            if isAuthError(combined) {
                writeState(paths, "signed-out", "터미널 agy가 로그아웃 상태입니다")
                io.err("agy cli reports signed out, keeping snapshot")
                return 0
            }

            if exitCode != 0 && stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if isOutdatedCLIError(stderrText) {
                    writeState(paths, "cli-outdated", "agy 1.5.22 이상에서 지원하는 `agy usage --json` 명령이 없습니다")
                    io.err("agy cli does not support `usage --json`, keeping snapshot")
                    return 0
                }
                let detail = firstLineSummary(stderrText) ?? "`agy usage --json`이 종료 코드 \(exitCode)로 실패했습니다"
                writeState(paths, "parse-failed", detail)
                io.err("agy usage failed (exit \(exitCode)): \(detail)")
                return 0
            }

            if stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                writeState(paths, "empty-output", "`agy usage` 출력이 비어 있습니다")
                io.err("gemini usage output empty, keeping snapshot")
                return 0
            }

            return update(paths, from: result.stdout, stderrText: stderrText, exitCode: exitCode, io: io)
        }
    }

    // MARK: - Parsing `agy usage --json`

    private static func update(
        _ paths: AppPaths,
        from stdoutData: Data,
        stderrText: String,
        exitCode: Int32,
        io: CommandIO
    ) -> Int32 {
        let parsed: JSONValue
        do {
            parsed = try JSONParser.parse(stdoutData)
        } catch {
            let stdoutText = String(decoding: stdoutData, as: UTF8.self)
            if isOutdatedCLIError(stdoutText + "\n" + stderrText) {
                writeState(paths, "cli-outdated", "agy 1.5.22 이상에서 지원하는 `agy usage --json` 명령이 없습니다")
                io.err("agy cli does not support `usage --json`, keeping snapshot")
                return 0
            }
            writeState(paths, "parse-failed", "`agy usage --json` 출력이 유효한 JSON이 아닙니다")
            io.err("gemini usage output is not valid JSON, keeping snapshot")
            return 0
        }

        guard case .object(let root) = parsed else {
            writeState(paths, "parse-failed", "`agy usage --json` 최상위 JSON이 객체가 아닙니다")
            io.err("gemini usage root is not a JSON object, keeping snapshot")
            return 0
        }

        if case .string(let status)? = root["status"],
           status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "SUCCESS" {
            let errorMessage: String
            if case .string(let err)? = root["error"], !err.isEmpty {
                errorMessage = err
            } else if case .string(let resp)? = root["response"], !resp.isEmpty {
                errorMessage = resp
            } else {
                errorMessage = "`agy usage` 응답 상태가 \(status)입니다"
            }
            if isAuthError(errorMessage) {
                writeState(paths, "signed-out", "터미널 agy가 로그아웃 상태입니다")
                io.err("agy usage returned auth error, keeping snapshot")
                return 0
            }
            writeState(paths, "parse-failed", firstLineSummary(errorMessage) ?? errorMessage)
            io.err("agy usage status=\(status): \(errorMessage)")
            return 0
        }

        let groupsValue = root["command"]?.objectValue?["data"]?.objectValue?["groups"]
            ?? root["groups"]
        guard case .array(let rawGroups)? = groupsValue, !rawGroups.isEmpty else {
            if exitCode != 0 {
                let detail = firstLineSummary(stderrText) ?? "`agy usage`가 쿼터 그룹 없이 실패했습니다"
                writeState(paths, "parse-failed", detail)
                io.err("agy usage failed without groups: \(detail)")
                return 0
            }
            writeState(paths, "no-limits", "`agy usage` 출력에 쿼터 그룹이 없습니다")
            io.err("no quota groups in agy usage output, keeping snapshot")
            return 0
        }

        var normalizedGroups: [JSONValue] = []
        var totalBuckets = 0
        var readableBuckets = 0
        var summaryParts: [String] = []

        for rawGroup in rawGroups {
            guard case .object(let groupObj) = rawGroup else { continue }
            let groupName: String
            if case .string(let name)? = groupObj["name"],
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                groupName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                continue
            }
            guard case .array(let rawBuckets)? = groupObj["buckets"] else { continue }

            var normalizedBuckets: [JSONValue] = []
            for rawBucket in rawBuckets {
                guard case .object(let bucketObj) = rawBucket else { continue }
                guard case .string(let id)? = bucketObj["id"],
                      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                totalBuckets += 1

                let bucketName: String?
                if case .string(let n)? = bucketObj["name"], !n.isEmpty { bucketName = n } else { bucketName = nil }
                let windowStr: String?
                if case .string(let w)? = bucketObj["window"], !w.isEmpty { windowStr = w } else { windowStr = nil }
                let disabled: Bool
                if case .bool(let d)? = bucketObj["disabled"] { disabled = d } else { disabled = false }

                var remainingVal: Double?
                var usedVal: Double?
                if case .number(let n)? = bucketObj["remaining_fraction"] {
                    let frac = n.doubleValue
                    if frac.isFinite && (0...1).contains(frac) {
                        remainingVal = frac
                        let rawUsed = (1.0 - frac) * 100.0
                        let clamped = min(max(rawUsed, 0.0), 100.0)
                        usedVal = abs(clamped) < 1e-9 ? 0.0 : clamped
                    }
                }

                var resetEpoch: Double?
                var unopened = false
                if case .string(let resetText)? = bucketObj["reset_time"],
                   !resetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let parsedEpoch = parseISO8601Epoch(resetText) {
                    if parsedEpoch == 0 {
                        // Antigravity returns 1970-01-01T00:00:00Z for unopened 100%-remaining windows.
                        if let remainingVal, abs(remainingVal - 1.0) < 1e-9 {
                            unopened = true
                        }
                        resetEpoch = nil
                    } else if parsedEpoch > 0 {
                        resetEpoch = parsedEpoch
                    }
                }

                if disabled || remainingVal != nil {
                    readableBuckets += 1
                }

                var normalized = JSONObject()
                normalized["id"] = .string(id)
                if let bucketName { normalized["name"] = .string(bucketName) }
                if let windowStr { normalized["window"] = .string(windowStr) }
                normalized["remaining_fraction"] = remainingVal.map { .number(JSONNumber(pythonFloat: $0)) } ?? .null
                normalized["used_percentage"] = usedVal.map { .number(JSONNumber(pythonFloat: $0)) } ?? .null
                normalized["resets_at"] = resetEpoch.map { .number(JSONNumber(pythonFloat: $0)) } ?? .null
                normalized["unopened"] = .bool(unopened)
                normalized["disabled"] = .bool(disabled)
                normalizedBuckets.append(.object(normalized))

                if let usedVal {
                    summaryParts.append("\(id)=\(Int(usedVal.rounded()))%")
                }
            }

            if !normalizedBuckets.isEmpty {
                var group = JSONObject()
                group["name"] = .string(groupName)
                if case .string(let desc)? = groupObj["description"], !desc.isEmpty {
                    group["description"] = .string(desc)
                }
                group["buckets"] = .array(normalizedBuckets)
                normalizedGroups.append(.object(group))
            }
        }

        guard totalBuckets > 0, !normalizedGroups.isEmpty else {
            writeState(paths, "no-limits", "`agy usage` 출력에 쿼터 버킷이 없습니다")
            io.err("no quota buckets in agy usage output, keeping snapshot")
            return 0
        }
        guard readableBuckets > 0 else {
            writeState(paths, "parse-failed", "쿼터 버킷은 있으나 잔여율을 해석하지 못했습니다")
            io.err("quota buckets present but unparsed, keeping snapshot")
            return 0
        }

        let capturedAt = Shell.nowSeconds()
        var snapshot = JSONObject()
        snapshot["schema"] = .string(GeminiSnapshot.expectedSchema)
        snapshot["source"] = .string(GeminiSnapshot.expectedSource)
        snapshot["capturedAt"] = .int(capturedAt)
        snapshot["groups"] = .array(normalizedGroups)

        let json = JSONValue.object(snapshot).pythonText(ensureASCII: false, compact: false)
        Shell.replaceAtomically(Data(json.utf8), at: paths.geminiSnapshot)
        writeState(paths, "ok", "")

        let bucketsSummary = summaryParts.joined(separator: ", ")
        io.out("gemini snapshot updated: buckets=[\(bucketsSummary)] capturedAt=\(capturedAt)")
        return 0
    }

    // MARK: - Helpers

    private static func parseISO8601Epoch(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: trimmed) {
            return date.timeIntervalSince1970
        }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date.timeIntervalSince1970
        }
        return nil
    }

    private static func isAuthError(_ text: String) -> Bool {
        let patterns = [
            "please sign in",
            "not signed in",
            "not logged in",
            "please log in",
            "unauthenticated",
            "authentication required",
            "failed to authenticate",
            "oauth session expired",
            "login required"
        ]
        return patterns.contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }

    private static func isOutdatedCLIError(_ text: String) -> Bool {
        let patterns = [
            "unknown command",
            "unknown subcommand",
            "unknown flag",
            "flag provided but not defined",
            "usage of agy"
        ]
        return patterns.contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }

    private static func firstLineSummary(_ text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                return line.count > 160 ? String(line.prefix(157)) + "..." : line
            }
        }
        return nil
    }

    private static func writeState(_ paths: AppPaths, _ status: String, _ detail: String) {
        let state = JSONValue.object(JSONObject([
            "schema": .string(GeminiCollectorState.expectedSchema),
            "status": .string(status),
            "capturedAt": .int(Shell.nowSeconds()),
            "detail": .string(detail)
        ]))
        Shell.replaceAtomically(Data(state.pythonText(ensureASCII: false, compact: false).utf8), at: paths.geminiCollectorState)
    }
}
