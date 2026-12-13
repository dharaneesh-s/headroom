// Headroom — a tiny menu bar meter for AI coding tool limits.
// Reads local data only (plus Antigravity's own quota endpoint via `agy usage`).
// Never sends prompts, never spends tokens.

import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Model

struct UsageWindow: Identifiable {
    let id = UUID()
    let label: String
    let used: Double?      // percent 0–100
    let resetsAt: Date?
}

struct Provider: Identifiable {
    let id: String
    let name: String
    let short: String
    let accent: Color
    var windows: [UsageWindow] = []
    var updated: Date? = nil
    var note: String? = nil
    var today: Double? = nil   // weekly % used since midnight

    var worst: Double? { windows.compactMap(\.used).max() }
}

// MARK: - Readers

enum Readers {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let cacheDir = home + "/.cache/headroom"

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber {
            let d = n.doubleValue
            return Date(timeIntervalSince1970: d > 1e12 ? d / 1000 : d)
        }
        if let s = v as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        return nil
    }

    static func mtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    static func json(_ path: String) -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// A window whose reset time has passed is empty again.
    static func window(_ label: String, _ used: Double?, _ reset: Date?) -> UsageWindow {
        if let r = reset, r < Date() { return UsageWindow(label: label, used: 0, resetsAt: nil) }
        return UsageWindow(label: label, used: used, resetsAt: reset)
    }

    // Claude Code: cached by hooks/claude-statusline.sh from the status line feed.
    static func claude() -> Provider {
        var p = Provider(id: "claude", name: "Claude", short: "CL", accent: Color(hex: 0xB79CFF))
        let path = cacheDir + "/claude.json"
        guard let obj = json(path), let rl = obj["rate_limits"] as? [String: Any] else {
            p.note = "Open a Claude Code session to start tracking"
            return p
        }
        for (key, label) in [("five_hour", "5 hour"), ("seven_day", "Week")] {
            guard let b = rl[key] as? [String: Any] else { continue }
            p.windows.append(window(label, num(b["used_percentage"]), date(b["resets_at"])))
        }
        p.updated = mtime(path)
        return p
    }

    // Codex: rate limit snapshots inside ~/.codex/sessions/**/*.jsonl
    static func codex() -> Provider {
        var p = Provider(id: "codex", name: "Codex", short: "CX", accent: Color(hex: 0x6FD3FF))
        let root = home + "/.codex/sessions"
        var files: [(String, Date)] = []
        if let e = FileManager.default.enumerator(atPath: root) {
            for case let rel as String in e where rel.hasSuffix(".jsonl") {
                let full = root + "/" + rel
                if let m = mtime(full) { files.append((full, m)) }
            }
        }
        for (file, modified) in files.sorted(by: { $0.1 > $1.1 }).prefix(5) {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data),
                      let rl = findDict(obj, key: "rate_limits") else { continue }
                for (key, fallback) in [("primary", "5 hour"), ("secondary", "Week")] {
                    guard let b = rl[key] as? [String: Any] else { continue }
                    var reset = date(b["resets_at"])
                    if reset == nil, let secs = num(b["resets_in_seconds"]) {
                        reset = modified.addingTimeInterval(secs)
                    }
                    let mins = num(b["window_minutes"])
                    let label = mins == 300 ? "5 hour" : mins == 10080 ? "Week" : fallback
                    p.windows.append(window(label, num(b["used_percent"]), reset))
                }
                p.updated = modified
                return p
            }
        }
        p.note = "No Codex sessions found yet"
        return p
    }

    static func findDict(_ o: Any, key: String) -> [String: Any]? {
        if let d = o as? [String: Any] {
            if let hit = d[key] as? [String: Any] { return hit }
            for v in d.values { if let r = findDict(v, key: key) { return r } }
        } else if let a = o as? [Any] {
            for v in a { if let r = findDict(v, key: key) { return r } }
        }
        return nil
    }

    // Antigravity: `agy usage --json` (quota lookup, zero tokens). Cached 5 minutes.
    static func antigravity() -> Provider {
        var p = Provider(id: "agy", name: "Antigravity", short: "AG", accent: Color(hex: 0xFFC46B))
        let cache = cacheDir + "/agy.json"
        var obj: [String: Any]? = nil
        if let m = mtime(cache), Date().timeIntervalSince(m) < 300 { obj = json(cache) }
        if obj == nil, let fresh = runAgy() {
            try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: cache, contents: fresh)
            obj = (try? JSONSerialization.jsonObject(with: fresh)) as? [String: Any]
        }
        if obj == nil { obj = json(cache) }  // stale is better than nothing
        let groups = ((obj?["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        for g in groups {
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                let label: String
                switch b["window"] as? String {
                case "5h": label = "5 hour"
                case "weekly": label = "Week"
                default: continue
                }
                if seen.contains(label) { continue }
                seen.insert(label)
                let used = num(b["remaining_fraction"]).map { (1 - $0) * 100 }
                p.windows.append(window(label, used, date(b["reset_time"])))
            }
        }
        p.windows.sort { $0.label == "5 hour" && $1.label != "5 hour" }
        p.updated = mtime(cache)
        if p.windows.isEmpty { p.note = "agy not found or not signed in" }
        return p
    }

    static func runAgy() -> Data? {
        let candidates = [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["usage", "--json"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if proc.isRunning { proc.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["command"] != nil else { return nil }
        return data
    }
}

// MARK: - Store

@MainActor
final class UsageStore: ObservableObject {
    @Published var providers: [Provider] = []
    @Published var lastRefresh: Date? = nil
    @Published var loading = false
    private var timer: Timer?

    init(autoRefresh: Bool = true) {
        guard autoRefresh else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            var result = [Readers.claude(), Readers.codex(), Readers.antigravity()]
            Daily.apply(&result)
            let snapshot = result
            await MainActor.run {
                self.providers = snapshot
                self.lastRefresh = Date()
                self.loading = false
            }
        }
    }

    var menuTitle: String {
        if providers.isEmpty { return "…" }
        return providers.map { p in
            p.worst.map { "\(p.short) \(Int($0.rounded()))" } ?? "\(p.short) –"
        }.joined(separator: " · ")
    }

    var worstOverall: Double { providers.compactMap(\.worst).max() ?? 0 }
}

// MARK: - Today

/// "Today" = how much of the weekly limit was used since midnight.
/// Keeps the first weekly reading of each day as a baseline in ~/.cache/headroom/daily.json.
enum Daily {
    static let path = Readers.cacheDir + "/daily.json"

    static func apply(_ ps: inout [Provider]) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: Date())
        var saved = Readers.json(path) ?? [:]
        if saved["day"] as? String != day { saved = ["day": day] }
        var base = saved["base"] as? [String: Double] ?? [:]
        for i in ps.indices {
            guard let week = ps[i].windows.first(where: { $0.label == "Week" })?.used else { continue }
            let id = ps[i].id
            if base[id] == nil || week < base[id]! { base[id] = week }  // first reading today, or the week reset
            ps[i].today = max(0, week - base[id]!)
        }
        saved["base"] = base
        try? FileManager.default.createDirectory(atPath: Readers.cacheDir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: saved) {
            FileManager.default.createFile(atPath: path, contents: d)
        }
    }
}

// MARK: - Theme  (handwritten notebook)

enum Theme {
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

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

var snapshotMode = false

func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))" } ?? "–" }

/// "8m", "3h 12m", or "Tue 2 AM" when more than a day away.
func resetLabel(_ d: Date?) -> String {
    guard let d else { return "" }
    let s = Int(d.timeIntervalSinceNow)
    if s <= 0 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    let f = DateFormatter()
    f.dateFormat = Calendar.current.component(.minute, from: d) == 0 ? "EEE h a" : "EEE h:mm a"
    return f.string(from: d)
}

func fullDate(_ d: Date?) -> String {
    guard let d else { return "" }
    let f = DateFormatter()
    f.dateStyle = .full
    f.timeStyle = .short
    return "Resets " + f.string(from: d)
}

func ago(_ d: Date?) -> String {
    guard let d else { return "never" }
    let s = Int(-d.timeIntervalSinceNow)
    if s < 60 { return "just now" }
    if s < 3600 { return "\(s / 60)m ago" }
    if s < 86400 { return "\(s / 3600)h ago" }
    return "\(s / 86400)d ago"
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
                               with: .color(Theme.pencil.opacity(pass == 0 ? 0.7 : 0.35)), lineWidth: 0.9)
                }
            }
            // hatching
            guard let v = value, v > 0 else { return }
            let fill = max(3, (W - 3) * CGFloat(min(100, v) / 100))
            ctx.clip(to: Path(CGRect(x: 1.5, y: 1.5, width: fill, height: H - 3)))
            var x: CGFloat = -H
            while x < fill + H {
                ctx.stroke(sketchLine(CGPoint(x: x, y: H), CGPoint(x: x + H * 0.9, y: 0), &w, amount: 0.35),
                           with: .color(Theme.level(v).opacity(0.85)), lineWidth: 1.25)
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
            ctx.stroke(p, with: .color(Theme.redPen.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .frame(width: 60, height: 4)
    }
}

/// Lined notebook paper with a red margin.
struct Paper: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.paper))
            var y: CGFloat = 30
            while y < size.height {
                var l = Path()
                l.move(to: CGPoint(x: 0, y: y))
                l.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(l, with: .color(Theme.rule), lineWidth: 0.6)
                y += 24
            }
            var m = Path()
            m.move(to: CGPoint(x: 18, y: 0))
            m.addLine(to: CGPoint(x: 18, y: size.height))
            ctx.stroke(m, with: .color(Theme.margin), lineWidth: 0.8)
        }
    }
}

// MARK: - Views

struct LimitRow: View {
    let w: UsageWindow
    let seed: String
    var body: some View {
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "week")
                .font(Theme.hand(12))
                .foregroundStyle(Theme.pencil)
                .frame(width: 34, alignment: .leading)
            SketchBar(value: w.used, seed: seed + w.label)
            Text(w.used == nil ? "–" : "\(pct(w.used))%")
                .font(Theme.hand(14, bold: true))
                .foregroundStyle(Theme.level(w.used))
                .frame(width: 40, alignment: .trailing)
            Text(resetLabel(w.resetsAt))
                .font(Theme.hand(11))
                .foregroundStyle(Theme.pencil)
                .lineLimit(1).fixedSize()
                .frame(width: 74, alignment: .trailing)
        }
        .help(fullDate(w.resetsAt))
    }
}

struct ToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.name)
                    .font(Theme.hand(17, bold: true))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if let t = p.today {
                    Text("today \(pct(t))%")
                        .font(Theme.hand(12))
                        .foregroundStyle(Theme.pencil)
                        .help("Share of your weekly limit used since midnight")
                }
            }
            if p.windows.isEmpty {
                Text(p.note ?? "no data yet").font(Theme.hand(12)).foregroundStyle(Theme.pencil)
            }
            ForEach(p.windows) { LimitRow(w: $0, seed: p.id) }
        }
    }
}

struct Panel: View {
    @EnvironmentObject var store: UsageStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("headroom")
                    .font(Theme.hand(13, bold: true))
                    .foregroundStyle(Theme.redPen.opacity(0.85))
                Squiggle().padding(.top, 1)
            }
            .padding(.leading, 30).padding(.top, 12).padding(.bottom, 8)

            VStack(spacing: 14) { ForEach(store.providers) { ToolRow(p: $0) } }
                .padding(.leading, 30).padding(.trailing, 18).padding(.bottom, 14)

            HStack(spacing: 12) {
                Button { store.refresh() } label: {
                    Text(store.loading ? "updating…" : "updated \(ago(store.lastRefresh))")
                }
                .help("Refresh now")
                Spacer()
                Button { NSWorkspace.shared.open(PluginHost.dir) } label: { Text("plugins") }
                    .help("Open the plugins folder")
                Button {
                    launchAtLogin.toggle()
                    do {
                        if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                } label: {
                    Text(launchAtLogin ? "at login ✓" : "at login")
                }
                .help("Start Headroom when you log in")
                Button { NSApp.terminate(nil) } label: { Text("quit") }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.plain)
            .font(Theme.hand(11.5))
            .foregroundStyle(Theme.pencil)
            .padding(.leading, 30).padding(.trailing, 18).padding(.vertical, 10)
        }
        .frame(width: 320)
        .background(Paper())
        .environment(\.colorScheme, .light)
        .onAppear { if !snapshotMode { store.refresh() } }
    }
}

// MARK: - Menu bar label

/// Handwritten "cl 64  cx 8  ag 7" as a template image (follows light/dark menu bar).
func menuLabel(_ providers: [Provider]) -> NSImage {
    let codes = ["claude": "cl", "codex": "cx", "agy": "ag"]
    let codeFont = NSFont(name: "Noteworthy-Light", size: 12) ?? .systemFont(ofSize: 11)
    let numFont = NSFont(name: "Noteworthy-Bold", size: 14.5) ?? .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    let line = NSMutableAttributedString()
    if providers.isEmpty {
        line.append(NSAttributedString(string: "–", attributes: [.font: numFont, .foregroundColor: NSColor.black]))
    }
    for (i, p) in providers.enumerated() {
        if i > 0 { line.append(NSAttributedString(string: "   ", attributes: [.font: codeFont])) }
        line.append(NSAttributedString(string: (codes[p.id] ?? p.short.lowercased()) + " ",
                                       attributes: [.font: codeFont, .foregroundColor: NSColor.black.withAlphaComponent(0.6)]))
        line.append(NSAttributedString(string: pct(p.worst), attributes: [.font: numFont, .foregroundColor: NSColor.black]))
    }
    let size = line.size()
    let img = NSImage(size: NSSize(width: ceil(size.width), height: 18), flipped: false) { rect in
        line.draw(at: NSPoint(x: 0, y: (rect.height - size.height) / 2))
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    let plugins = PluginHost()
    func applicationDidFinishLaunching(_ notification: Notification) { plugins.start() }
}

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = UsageStore()

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Self.snapshot(to: CommandLine.arguments[i + 1])
            exit(0)
        }
    }

    @MainActor static func snapshot(to path: String) {
        snapshotMode = true
        let s = UsageStore(autoRefresh: false)
        var ps = [Readers.claude(), Readers.codex(), Readers.antigravity()]
        Daily.apply(&ps)
        s.providers = ps
        s.lastRefresh = Date()
        let r = ImageRenderer(content: Panel().environmentObject(s))
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
        // menu bar label preview, drawn on a light strip
        let label = menuLabel(ps)
        let strip = NSImage(size: NSSize(width: label.size.width + 24, height: 26), flipped: false) { r in
            NSColor(white: 0.92, alpha: 1).setFill(); r.fill()
            label.draw(in: NSRect(x: 12, y: 4, width: label.size.width, height: label.size.height))
            return true
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(strip.size.width * 3), pixelsHigh: Int(strip.size.height * 3),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = strip.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        strip.draw(in: NSRect(origin: .zero, size: strip.size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-menubar.png")))
    }

    var body: some Scene {
        MenuBarExtra {
            Panel().environmentObject(store)
        } label: {
            Image(nsImage: menuLabel(store.providers))
        }
        .menuBarExtraStyle(.window)
    }
}
