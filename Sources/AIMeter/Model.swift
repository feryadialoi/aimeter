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

    /// Desktop apps whose icon represents this tool, first match wins.
    private var iconApps: [String] {
        switch self {
        case .claude: ["Claude.app"]
        case .codex: ["Codex.app", "ChatGPT.app"]
        case .antigravity: ["Antigravity.app"]
        case .opencode: ["OpenCode.app"]
        }
    }

    /// The tool's real app icon, read from the installed app. Nil falls back to `symbol`.
    @MainActor var appIcon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        let dirs = ["/Applications", home.appendingPathComponent("Applications").path]
        let path = iconApps.lazy
            .flatMap { app in dirs.map { "\($0)/\(app)" } }
            .first { FileManager.default.fileExists(atPath: $0) }
        let icon = path.map { NSWorkspace.shared.icon(forFile: $0) }
        Self.iconCache[self] = icon
        return icon
    }

    @MainActor private static var iconCache: [ProviderKind: NSImage?] = [:]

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

@MainActor
final class Store: ObservableObject {
    @Published var results: [ProviderKind: Result<ProviderStatus, Error>] = [:]
    @Published var loading = false
    @Published var updated: Date?
    /// Providers that get a card, re-checked on every refresh.
    @Published var kinds: [ProviderKind] = ProviderKind.installed

    private var timer: Timer?

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        kinds = ProviderKind.installed
        let kinds = kinds
        Task {
            await withTaskGroup(of: (ProviderKind, Result<ProviderStatus, Error>).self) { group in
                for kind in kinds {
                    group.addTask { (kind, await kind.fetch()) }
                }
                for await (kind, result) in group {
                    self.results[kind] = result
                }
            }
            self.updated = Date()
            self.loading = false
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
