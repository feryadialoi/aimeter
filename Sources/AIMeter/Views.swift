import AppKit
import SwiftUI

struct FrostedGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct MeterView: View {
    @EnvironmentObject var store: Store
    @AppStorage("pinned") var pinned = true
    /// Plain State storage: the @State macro needs a plugin the Command Line Tools do not ship.
    private let showingProviders = State(initialValue: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(store.kinds) { kind in
                ProviderCard(kind: kind, result: store.results[kind])
            }
            if store.kinds.isEmpty {
                Text(ProviderKind.installed.isEmpty
                     ? "No Claude, Codex, Antigravity or OpenCode found on this Mac."
                     : "All providers are hidden. Use the sliders button to show them.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(width: 300)
        .background(FrostedGlass().ignoresSafeArea())
        .onChange(of: pinned) { _, v in NSApp.windows.first { $0 is MeterWindow }?.level = v ? .floating : .normal }
    }

    /// Show or hide each provider. Tools that are not installed are listed but disabled.
    /// A popover rather than a Menu: a Menu closes on every click, so toggling several
    /// providers meant reopening it each time. The popover stays open until clicked outside.
    private var providerMenu: some View {
        IconButton(symbol: "slider.horizontal.3", help: "Show or hide providers") { showingProviders.wrappedValue.toggle() }
            .popover(isPresented: showingProviders.projectedValue, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Show").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(ProviderKind.allCases) { kind in
                        Toggle(kind.isInstalled ? kind.title : "\(kind.title) (not installed)", isOn: Binding(
                            get: { store.isVisible(kind) },
                            set: { store.setVisible(kind, $0) }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(!kind.isInstalled)
                    }
                }
                .padding(12)
            }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(nsImage: MenuIcon.image(used: store.highestUsed))
                .renderingMode(.template)
                .foregroundStyle(.secondary)
            Text("AI Meter").font(.system(size: 13, weight: .semibold))
            Spacer()
            if let u = store.updated {
                Text(u, style: .time).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            if store.loading {
                // The system spinner animates only itself; a repeatForever rotation also animated
                // layout changes, which made the button drift up and down while refreshing.
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 20, height: 20)
            } else {
                IconButton(symbol: "arrow.clockwise", help: "Refresh") { store.refresh() }
            }
            providerMenu
            IconButton(symbol: pinned ? "pin.fill" : "pin", help: "Keep on top") { pinned.toggle() }
            IconButton(symbol: "xmark", help: "Hide") { NSApp.windows.first { $0 is MeterWindow }?.orderOut(nil) }
        }
        .padding(.leading, 4)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

struct ProviderCard: View {
    let kind: ProviderKind
    let result: Result<ProviderStatus, Error>?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let icon = kind.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)
                        // App icons carry transparent padding; trim it so the glyph lines up with the title.
                        .padding(-2)
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(kind.tint.gradient))
                }
                Text(kind.title).font(.system(size: 12, weight: .semibold))
                Spacer()
                if case .success(let s) = result, let top = s.meters.map(\.used).max() {
                    Text("\(Int((top * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(level(top))
                }
            }
            content
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    @ViewBuilder private var content: some View {
        switch result {
        case nil:
            Text("Loading…").font(.system(size: 11)).foregroundStyle(.tertiary)
        case .failure(let e):
            Label(e.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        case .success(let s):
            ForEach(s.meters) { MeterRow(meter: $0, tint: kind.tint) }
            if !s.stats.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(s.stats) { st in
                        HStack {
                            Text(st.label).foregroundStyle(.secondary)
                            Spacer()
                            Text(st.value).monospacedDigit().lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11))
                    }
                }
            }
            if let note = s.note {
                Text(note).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
    }
}

struct MeterRow: View {
    let meter: Meter
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(meter.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let r = Fmt.until(meter.resetsAt) {
                    Text(r).font(.system(size: 10).monospacedDigit()).foregroundStyle(.tertiary)
                }
                Text("\(Int((meter.used * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .frame(minWidth: 32, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.1))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * min(1, max(0, meter.used))))
                }
            }
            .frame(height: 5)
        }
    }
}

private func level(_ used: Double) -> Color {
    used >= 0.9 ? .red : used >= 0.7 ? .orange : .green
}
