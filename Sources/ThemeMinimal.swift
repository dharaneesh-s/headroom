// Minimal theme: dark glass, monochrome, one quiet accent that warms up near a limit.

import SwiftUI
import AppKit

enum MN {
    static let bg = Color(hex: 0x141518)
    static let text = Color.white.opacity(0.94)
    static let dim = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.46)
    static let track = Color.white.opacity(0.09)
    static let accent = Color(hex: 0x9DB3FF)   // Headroom's signature periwinkle

    /// Calm periwinkle that gets stronger with use; amber at 70%, red at 90%.
    static func level(_ p: Double?) -> Color {
        guard let p else { return faint }
        if p >= 90 { return Color(hex: 0xFF6B6B) }
        if p >= 70 { return Color(hex: 0xF5B547) }
        return accent.opacity(0.55 + 0.45 * min(1, p / 70))
    }
}

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct MNBar: View {
    let value: Double?
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(MN.track)
                if let v = value, v > 0 {
                    Capsule().fill(MN.level(v))
                        .frame(width: max(3, w * CGFloat(min(100, v) / 100)))
                }
                // the "headroom" mark at 80%
                Rectangle().fill(Color.white.opacity(0.22)).frame(width: 1, height: 7).offset(x: w * 0.8)
            }
        }
        .frame(height: 3)
    }
}

struct MNLimitRow: View {
    let w: UsageWindow
    var body: some View {
        let zero = (w.used ?? 0) < 0.5
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "week")
                .foregroundStyle(MN.dim)
                .frame(width: 30, alignment: .leading)
            MNBar(value: w.used)
            Text(w.used == nil ? "–" : "\(pct(w.used))%")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(zero ? MN.faint : ((w.used ?? 0) >= 70 ? MN.level(w.used) : MN.text))
                .frame(width: 36, alignment: .trailing)
            HStack(spacing: 3) {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 8, weight: .semibold))
                Text(resetLabel(w.resetsAt))
            }
            .foregroundStyle(MN.faint)
            .lineLimit(1).fixedSize()
            .frame(width: 78, alignment: .trailing)
            .opacity(w.resetsAt == nil ? 0 : 1)
        }
        .font(.system(size: 10.5).monospacedDigit())
        .opacity(zero ? 0.75 : 1)
        .help(fullDate(w.resetsAt))
    }
}

struct MNToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(shortCodes[p.id] ?? p.short)
                    .font(.system(size: 8.5, weight: .semibold)).tracking(0.4)
                    .foregroundStyle(MN.faint)
                Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(MN.text)
                Spacer()
                if let t = p.today {
                    Text("today \(pct(t))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(MN.dim)
                        .help("Share of your weekly limit used since midnight")
                }
            }
            if p.windows.isEmpty {
                Text(p.note ?? "No data yet").font(.system(size: 10.5)).foregroundStyle(MN.faint)
            }
            ForEach(p.windows) { w in
                if w.startsGroup, let g = w.group {
                    Text(g).font(.system(size: 10.5, weight: .medium)).foregroundStyle(MN.faint).padding(.top, 2)
                }
                MNLimitRow(w: w)
            }
        }
    }
}

struct MinimalPanel: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 20) { ForEach(store.providers) { MNToolRow(p: $0) } }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)
            Rectangle().fill(MN.track).frame(height: 1)
            Footer(font: .system(size: 10.5), color: MN.faint, lowercase: false)
                .padding(.horizontal, 18).padding(.vertical, 11)
        }
        .frame(width: 320)
        .background {
            if snapshotMode { MN.bg } else { ZStack { Glass(); MN.bg.opacity(0.35) } }
        }
        .environment(\.colorScheme, .dark)
    }
}
