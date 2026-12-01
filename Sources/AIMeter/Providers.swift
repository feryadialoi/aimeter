import Foundation
import SQLite3

private func runProcess(_ path: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw MeterError("\(URL(fileURLWithPath: path).lastPathComponent) exited \(p.terminationStatus)") }
    return String(decoding: data, as: UTF8.self)
}

private func json(_ data: Data) throws -> [String: Any] {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw MeterError("unexpected response")
    }
    return obj
}

private func http(_ url: String, method: String = "GET", headers: [String: String], body: Data? = nil) async throws -> [String: Any] {
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
    req.httpMethod = method
    req.httpBody = body
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if code == 401 { throw MeterError("login expired (HTTP 401)") }
    if code == 429 {
        let after = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        throw RateLimited(retryAfter: after ?? 600)
    }
    guard (200..<300).contains(code) else {
        let detail = (try? json(data)).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
        throw MeterError("HTTP \(code)" + (detail.map { ": \($0)" } ?? ""))
    }
    return try json(data)
}

// MARK: - Claude: OAuth usage endpoint, token from the Claude Code Keychain item

enum ClaudeProvider {
    static func fetch() async throws -> ProviderStatus {
        let raw: String
        do {
            raw = try runProcess("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
        } catch {
            throw MeterError("not logged in to Claude Code")
        }
        let creds = try json(Data(raw.utf8))
        guard let oauth = creds["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String
        else { throw MeterError("no OAuth token in Keychain") }

        let body = try await http(
            "https://api.anthropic.com/api/oauth/usage",
            headers: [
                "Authorization": "Bearer \(token)",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "aimeter",
            ]
        )

        let windows: [(String, String)] = [
            ("five_hour", "Session 5h"),
            ("seven_day", "Weekly"),
            ("seven_day_opus", "Weekly Opus"),
            ("seven_day_sonnet", "Weekly Sonnet"),
        ]
        let meters = windows.compactMap { key, label -> Meter? in
            guard let w = body[key] as? [String: Any], let u = w["utilization"] as? Double else { return nil }
            return Meter(label: label, used: u / 100, resetsAt: Fmt.isoDate(w["resets_at"] as? String))
        }
        var stats: [Stat] = []
        if let sub = oauth["subscriptionType"] as? String { stats.append(Stat(label: "Plan", value: sub.capitalized)) }
        return ProviderStatus(meters: meters, stats: stats, note: meters.isEmpty ? "no limit windows reported" : nil)
    }
}

// MARK: - Codex: last rate_limits snapshot written to session rollouts

enum CodexProvider {
    static func fetch() throws -> ProviderStatus {
        let root = home.appendingPathComponent(".codex/sessions")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            throw MeterError("no ~/.codex/sessions")
        }
        var files: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            files.append((url, d))
        }
        files.sort { $0.1 > $1.1 }

        for (url, mtime) in files.prefix(10) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let obj = try? json(Data(line.utf8)),
                      let payload = obj["payload"] as? [String: Any],
                      let limits = payload["rate_limits"] as? [String: Any]
                else { continue }
                return status(limits, seen: mtime)
            }
        }
        throw MeterError("no rate limit data yet, run codex once")
    }

    private static func status(_ limits: [String: Any], seen: Date) -> ProviderStatus {
        var meters: [Meter] = []
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let used = w["used_percent"] as? Double else { continue }
            let mins = (w["window_minutes"] as? Int) ?? 0
            let reset = (w["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            meters.append(Meter(label: Fmt.windowLabel(minutes: mins), used: used / 100, resetsAt: reset))
        }
        var stats: [Stat] = []
        if let plan = limits["plan_type"] as? String { stats.append(Stat(label: "Plan", value: plan.capitalized)) }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        stats.append(Stat(label: "Snapshot", value: f.localizedString(for: seen, relativeTo: Date())))
        return ProviderStatus(meters: meters, stats: stats, note: nil)
    }
}

// MARK: - Antigravity: per-model quota from the running Antigravity language server

/// The language server serves a self-signed certificate on 127.0.0.1; trust it for loopback only.
private final class LoopbackTrust: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.host == "127.0.0.1", let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

enum AntigravityProvider {
    private static let session = URLSession(configuration: .ephemeral, delegate: LoopbackTrust(), delegateQueue: nil)

    static func fetch() async throws -> ProviderStatus {
        let servers = try runProcess("/bin/ps", ["-axo", "pid=,command="])
            .split(separator: "\n")
            .filter { $0.contains("language_server") && $0.contains("antigravity") }
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") }
        guard !servers.isEmpty else { throw MeterError("Antigravity is closed, open it to read quota") }

        for pid in servers {
            guard let token = csrfToken(pid: pid) else { continue }
            for port in listenPorts(pid: pid) {
                if let status = try? await userStatus(port: port, token: token) { return parse(status) }
            }
        }
        throw MeterError("Antigravity language server did not answer")
    }

    /// Current builds pass the token in the environment, older ones as --csrf_token.
    private static func csrfToken(pid: Int) -> String? {
        guard let cmd = try? runProcess("/bin/ps", ["eww", "-o", "command=", "-p", "\(pid)"]) else { return nil }
        let parts = cmd.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        if let env = parts.first(where: { $0.hasPrefix("ANTIGRAVITY_SERVER_CSRF_TOKEN=") }) {
            return String(env.dropFirst("ANTIGRAVITY_SERVER_CSRF_TOKEN=".count))
        }
        if let i = parts.firstIndex(of: "--csrf_token"), i + 1 < parts.count { return parts[i + 1] }
        return nil
    }

    private static func listenPorts(pid: Int) -> [Int] {
        guard let out = try? runProcess("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(pid)", "-iTCP", "-sTCP:LISTEN", "-Fn"]) else { return [] }
        return out.split(separator: "\n").compactMap { line in
            line.hasPrefix("n") ? line.split(separator: ":").last.flatMap { Int($0) } : nil
        }
    }

    private static func userStatus(port: Int, token: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/GetUserStatus")!,
                             timeoutInterval: 5)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "metadata": ["ideName": "antigravity", "extensionName": "antigravity", "locale": "en"],
        ])
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw MeterError("GetUserStatus failed") }
        return try json(data)
    }

    /// Names a pool after the most common first word of its models, e.g. "Gemini models".
    private static func poolName(_ labels: [String]) -> String {
        if labels.count == 1 { return labels[0] }
        var counts: [String: Int] = [:]
        for label in labels {
            if let word = label.split(separator: " ").first { counts[String(word), default: 0] += 1 }
        }
        let family = counts.max { $0.value < $1.value }?.key ?? "Shared"
        return family + " models"
    }

    private static func parse(_ res: [String: Any]) -> ProviderStatus {
        let user = res["userStatus"] as? [String: Any] ?? [:]
        let configs = (user["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]] ?? []
        // Models share quota pools; one pool = same remaining fraction and reset time.
        struct Pool { var labels: [String]; let remaining: Double; let reset: String? }
        var pools: [Pool] = []
        for c in configs {
            guard let q = c["quotaInfo"] as? [String: Any], let label = c["label"] as? String else { continue }
            // Proto JSON omits zero values, so a missing fraction means none left.
            let remaining = (q["remainingFraction"] as? Double) ?? 0
            let reset = q["resetTime"] as? String
            if let i = pools.firstIndex(where: { $0.remaining == remaining && $0.reset == reset }) {
                pools[i].labels.append(label)
            } else {
                pools.append(Pool(labels: [label], remaining: remaining, reset: reset))
            }
        }
        var meters: [Meter] = pools.map { Meter(label: poolName($0.labels), used: 1 - $0.remaining, resetsAt: Fmt.isoDate($0.reset)) }
        meters.sort { $0.used == $1.used ? $0.label < $1.label : $0.used > $1.used }
        var stats: [Stat] = []
        if let tier = (user["userTier"] as? [String: Any])?["name"] as? String { stats.append(Stat(label: "Plan", value: tier)) }
        return ProviderStatus(meters: meters, stats: stats, note: meters.isEmpty ? "no quota reported" : nil)
    }
}

// MARK: - OpenCode: spend and tokens from the local SQLite store

enum OpenCodeProvider {
    static func fetch() throws -> ProviderStatus {
        let path = home.appendingPathComponent(".local/share/opencode/opencode.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw MeterError("no opencode.db")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)

        // OpenCode 2.x keeps messages in session_message (type column, model at $.model.id);
        // older versions used message (role in the JSON, model at $.modelID). Both tables can
        // exist with overlapping dates, so read only the newest layout to avoid double counting.
        func hasTable(_ name: String) -> Bool {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            return sqlite3_step(stmt) == SQLITE_ROW
        }
        let table: String, filter: String, modelPath: String
        if hasTable("session_message") {
            (table, filter, modelPath) = ("session_message", "type IN ('assistant','compaction')", "$.model.id")
        } else if hasTable("message") {
            (table, filter, modelPath) = ("message", "json_extract(data,'$.role') = 'assistant'", "$.modelID")
        } else {
            throw MeterError("unknown opencode.db layout, update AI Meter")
        }

        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: Date())
        let weekAgo = cal.date(byAdding: .day, value: -6, to: startOfDay)!
        let monthAgo = cal.date(byAdding: .day, value: -29, to: startOfDay)!

        func sum(since: Date) throws -> (cost: Double, tokens: Int) {
            let sql = """
            SELECT COALESCE(SUM(json_extract(data,'$.cost')),0),
                   COALESCE(SUM(COALESCE(json_extract(data,'$.tokens.input'),0) + COALESCE(json_extract(data,'$.tokens.output'),0)
                     + COALESCE(json_extract(data,'$.tokens.reasoning'),0) + COALESCE(json_extract(data,'$.tokens.cache.read'),0)
                     + COALESCE(json_extract(data,'$.tokens.cache.write'),0)),0)
            FROM \(table) WHERE time_created >= ? AND \(filter)
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw MeterError(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(since.timeIntervalSince1970 * 1000))
            guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0) }
            return (sqlite3_column_double(stmt, 0), Int(sqlite3_column_int64(stmt, 1)))
        }

        func topModel(since: Date) -> String? {
            let sql = """
            SELECT json_extract(data,'\(modelPath)'), COUNT(*) c FROM \(table)
            WHERE time_created >= ? AND \(filter) AND json_extract(data,'\(modelPath)') IS NOT NULL
            GROUP BY 1 ORDER BY c DESC LIMIT 1
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(since.timeIntervalSince1970 * 1000))
            guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: c)
        }

        let today = try sum(since: startOfDay)
        let week = try sum(since: weekAgo)
        let month = try sum(since: monthAgo)
        var stats = [
            Stat(label: "Today", value: "\(Fmt.dollars(today.cost)) · \(Fmt.tokens(today.tokens)) tok"),
            Stat(label: "7 days", value: "\(Fmt.dollars(week.cost)) · \(Fmt.tokens(week.tokens)) tok"),
            Stat(label: "30 days", value: "\(Fmt.dollars(month.cost)) · \(Fmt.tokens(month.tokens)) tok"),
        ]
        if let m = topModel(since: weekAgo) { stats.append(Stat(label: "Top model", value: m)) }
        return ProviderStatus(meters: [], stats: stats, note: nil)
    }
}
