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
    var group: String? = nil   // model group name, only when a tool has several groups
    var startsGroup = false    // first row of its group: the panel shows the group name above it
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
        if let r = reset, r < Date() { return UsageWindow(label: label, used: 0, resetsAt: nil) }  // already reset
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
                // some snapshots (e.g. limit_id "premium") carry no windows; keep looking
                if p.windows.isEmpty { continue }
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
        // Models are grouped (e.g. Gemini, Claude) and each group has its own 5 hour and weekly limit.
        var perGroup: [(name: String, windows: [UsageWindow])] = []
        for g in groups {
            var ws: [UsageWindow] = []
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                let label: String
                switch b["window"] as? String {
                case "5h": label = "5 hour"
                case "weekly": label = "Week"
                default: continue
                }
                if ws.contains(where: { $0.label == label }) { continue }
                let used = num(b["remaining_fraction"]).map { (1 - $0) * 100 }
                ws.append(window(label, used, date(b["reset_time"])))
            }
            ws.sort { $0.label == "5 hour" && $1.label != "5 hour" }
            if ws.isEmpty { continue }
            var name = (g["name"] as? String) ?? "Models"
            if name.hasSuffix(" Models") { name = String(name.dropLast(7)) }
            perGroup.append((name, ws))
        }
        for (name, ws) in perGroup {
            var ws = ws
            if perGroup.count > 1 {   // one group: no names, same look as before
                for i in ws.indices { ws[i].group = name }
                ws[0].startsGroup = true
            }
            p.windows += ws
        }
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
            // each weekly limit keeps its own starting point; with several model groups, show the biggest jump
            var today: Double? = nil
            for w in ps[i].windows where w.label == "Week" {
                guard let week = w.used else { continue }
                let id = w.group.map { "\(ps[i].id):\($0)" } ?? ps[i].id
                if base[id] == nil || week < base[id]! { base[id] = week }  // first reading today, or the week reset
                today = max(today ?? 0, week - base[id]!)
            }
            ps[i].today = today
        }
        saved["base"] = base
        try? FileManager.default.createDirectory(atPath: Readers.cacheDir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: saved) {
            FileManager.default.createFile(atPath: path, contents: d)
        }
    }
}

// MARK: - Shared helpers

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

enum AppTheme: String, CaseIterable {
    case phosphor, minimal, notebook
    var next: AppTheme {
        let all = AppTheme.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
    var title: String { rawValue.capitalized }
}

/// Footer shared by all themes; each theme passes its own font and color.
struct Footer: View {
    @EnvironmentObject var store: UsageStore
    @AppStorage("theme") private var theme = AppTheme.phosphor.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    let font: Font
    let color: Color
    let lowercase: Bool

    func t(_ s: String) -> String { lowercase ? s.lowercased() : s }

    var body: some View {
        HStack(spacing: 11) {
            Button { store.refresh() } label: {
                Text(t(store.loading ? "Updating…" : "Updated \(ago(store.lastRefresh))"))
                    .lineLimit(1).fixedSize()
            }
            .help("Refresh now")
            Spacer()
            Button { theme = (AppTheme(rawValue: theme) ?? .phosphor).next.rawValue } label: {
                Text(t((AppTheme(rawValue: theme) ?? .phosphor).title)).fixedSize()
            }
            .help("Theme: click to switch to \((AppTheme(rawValue: theme) ?? .phosphor).next.title)")
            Button { NSWorkspace.shared.open(PluginHost.dir) } label: { Text(t("Plugins")).fixedSize() }
                .help("Open the plugins folder")
            Button {
                launchAtLogin.toggle()
                do {
                    if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
            } label: {
                Text(t(launchAtLogin ? "Login ✓" : "Login"))
                    .lineLimit(1).fixedSize()
            }
            .help("Start Headroom when you log in")
            Button { NSApp.terminate(nil) } label: { Text(t("Quit")).fixedSize() }
                .keyboardShortcut("q")
        }
        .buttonStyle(.plain)
        .font(font)
        .foregroundStyle(color)
    }
}

struct Panel: View {
    @EnvironmentObject var store: UsageStore
    @AppStorage("theme") private var theme = AppTheme.phosphor.rawValue

    var body: some View {
        Group {
            switch AppTheme(rawValue: theme) ?? .phosphor {
            case .minimal: MinimalPanel()
            case .phosphor: PhosphorPanel()
            case .notebook: NotebookPanel()
            }
        }
        .onAppear { if !snapshotMode { store.refresh() } }
    }
}

// MARK: - Menu bar label

let shortCodes = ["claude": "CL", "codex": "CX", "agy": "AG"]

/// Template image so it follows the menu bar's light/dark color.
/// The Phosphor theme (default) instead gets a small black pill with glowing green digits.
func menuLabel(_ providers: [Provider], theme: AppTheme) -> NSImage {
    if theme == .phosphor { return phosphorMenuLabel(providers) }
    let codeFont: NSFont
    let numFont: NSFont
    let codeAlpha: CGFloat
    if theme == .notebook {
        codeFont = NSFont(name: "Noteworthy-Light", size: 12) ?? .systemFont(ofSize: 11)
        numFont = NSFont(name: "Noteworthy-Bold", size: 14.5) ?? .systemFont(ofSize: 13)
        codeAlpha = 0.6
    } else {
        codeFont = .systemFont(ofSize: 8.5, weight: .semibold)
        numFont = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        codeAlpha = 0.55
    }
    let line = NSMutableAttributedString()
    if providers.isEmpty {
        line.append(NSAttributedString(string: "–", attributes: [.font: numFont, .foregroundColor: NSColor.black]))
    }
    for (i, p) in providers.enumerated() {
        if i > 0 { line.append(NSAttributedString(string: "   ", attributes: [.font: numFont])) }
        let code = shortCodes[p.id] ?? p.short
        line.append(NSAttributedString(string: (theme == .notebook ? code.lowercased() : code) + " ",
                                       attributes: [.font: codeFont, .kern: theme == .notebook ? 0 : 0.4,
                                                    .foregroundColor: NSColor.black.withAlphaComponent(codeAlpha)]))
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

func phosphorMenuLabel(_ providers: [Provider]) -> NSImage {
    let green = NSColor(red: 0, green: 1, blue: 0.255, alpha: 1)
    let dim = NSColor(red: 0, green: 0.78, blue: 0.2, alpha: 1)
    let glow = NSShadow()
    glow.shadowColor = green.withAlphaComponent(0.9)
    glow.shadowBlurRadius = 3
    glow.shadowOffset = .zero
    let codeFont = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .medium)
    let numFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    let line = NSMutableAttributedString()
    for (i, p) in providers.enumerated() {
        if i > 0 { line.append(NSAttributedString(string: "  ", attributes: [.font: numFont])) }
        line.append(NSAttributedString(string: (shortCodes[p.id] ?? p.short) + " ",
                                       attributes: [.font: codeFont, .foregroundColor: dim]))
        let worst = p.worst ?? 0
        let c = worst >= 90 ? NSColor(red: 1, green: 0.23, blue: 0.23, alpha: 1)
              : worst >= 70 ? NSColor(red: 1, green: 0.82, blue: 0.25, alpha: 1) : green
        let g = NSShadow(); g.shadowColor = c.withAlphaComponent(0.9); g.shadowBlurRadius = 3; g.shadowOffset = .zero
        line.append(NSAttributedString(string: pct(p.worst), attributes: [.font: numFont, .foregroundColor: c, .shadow: g]))
    }
    if providers.isEmpty {
        line.append(NSAttributedString(string: "--", attributes: [.font: numFont, .foregroundColor: green, .shadow: glow]))
    }
    let size = line.size()
    let padX: CGFloat = 7, h: CGFloat = 18
    let img = NSImage(size: NSSize(width: ceil(size.width) + padX * 2, height: h), flipped: false) { rect in
        let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor.black.withAlphaComponent(0.92).setFill()
        pill.fill()
        dim.withAlphaComponent(0.45).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        line.draw(at: NSPoint(x: padX, y: (h - size.height) / 2))
        return true
    }
    img.isTemplate = false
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
    @AppStorage("theme") private var theme = AppTheme.phosphor.rawValue

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            let t = AppTheme.allCases.first { CommandLine.arguments.contains("--\($0.rawValue)") } ?? .phosphor
            Self.snapshot(to: CommandLine.arguments[i + 1], theme: t)
            exit(0)
        }
    }

    @MainActor static func snapshot(to path: String, theme: AppTheme) {
        snapshotMode = true
        let s = UsageStore(autoRefresh: false)
        var ps = [Readers.claude(), Readers.codex(), Readers.antigravity()]
        Daily.apply(&ps)
        s.providers = ps
        s.lastRefresh = Date()
        let view = Group {
            switch theme {
            case .minimal: MinimalPanel()
            case .phosphor: PhosphorPanel()
            case .notebook: NotebookPanel()
            }
        }.environmentObject(s)
        let r = ImageRenderer(content: view)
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
            Image(nsImage: menuLabel(store.providers, theme: AppTheme(rawValue: theme) ?? .phosphor))
        }
        .menuBarExtraStyle(.window)
    }
}
