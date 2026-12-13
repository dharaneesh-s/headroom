// Rain theme: glowing green terminal over falling code rain.
// The rain is drawn here from scratch (random half-width katakana + digits), dimmed behind
// the numbers so they stay readable. It only animates while the panel is open.

import SwiftUI
import AppKit

enum MX {
    static let bg = Color.black
    static let green = Color(hex: 0x00FF41)
    static let mid = Color(hex: 0x00C832)
    static let dark = Color(hex: 0x0A5C1E)
    static let head = Color(hex: 0xD8FFE0)

    static func level(_ p: Double?) -> Color {
        guard let p else { return dark }
        if p >= 90 { return Color(hex: 0xFF3B3B) }
        if p >= 70 { return Color(hex: 0xFFD23F) }
        return green
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension View {
    /// Phosphor glow.
    func glow(_ c: Color, _ r: CGFloat = 4) -> some View {
        shadow(color: c.opacity(0.9), radius: r / 2).shadow(color: c.opacity(0.5), radius: r)
    }
}

// MARK: Rain

private let rainChars: [Character] = Array("ｦｱｳｴｵｶｷｹｺｻｼｽｾｿﾀﾂﾃﾅﾆﾇﾈﾊﾋﾎﾏﾐﾑﾒﾓﾔﾕﾗﾘﾜ012345789Z:.=*+-<>¦")

private func hash(_ a: Int, _ b: Int, _ c: Int = 0) -> Int {
    var h = UInt64(bitPattern: Int64(a &* 73856093 ^ b &* 19349663 ^ c &* 83492791))
    h ^= h >> 33; h = h &* 0xff51afd7ed558ccd; h ^= h >> 33
    return Int(h % 1_000_000)
}

struct CodeRain: View {
    var body: some View {
        if snapshotMode {
            RainCanvas(t: 7.3)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 20)) { tl in
                RainCanvas(t: tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
            }
        }
    }
}

struct RainCanvas: View {
    let t: Double
    var body: some View {
        Canvas { ctx, size in
            let cw: CGFloat = 12, ch: CGFloat = 13
            let cols = Int(size.width / cw) + 1
            let rows = Int(size.height / ch)
            for i in 0..<cols {
                let speed = 4 + Double(hash(i, 1) % 70) / 10          // rows per second
                let trail = 6 + hash(i, 2) % 16
                let span = rows + trail + hash(i, 3) % 20
                let headRow = Int(t * speed + Double(hash(i, 4) % 500)) % span
                for k in 0..<trail {
                    let r = headRow - k
                    guard r >= 0, r < rows else { continue }
                    // characters flicker to a new glyph now and then
                    let flick = Int(t * (1 + Double(hash(i, r) % 4)))
                    let c = rainChars[hash(i, r, flick) % rainChars.count]
                    let color: Color = k == 0 ? MX.head : (k < 3 ? MX.green : MX.mid)
                    let alpha = k == 0 ? 0.9 : 0.75 * (1 - Double(k) / Double(trail))
                    ctx.draw(Text(String(c)).font(.system(size: 11, design: .monospaced)).foregroundColor(color.opacity(alpha)),
                             at: CGPoint(x: CGFloat(i) * cw + cw / 2, y: CGFloat(r) * ch + ch / 2))
                }
            }
        }
    }
}

// MARK: Rows

/// Text bar: ████████░░░░░░░░ (16 cells)
func blockBar(_ v: Double?) -> (String, String) {
    let n = 16
    let lit = min(n, Int(((v ?? 0) / 100 * Double(n)).rounded()))
    return (String(repeating: "█", count: lit), String(repeating: "░", count: n - lit))
}

struct MXLimitRow: View {
    let w: UsageWindow
    var body: some View {
        let bar = blockBar(w.used)
        let c = MX.level(w.used)
        HStack(spacing: 8) {
            Text(w.label == "5 hour" ? "5H" : "WK").foregroundStyle(MX.mid)
                .frame(width: 18, alignment: .leading)
            (Text(bar.0).foregroundColor(c) + Text(bar.1).foregroundColor(MX.dark))
                .glow(c, 3)
            Text(w.used == nil ? " --" : String(format: "%3d%%", Int((w.used ?? 0).rounded())))
                .font(MX.mono(12, .bold))
                .foregroundStyle(c)
                .glow(c, 4)
            Spacer(minLength: 0)
            Text(w.resetsAt == nil ? "" : "T-\(resetLabel(w.resetsAt).uppercased())")
                .foregroundStyle(MX.mid)
                .lineLimit(1).fixedSize()
        }
        .font(MX.mono(10.5))
        .help(fullDate(w.resetsAt))
    }
}

struct MXToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("> \(p.name.uppercased())")
                    .font(MX.mono(13, .bold))
                    .foregroundStyle(MX.green)
                    .glow(MX.green, 6)
                Spacer()
                if let t = p.today {
                    Text("TODAY \(pct(t))%")
                        .font(MX.mono(10.5))
                        .foregroundStyle(MX.mid)
                }
            }
            if p.windows.isEmpty {
                Text("// \(p.note?.uppercased() ?? "NO SIGNAL")").font(MX.mono(10)).foregroundStyle(MX.mid)
            }
            ForEach(p.windows) { MXLimitRow(w: $0) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.66)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(MX.dark.opacity(0.9), lineWidth: 1))
    }
}

struct MatrixPanel: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("HEADROOM").foregroundStyle(MX.green).glow(MX.green, 6)
                Text(" :: LIMIT MONITOR").foregroundStyle(MX.mid)
                Spacer()
                Text(store.loading ? "SYNC…" : "● LIVE").foregroundStyle(MX.green).glow(MX.green, 4)
            }
            .font(MX.mono(11, .bold))
            .padding(8)
            .background(Color.black.opacity(0.72))
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)

            VStack(spacing: 10) { ForEach(store.providers) { MXToolRow(p: $0) } }
                .padding(.horizontal, 14)

            Footer(font: MX.mono(10), color: MX.mid, lowercase: true)
                .padding(8)
                .background(Color.black.opacity(0.72))
                .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .frame(width: 350)
        .background {
            ZStack {
                MX.bg
                CodeRain().opacity(0.7)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}
