import AppKit
import Foundation
import SwiftUI

/// One usage bar: how much of a limit window is used.
struct Meter: Identifiable, Hashable {
    var id: String { label }
    let label: String
    /// 0...1 of the limit consumed.
    let used: Double
    let resetsAt: Date?
}

/// One small "key: value" line under the bars.
struct Stat: Identifiable, Hashable {
    var id: String { label }
    let label: String
    let value: String
}

struct ProviderStatus {
    let meters: [Meter]
    let stats: [Stat]
    let note: String?

    static let empty = ProviderStatus(meters: [], stats: [], note: nil)
}

enum ProviderKind: String, CaseIterable, Identifiable {
    case claude, codex, antigravity, opencode
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        }
    }

    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "arrow.up.circle"
        case .opencode: "terminal"
        }
    }

    /// The tool's brand icon, shipped in the app bundle so it shows even when only the CLI is installed.
    /// Nil (for example in a `swift run` dev build) falls back to `symbol`.
    @MainActor var appIcon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        let icon = Bundle.main.url(forResource: rawValue, withExtension: "png", subdirectory: "icons")
            .flatMap(NSImage.init(contentsOf:))
        Self.iconCache[self] = icon
        return icon
    }

    @MainActor private static var iconCache: [ProviderKind: NSImage?] = [:]

    /// Shortest time between two fetches. The Claude usage endpoint rate limits hard.
    var minInterval: TimeInterval {
        switch self {
        case .claude: 300
        case .antigravity: 120
        case .codex, .opencode: 0
        }
    }

    var tint: Color {
        switch self {
        case .claude: Color(red: 0.851, green: 0.467, blue: 0.341)   // Claude orange #D97757
        case .codex: .primary                                        // OpenAI monochrome: black in light, white in dark
        case .antigravity: Color(red: 0.259, green: 0.522, blue: 0.957) // Google blue #4285F4
        case .opencode: Color(red: 0.35, green: 0.78, blue: 0.62)
        }
    }

    /// True when the tool has left its data on this Mac. A tool that is installed but
    /// fails (logged out, IDE closed) still gets a card so the reason is visible.
    var isInstalled: Bool {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: home.appendingPathComponent(path).path) }
        switch self {
        case .claude: return exists(".claude")
        case .codex: return exists(".codex/sessions")
        case .antigravity:
            return fm.fileExists(atPath: "/Applications/Antigravity.app")
                || exists("Applications/Antigravity.app")
        case .opencode: return exists(".local/share/opencode/opencode.db")
        }
    }

    static var installed: [ProviderKind] { allCases.filter(\.isInstalled) }

    func fetch() async -> Result<ProviderStatus, Error> {
        do {
            switch self {
            case .claude: return .success(try await ClaudeProvider.fetch())
            case .codex: return .success(try CodexProvider.fetch())
            case .antigravity: return .success(try await AntigravityProvider.fetch())
            case .opencode: return .success(try OpenCodeProvider.fetch())
            }
        } catch {
            return .failure(error)
        }
    }
}

struct MeterError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// HTTP 429: wait at least `retryAfter` seconds before asking again.
struct RateLimited: LocalizedError {
    let retryAfter: TimeInterval
    var errorDescription: String? { "rate limited" }
}

@MainActor
final class Store: ObservableObject {
    @Published var results: [ProviderKind: Result<ProviderStatus, Error>] = [:]
    @Published var loading = false
    @Published var updated: Date?
    /// Providers the user switched off. Saved across launches.
    @Published private(set) var hidden: Set<ProviderKind> = Store.loadHidden()
    /// Providers that get a card: installed and not hidden, re-checked on every refresh.
    @Published var kinds: [ProviderKind] = []

    init() { kinds = visibleKinds() }

    private static let hiddenKey = "hiddenProviders"

    private static func loadHidden() -> Set<ProviderKind> {
        let raw = UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []
        return Set(raw.compactMap(ProviderKind.init(rawValue:)))
    }

    private func visibleKinds() -> [ProviderKind] {
        ProviderKind.installed.filter { !hidden.contains($0) }
    }

    func isVisible(_ kind: ProviderKind) -> Bool { !hidden.contains(kind) }

    func setVisible(_ kind: ProviderKind, _ visible: Bool) {
        if visible { hidden.remove(kind) } else { hidden.insert(kind) }
        UserDefaults.standard.set(hidden.map(\.rawValue).sorted(), forKey: Self.hiddenKey)
        kinds = visibleKinds()
        if visible { refresh() }
    }

    /// Highest usage across every shown limit, or nil before any data arrives.
    var highestUsed: Double? {
        kinds.compactMap { kind -> Double? in
            guard case .success(let s) = results[kind] else { return nil }
            return s.meters.map(\.used).max()
        }.max()
    }

    /// Last successful result per provider, shown (marked stale) when a later fetch fails.
    private var lastGood: [ProviderKind: (status: ProviderStatus, at: Date)] = [:]
    /// A provider is not fetched again before this time (min interval or rate limit back-off).
    private var nextFetch: [ProviderKind: Date] = [:]
    private var timer: Timer?

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        kinds = visibleKinds()
        let now = Date()
        let due = kinds.filter { (nextFetch[$0] ?? .distantPast) <= now }
        Task {
            await withTaskGroup(of: (ProviderKind, Result<ProviderStatus, Error>).self) { group in
                for kind in due {
                    group.addTask { (kind, await kind.fetch()) }
                }
                for await (kind, result) in group {
                    self.record(kind, result)
                }
            }
            self.updated = Date()
            self.loading = false
        }
    }

    private func record(_ kind: ProviderKind, _ result: Result<ProviderStatus, Error>) {
        let now = Date()
        switch result {
        case .success(let status):
            lastGood[kind] = (status, now)
            nextFetch[kind] = now + kind.minInterval
            results[kind] = result
        case .failure(let error):
            let wait = (error as? RateLimited).map { max($0.retryAfter, 600) } ?? kind.minInterval
            nextFetch[kind] = now + wait
            guard let good = lastGood[kind] else {
                results[kind] = result
                return
            }
            let age = RelativeDateTimeFormatter().localizedString(for: good.at, relativeTo: now)
            let note = "\(error.localizedDescription), showing data from \(age)"
            results[kind] = .success(ProviderStatus(meters: good.status.meters, stats: good.status.stats, note: note))
        }
    }
}

// MARK: - Formatting helpers

enum Fmt {
    static func until(_ date: Date?) -> String? {
        guard let date else { return nil }
        let s = Int(date.timeIntervalSinceNow)
        if s <= 0 { return "resetting" }
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        if v >= 1_000_000_000 { return String(format: "%.1fB", v / 1e9) }
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1e6) }
        if v >= 1_000 { return String(format: "%.1fK", v / 1e3) }
        return "\(n)"
    }

    static func dollars(_ v: Double) -> String { String(format: "$%.2f", v) }

    /// Parses ISO 8601 with or without fractional seconds of any length.
    static func isoDate(_ s: String?) -> Date? {
        guard var s else { return nil }
        if let dot = s.firstIndex(of: ".") {
            let tail = s[dot...].drop(while: { $0 == "." || $0.isNumber })
            s = String(s[..<dot]) + tail
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 300: "5h"
        case 10080: "Weekly"
        case 43200: "Monthly"
        case let m where m % 1440 == 0: "\(m / 1440)d"
        case let m: "\(m / 60)h"
        }
    }
}

let home = FileManager.default.homeDirectoryForCurrentUser
