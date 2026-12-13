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

// MARK: - Theme

enum Theme {
    static let bg = Color(hex: 0x141518)
    static let text = Color.white.opacity(0.92)
    static let dim = Color.white.opacity(0.45)
    static let faint = Color.white.opacity(0.28)
    static let track = Color.white.opacity(0.08)

    /// Quiet by default; color only appears when it matters.
    static func level(_ p: Double?) -> Color {
        guard let p else { return faint }
        if p >= 90 { return Color(hex: 0xFF6B6B) }
        if p >= 70 { return Color(hex: 0xF5B547) }
        return Color.white.opacity(0.85)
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

// MARK: - Views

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

struct Hairline: View {
    let value: Double?
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                if let v = value, v > 0 {
                    Capsule().fill(Theme.level(v))
                        .frame(width: max(3, geo.size.width * CGFloat(min(100, v) / 100)))
                }
            }
        }
        .frame(height: 3)
    }
}

struct LimitRow: View {
    let w: UsageWindow
    var body: some View {
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "week")
                .foregroundStyle(Theme.dim)
                .frame(width: 30, alignment: .leading)
            Hairline(value: w.used)
            Text(w.used == nil ? "–" : "\(pct(w.used))%")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.level(w.used))
                .frame(width: 36, alignment: .trailing)
            Text(resetLabel(w.resetsAt))
                .foregroundStyle(Theme.faint)
                .lineLimit(1).fixedSize()
                .frame(width: 70, alignment: .trailing)
        }
        .font(.system(size: 10.5).monospacedDigit())
        .help(fullDate(w.resetsAt))
    }
}

struct ToolRow: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 7) {
                    Image(nsImage: glyph(p.id, size: 12)).renderingMode(.template).foregroundStyle(Theme.dim)
                    Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                }
                Spacer()
                if let t = p.today {
                    Text("today \(pct(t))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Theme.dim)
                        .help("Share of your weekly limit used since midnight")
                }
            }
            if p.windows.isEmpty {
                Text(p.note ?? "No data yet").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
            }
            ForEach(p.windows) { LimitRow(w: $0) }
        }
    }
}

struct Panel: View {
    @EnvironmentObject var store: UsageStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 20) { ForEach(store.providers) { ToolRow(p: $0) } }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)

            Rectangle().fill(Theme.track).frame(height: 1)

            HStack(spacing: 14) {
                Button { store.refresh() } label: {
                    Text(store.loading ? "Updating…" : "Updated \(ago(store.lastRefresh))")
                }
                .help("Refresh now")
                Spacer()
                Button { NSWorkspace.shared.open(PluginHost.dir) } label: { Text("Plugins") }
                    .help("Open the plugins folder")
                Button {
                    launchAtLogin.toggle()
                    do {
                        if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                } label: {
                    Text(launchAtLogin ? "At login ✓" : "At login")
                }
                .help("Start Headroom when you log in")
                Button { NSApp.terminate(nil) } label: { Text("Quit") }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.faint)
            .padding(.horizontal, 18).padding(.vertical, 11)
        }
        .frame(width: 300)
        .background {
            if snapshotMode { Theme.bg } else { ZStack { Glass(); Theme.bg.opacity(0.35) } }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { if !snapshotMode { store.refresh() } }
    }
}

// MARK: - Glyphs

/// Headroom's own badges, drawn on a 20×14 grid with the tool's two letters cut out.
/// Speech bubble = Claude (chat), code tag = Codex (code), hovering pill = Antigravity.
/// One color, template-friendly. `size` is the height; width is 20/14 of it.
func glyph(_ id: String, size: CGFloat = 14) -> NSImage {
    let w = size * 20 / 14
    let img = NSImage(size: NSSize(width: w, height: size), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current else { return false }
        let t = NSAffineTransform()
        t.scale(by: size / 14)
        t.concat()
        NSColor.black.setFill()
        NSColor.black.setStroke()

        var letters = "?"
        var center = NSPoint(x: 10, y: 7)
        switch id {
        case "claude":  // speech bubble
            NSBezierPath(roundedRect: NSRect(x: 0.5, y: 3, width: 19, height: 10.5), xRadius: 4, yRadius: 4).fill()
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: 3.5, y: 3.5))
            tail.line(to: NSPoint(x: 8, y: 3.5))
            tail.line(to: NSPoint(x: 3, y: 0.3))
            tail.close()
            tail.fill()
            letters = "CL"; center = NSPoint(x: 10, y: 8.25)
        case "codex":   // code tag  < >
            let tag = NSBezierPath()
            tag.move(to: NSPoint(x: 0.4, y: 7))
            tag.line(to: NSPoint(x: 4, y: 13.2))
            tag.line(to: NSPoint(x: 16, y: 13.2))
            tag.line(to: NSPoint(x: 19.6, y: 7))
            tag.line(to: NSPoint(x: 16, y: 0.8))
            tag.line(to: NSPoint(x: 4, y: 0.8))
            tag.close()
            tag.lineJoinStyle = .round
            tag.lineWidth = 1.2
            tag.fill()
            tag.stroke()
            letters = "CX"; center = NSPoint(x: 10, y: 7.7)
        case "agy":     // pill hovering above two lift lines
            NSBezierPath(roundedRect: NSRect(x: 1, y: 4, width: 18, height: 9.8), xRadius: 4.9, yRadius: 4.9).fill()
            for x in [5.5, 11.5] as [CGFloat] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 0.6, width: 3, height: 1.4), xRadius: 0.7, yRadius: 0.7).fill()
            }
            letters = "AG"; center = NSPoint(x: 10, y: 8.9)
        default:
            NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 18, height: 12), xRadius: 4, yRadius: 4).fill()
        }

        // cut the letters out of the shape
        var font = NSFont.systemFont(ofSize: 7.6, weight: .heavy)
        if let d = font.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: d, size: 7.6) { font = f }
        let text = NSAttributedString(string: letters, attributes: [.font: font, .foregroundColor: NSColor.black, .kern: 0.2])
        let sz = text.size()
        ctx.cgContext.setBlendMode(.clear)
        text.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2 + font.descender / 2 + 0.3))
        ctx.cgContext.setBlendMode(.normal)
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - Menu bar label

/// Draws "☁ 64  🤖 8  🎈 7" with Headroom's own glyphs as a template image,
/// so it follows the menu bar's light/dark color automatically.
func menuLabel(_ providers: [Provider]) -> NSImage {
    let numAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
        .foregroundColor: NSColor.black,
    ]
    let icon: CGFloat = 14, iconW = icon * 20 / 14, gap: CGFloat = 4, spacing: CGFloat = 10
    let parts = providers.map { (glyph($0.id, size: icon), NSAttributedString(string: pct($0.worst), attributes: numAttrs)) }
    var width: CGFloat = parts.reduce(0) { $0 + iconW + gap + ceil($1.1.size().width) }
    width += CGFloat(max(0, parts.count - 1)) * spacing
    if parts.isEmpty { width = 10 }
    let img = NSImage(size: NSSize(width: width, height: 16), flipped: false) { rect in
        var x: CGFloat = 0
        for (g, num) in parts {
            g.draw(in: NSRect(x: x, y: (rect.height - icon) / 2, width: iconW, height: icon))
            x += iconW + gap
            let sz = num.size()
            num.draw(at: NSPoint(x: x, y: (rect.height - sz.height) / 2))
            x += ceil(sz.width) + spacing
        }
        if parts.isEmpty {
            NSAttributedString(string: "–", attributes: numAttrs).draw(at: .zero)
        }
        return true
    }
    img.isTemplate = true
    return img
}

/// Debug: `Headroom --glyphs out.png` renders the three glyphs large.
func renderGlyphPreview(to path: String) {
    let s: CGFloat = 120, sw = s * 20 / 14
    let img = NSImage(size: NSSize(width: sw * 3 + 80, height: s + 40), flipped: false) { r in
        NSColor(white: 0.08, alpha: 1).setFill()
        r.fill()
        for (i, id) in ["claude", "codex", "agy"].enumerated() {
            let g = glyph(id, size: s)
            let tinted = NSImage(size: g.size, flipped: false) { rr in
                g.draw(in: rr)
                NSColor.white.set()
                rr.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: 20 + CGFloat(i) * (sw + 20), y: 20, width: sw, height: s))
        }
        return true
    }
    if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: path))
    }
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
        if let i = CommandLine.arguments.firstIndex(of: "--glyphs"), i + 1 < CommandLine.arguments.count {
            renderGlyphPreview(to: CommandLine.arguments[i + 1])
            exit(0)
        }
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
    }

    var body: some Scene {
        MenuBarExtra {
            Panel().environmentObject(store)
        } label: {
            // CL 64  CX 8  AG 7 — small dim codes, numbers in front
            Image(nsImage: menuLabel(store.providers))
        }
        .menuBarExtraStyle(.window)
    }
}
