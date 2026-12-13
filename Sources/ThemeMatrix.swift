// Matrix theme: a restrained phosphor terminal. Soft green on near-black, monospace,
// segmented bars. No falling code, no flicker, no animation.

import SwiftUI
import AppKit

enum MX {
    static let bg = Color(hex: 0x070B08)
    static let line = Color(hex: 0x1A2B1E)
    static let text = Color(hex: 0xD4E8D8)
    static let muted = Color(hex: 0x7FA08A)
    static let faint = Color(hex: 0x4E6B57)
    static let cell = Color(hex: 0x14221A)
    static let green = Color(hex: 0x4FD477)

    static func level(_ p: Double?) -> Color {
        guard let p else { return faint }
        if p >= 90 { return Color(hex: 0xF07878) }
        if p >= 70 { return Color(hex: 0xE8B85A) }
        return green
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// 20 terminal cells; each lit cell is 5%.
struct MXBar: View {
    let value: Double?
    var body: some View {
        let lit = Int(((value ?? 0) / 5).rounded(.up))
        HStack(spacing: 2) {
            ForEach(0..<20, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < lit ? MX.level(value) : MX.cell)
                    .opacity(i < lit ? 0.55 + 0.45 * Double(i + 1) / Double(max(lit, 1)) : 1)
            }
        }
        .frame(height: 7)
    }
}

struct MXLimitRow: View {
    let w: UsageWindow
    var body: some View {
        let zero = (w.used ?? 0) < 0.5
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "wk")
                .foregroundStyle(MX.muted)
                .frame(width: 20, alignment: .leading)
            MXBar(value: w.used)
            Text(w.used == nil ? "--" : String(format: "%3d%%", Int((w.used ?? 0).rounded())))
                .font(MX.mono(11.5, .semibold))
                .foregroundStyle(zero ? MX.faint : MX.level(w.used))
                .frame(width: 40, alignment: .trailing)
            Text(resetLabel(w.resetsAt))
                .foregroundStyle(MX.faint)
                .lineLimit(1).fixedSize()
                .frame(width: 84, alignment: .trailing)
        }
        .font(MX.mono(10.5))
        .help(fullDate(w.resetsAt))
    }
}

struct MXToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("> \(p.name.lowercased())")
                    .font(MX.mono(12.5, .semibold))
                    .foregroundStyle(MX.text)
                Spacer()
                if let t = p.today {
                    Text("today \(pct(t))%")
                        .font(MX.mono(10.5))
                        .foregroundStyle(MX.muted)
                        .help("Share of your weekly limit used since midnight")
                }
            }
            if p.windows.isEmpty {
                Text(p.note?.lowercased() ?? "no data yet").font(MX.mono(10.5)).foregroundStyle(MX.faint)
            }
            ForEach(p.windows) { MXLimitRow(w: $0) }
        }
    }
}

struct MatrixPanel: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("headroom").foregroundStyle(MX.green)
                Text(" ~ limits").foregroundStyle(MX.faint)
                Text(" ▍").foregroundStyle(MX.green.opacity(0.8))
            }
            .font(MX.mono(11, .medium))
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 12)

            Rectangle().fill(MX.line).frame(height: 1)

            VStack(spacing: 18) { ForEach(store.providers) { MXToolRow(p: $0) } }
                .padding(.horizontal, 18).padding(.vertical, 16)

            Rectangle().fill(MX.line).frame(height: 1)
            Footer(font: MX.mono(10), color: MX.faint, lowercase: true)
                .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 340)
        .background(MX.bg)
        .environment(\.colorScheme, .dark)
    }
}
