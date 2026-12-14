// Notebook theme: handwritten note on lined paper, pencil-hatched bars.

import SwiftUI
import AppKit

enum NB {
    static let paper = Color(hex: 0xF7F2E6)
    static let rule = Color(hex: 0x9DB4D3).opacity(0.28)
    static let margin = Color(hex: 0xE58A8A).opacity(0.45)
    static let ink = Color(hex: 0x24304A)       // navy fountain-pen ink
    static let pencil = Color(hex: 0x8C8676)    // soft graphite
    static let redPen = Color(hex: 0xD2463C)
    static let marker = Color(hex: 0xE08A1E)

    static func level(_ p: Double?) -> Color {
        guard let p else { return pencil }
        if p >= 90 { return redPen }
        if p >= 70 { return marker }
        return ink
    }

    static func hand(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Noteworthy-Bold" : "Noteworthy-Light", size: size)
    }
}

// MARK: - Hand-drawn pieces

/// Tiny deterministic random numbers so each sketch looks the same on every redraw.
struct Wobble {
    var state: UInt64
    init(_ seed: String) { state = UInt64(truncatingIfNeeded: seed.hashValue == 0 ? 7 : abs(seed.utf8.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1) })) | 1 }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) % 1000) / 1000   // 0..1
    }
    mutating func j(_ amount: CGFloat) -> CGFloat { (next() - 0.5) * 2 * amount }
}

/// A slightly wobbly pen line from a to b.
func sketchLine(_ a: CGPoint, _ b: CGPoint, _ w: inout Wobble, amount: CGFloat = 0.7) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: a.x + w.j(amount), y: a.y + w.j(amount)))
    let mid = CGPoint(x: (a.x + b.x) / 2 + w.j(amount), y: (a.y + b.y) / 2 + w.j(amount * 1.4))
    p.addQuadCurve(to: CGPoint(x: b.x + w.j(amount), y: b.y + w.j(amount)), control: mid)
    return p
}

/// Pencil box, hatched in ink up to the value.
struct SketchBar: View {
    let value: Double?
    let seed: String

    var body: some View {
        Canvas { ctx, size in
            var w = Wobble(seed)
            let W = size.width, H = size.height
            // box outline, drawn twice like a quick pencil sketch
            for pass in 0..<2 {
                let o: CGFloat = pass == 0 ? 0 : 0.5
                let corners = [CGPoint(x: 1, y: 1 + o), CGPoint(x: W - 1, y: 1), CGPoint(x: W - 1 - o, y: H - 1), CGPoint(x: 1 + o, y: H - 1)]
                for i in 0..<4 {
                    ctx.stroke(sketchLine(corners[i], corners[(i + 1) % 4], &w, amount: 0.5),
                               with: .color(NB.pencil.opacity(pass == 0 ? 0.7 : 0.35)), lineWidth: 0.9)
                }
            }
            // hatching
            guard let v = value, v > 0 else { return }
            let fill = max(3, (W - 3) * CGFloat(min(100, v) / 100))
            ctx.clip(to: Path(CGRect(x: 1.5, y: 1.5, width: fill, height: H - 3)))
            var x: CGFloat = -H
            while x < fill + H {
                ctx.stroke(sketchLine(CGPoint(x: x, y: H), CGPoint(x: x + H * 0.9, y: 0), &w, amount: 0.35),
                           with: .color(NB.level(v).opacity(0.85)), lineWidth: 1.25)
                x += 2.6
            }
        }
        .frame(height: 9)
    }
}

/// A hand-drawn squiggle underline.
struct Squiggle: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height / 2))
            var x: CGFloat = 0
            var up = true
            while x < size.width {
                p.addQuadCurve(to: CGPoint(x: x + 6, y: size.height / 2),
                               control: CGPoint(x: x + 3, y: up ? 0 : size.height))
                x += 6
                up.toggle()
            }
            ctx.stroke(p, with: .color(NB.redPen.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .frame(width: 60, height: 4)
    }
}

/// Lined notebook paper with a red margin.
struct Paper: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(NB.paper))
            var y: CGFloat = 30
            while y < size.height {
                var l = Path()
                l.move(to: CGPoint(x: 0, y: y))
                l.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(l, with: .color(NB.rule), lineWidth: 0.6)
                y += 24
            }
            var m = Path()
            m.move(to: CGPoint(x: 18, y: 0))
            m.addLine(to: CGPoint(x: 18, y: size.height))
            ctx.stroke(m, with: .color(NB.margin), lineWidth: 0.8)
        }
    }
}

// MARK: - Views

struct NBLimitRow: View {
    let w: UsageWindow
    let seed: String
    var body: some View {
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "week")
                .font(NB.hand(12))
                .foregroundStyle(NB.pencil)
                .frame(width: 34, alignment: .leading)
            SketchBar(value: w.used, seed: seed + w.label)
            Text(w.used == nil ? "–" : "\(pct(w.used))%")
                .font(NB.hand(14, bold: true))
                .foregroundStyle(NB.level(w.used))
                .frame(width: 40, alignment: .trailing)
            Text(resetLabel(w.resetsAt))
                .font(NB.hand(11))
                .foregroundStyle(NB.pencil)
                .lineLimit(1).fixedSize()
                .frame(width: 74, alignment: .trailing)
        }
        .help(fullDate(w.resetsAt))
    }
}

struct NBToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.name)
                    .font(NB.hand(17, bold: true))
                    .foregroundStyle(NB.ink)
                Spacer()
                if let t = p.today {
                    Text("today \(pct(t))%")
                        .font(NB.hand(12))
                        .foregroundStyle(NB.pencil)
                        .help("Share of your weekly limit used since midnight")
                }
            }
            if p.windows.isEmpty {
                Text(p.note ?? "no data yet").font(NB.hand(12)).foregroundStyle(NB.pencil)
            }
            ForEach(p.windows) { w in
                if w.startsGroup, let g = w.group {
                    Text(g).font(NB.hand(12)).foregroundStyle(NB.pencil).padding(.top, 2)
                }
                NBLimitRow(w: w, seed: p.id + (w.group ?? ""))
            }
        }
    }
}

struct NotebookPanel: View {
    @EnvironmentObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("headroom")
                    .font(NB.hand(13, bold: true))
                    .foregroundStyle(NB.redPen.opacity(0.85))
                Squiggle().padding(.top, 1)
            }
            .padding(.leading, 30).padding(.top, 12).padding(.bottom, 8)

            VStack(spacing: 14) { ForEach(store.providers) { NBToolRow(p: $0) } }
                .padding(.leading, 30).padding(.trailing, 18).padding(.bottom, 14)

            Footer(font: NB.hand(11.5), color: NB.pencil, lowercase: true)
            .padding(.leading, 30).padding(.trailing, 18).padding(.vertical, 10)
        }
        .frame(width: 320)
        .background(Paper())
        .environment(\.colorScheme, .light)
    }
}

