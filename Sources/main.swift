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
        var p = Provider(id: "claude", name: "Claude", short: "C", accent: Color(hex: 0xB79CFF))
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
        var p = Provider(id: "codex", name: "Codex", short: "X", accent: Color(hex: 0x6FD3FF))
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
        var p = Provider(id: "agy", name: "Antigravity", short: "A", accent: Color(hex: 0xFFC46B))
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
            let result = [Readers.claude(), Readers.codex(), Readers.antigravity()]
            await MainActor.run {
                self.providers = result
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

// MARK: - Theme

enum Theme {
    static let bg = Color(hex: 0x0D0F14)
    static let tint = Color(hex: 0x0D0F14).opacity(0.62)
    static let hairline = Color.white.opacity(0.07)
    static let track = Color.white.opacity(0.08)
    static let text = Color(hex: 0xF2F4F8)
    static let dim = Color(hex: 0x8B93A3)
    static let faint = Color(hex: 0x5C6372)

    static func level(_ p: Double?) -> Color {
        guard let p else { return faint }
        if p >= 90 { return Color(hex: 0xFF5D6E) }
        if p >= 70 { return Color(hex: 0xFFB648) }
        return Color(hex: 0x46E3A6)
    }

    static func status(_ p: Double?) -> String {
        guard let p else { return "No data" }
        if p >= 90 { return "Almost out" }
        if p >= 70 { return "Getting close" }
        return "Plenty left"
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

/// Short reset label: "8m", "3h 12m", or "Tue 4 PM" when more than a day away.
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

struct Arc: View {
    let value: Double?
    let width: CGFloat
    var body: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: width)
            Circle()
                .trim(from: 0, to: CGFloat(min(100, max(0, value ?? 0)) / 100))
                .stroke(Theme.level(value), style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: Theme.level(value).opacity(0.45), radius: 4)
        }
    }
}

/// Outer ring = week, inner ring = 5 hour, center = the higher of the two.
struct Gauge: View {
    let p: Provider
    var week: Double? { p.windows.first { $0.label == "Week" }?.used }
    var five: Double? { p.windows.first { $0.label == "5 hour" }?.used }

    var body: some View {
        VStack(spacing: 9) {
            ZStack {
                Arc(value: week, width: 6)
                Arc(value: five, width: 6).padding(10)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(pct(p.worst))
                        .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.text)
                    if p.worst != nil {
                        Text("%").font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.dim)
                    }
                }
            }
            .frame(width: 74, height: 74)
            HStack(spacing: 5) {
                Circle().fill(p.accent).frame(width: 6, height: 6)
                Text(p.name).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text)
            }
        }
        .frame(maxWidth: .infinity)
        .help("Outer ring: week · Inner ring: 5 hour")
    }
}

struct Meter: View {
    let value: Double?
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                // warning marks at 70% and 90%
                ForEach([0.7, 0.9], id: \.self) { m in
                    Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 4).offset(x: w * m)
                }
                if let v = value, v > 0 {
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.level(v).opacity(0.7), Theme.level(v)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, w * CGFloat(min(100, v) / 100)))
                }
            }
        }
        .frame(height: 4)
    }
}

struct DetailRow: View {
    let w: UsageWindow
    var body: some View {
        HStack(spacing: 10) {
            Text(w.label == "5 hour" ? "5h" : "Week")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.dim)
                .frame(width: 32, alignment: .leading)
            Meter(value: w.used)
            Text(w.used == nil ? "–" : "\(pct(w.used))%")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.level(w.used))
                .frame(width: 34, alignment: .trailing)
            HStack(spacing: 3) {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 8, weight: .semibold))
                Text(resetLabel(w.resetsAt)).font(.system(size: 10.5).monospacedDigit())
            }
            .foregroundStyle(Theme.faint)
            .lineLimit(1).fixedSize()
            .frame(width: 82, alignment: .trailing)
            .opacity(w.resetsAt == nil ? 0 : 1)
        }
        .help(fullDate(w.resetsAt))
    }
}

struct ProviderSection: View {
    let p: Provider
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(p.accent).frame(width: 6, height: 6)
                Text(p.name.uppercased())
                    .font(.system(size: 9.5, weight: .semibold)).tracking(0.8)
                    .foregroundStyle(Theme.dim)
                Spacer()
                if let u = p.updated, -u.timeIntervalSinceNow > 600 {
                    Text("seen \(ago(u))").font(.system(size: 9.5)).foregroundStyle(Theme.faint)
                }
                Text(Theme.status(p.worst))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Theme.level(p.worst))
            }
            if p.windows.isEmpty {
                Text(p.note ?? "No data").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            ForEach(p.windows) { DetailRow(w: $0) }
        }
    }
}

struct Panel: View {
    @EnvironmentObject var store: UsageStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var spin = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center) {
                Text("Headroom")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(store.loading ? "Updating" : "Updated \(ago(store.lastRefresh))")
                    .font(.system(size: 10)).foregroundStyle(Theme.faint)
                Button {
                    store.refresh()
                    withAnimation(.easeInOut(duration: 0.6)) { spin.toggle() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(spin ? 360 : 0))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.dim)
                .help("Refresh now")
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)

            // Rings
            HStack(spacing: 0) { ForEach(store.providers) { Gauge(p: $0) } }
                .padding(.horizontal, 10).padding(.bottom, 16)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            // Details
            VStack(spacing: 14) { ForEach(store.providers) { ProviderSection(p: $0) } }
                .padding(16)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            // Footer
            HStack {
                Toggle(isOn: $launchAtLogin) {
                    Text("Open at login").font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
                .toggleStyle(.switch).controlSize(.mini)
                .onChange(of: launchAtLogin) { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
                }
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Text("Quit").font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
                .buttonStyle(.plain).keyboardShortcut("q")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 340)
        .background {
            if snapshotMode { Theme.bg } else { ZStack { Glass(); Theme.tint } }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { if !snapshotMode { store.refresh() } }
    }
}

// MARK: - Menu bar label

/// Three tiny vertical bars (Claude, Codex, Antigravity) + the highest percent.
func menuBarImage(_ providers: [Provider]) -> NSImage {
    let barW: CGFloat = 3, gap: CGFloat = 2, h: CGFloat = 14
    let n = max(1, providers.count)
    let size = NSSize(width: CGFloat(n) * barW + CGFloat(n - 1) * gap, height: h)
    let img = NSImage(size: size, flipped: false) { _ in
        for (i, p) in providers.enumerated() {
            let x = CGFloat(i) * (barW + gap)
            NSColor.labelColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 1, width: barW, height: h - 2), xRadius: 1.5, yRadius: 1.5).fill()
            let f = CGFloat(min(100, p.worst ?? 0) / 100)
            if f > 0 {
                NSColor.labelColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 1, width: barW, height: max(barW, (h - 2) * f)),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        return true
    }
    img.isTemplate = true
    return img
}

// MARK: - App

@main
struct HeadroomApp: App {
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
        s.providers = [Readers.claude(), Readers.codex(), Readers.antigravity()]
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
            HStack(spacing: 5) {
                Image(nsImage: menuBarImage(store.providers))
                Text(store.providers.isEmpty ? "–" : "\(pct(store.worstOverall))%").monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}
