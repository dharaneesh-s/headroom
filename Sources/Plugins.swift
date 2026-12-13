// Plugins: put any executable script in ~/.config/headroom/plugins and it gets
// its own menu bar item. The file name sets how often it runs:
//   weather.10m.sh   -> every 10 minutes   (s, m, h, d)
// Output: the first line is the menu bar title, lines after `---` are the menu.
// Add options after a `|`:  Text | color=#ff6b6b href=https://… shell=/path param1=x refresh=true

import AppKit

final class PluginHost {
    static let dir = URL(fileURLWithPath: Readers.home + "/.config/headroom/plugins", isDirectory: true)

    private var plugins: [String: Plugin] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var rescan: Timer?

    func start() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        reload()
        watch()
        // also catch chmod +x and in-place edits, which don't fire a folder event
        rescan = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.reload() }
    }

    func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let runnable = urls.filter { u in
            let name = u.lastPathComponent
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return !name.hasPrefix(".") && !isDir && fm.isExecutableFile(atPath: u.path)
        }
        let keep = Set(runnable.map(\.path))
        for (path, p) in plugins where !keep.contains(path) {
            p.stop()
            plugins[path] = nil
        }
        for u in runnable.sorted(by: { $0.path < $1.path }) where plugins[u.path] == nil {
            let p = Plugin(url: u)
            plugins[u.path] = p
            p.start()
        }
    }

    private func watch() {
        let fd = open(Self.dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.reload() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }
}

final class Plugin: NSObject {
    let url: URL
    let interval: TimeInterval
    private let item: NSStatusItem
    private var timer: Timer?
    private var running = false
    private var lastRun: Date?

    init(url: URL) {
        self.url = url
        self.interval = Plugin.interval(from: url.lastPathComponent)
        self.item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.button?.title = "…"
    }

    /// name.10m.sh -> 600 seconds. Default 5 minutes.
    static func interval(from name: String) -> TimeInterval {
        let parts = name.split(separator: ".")
        guard parts.count >= 3, let unit = parts[parts.count - 2].last,
              let n = Double(parts[parts.count - 2].dropLast()) else { return 300 }
        switch unit {
        case "s": return max(1, n)
        case "m": return n * 60
        case "h": return n * 3600
        case "d": return n * 86400
        default: return 300
        }
    }

    func start() {
        run()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.run() }
    }

    func stop() {
        timer?.invalidate()
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc func run() {
        guard !running else { return }
        running = true
        let path = url.path
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let out = Shell.run(path, args: [], timeout: 30)
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                self.lastRun = Date()
                self.render(out ?? "⚠︎\n---\nCouldn't run \(self.url.lastPathComponent)")
            }
        }
    }

    private func render(_ output: String) {
        var header: [String] = []
        var body: [String] = []
        var inBody = false
        for line in output.components(separatedBy: "\n") {
            if !inBody && line.trimmingCharacters(in: .whitespaces) == "---" { inBody = true; continue }
            if inBody { body.append(line) } else if !line.trimmingCharacters(in: .whitespaces).isEmpty { header.append(line) }
        }

        if let first = header.first {
            let l = PluginLine(first)
            item.isVisible = true
            item.button?.image = l.image
            item.button?.imagePosition = l.text.isEmpty ? .imageOnly : .imageLeading
            item.button?.attributedTitle = l.attributed(defaultFont: NSFont.menuBarFont(ofSize: 0))
        } else {
            item.isVisible = false
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        var parent: NSMenuItem?
        for raw in body where !raw.trimmingCharacters(in: .whitespaces).isEmpty {
            let nested = raw.hasPrefix("--") && raw != "---"
            let line = nested ? String(raw.dropFirst(2)) : raw
            let target: NSMenu
            if nested, let parent {
                if parent.submenu == nil {
                    parent.submenu = NSMenu()
                    parent.submenu?.autoenablesItems = false
                }
                target = parent.submenu!
            } else {
                target = menu
            }
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                target.addItem(.separator())
                continue
            }
            let mi = makeItem(PluginLine(line))
            target.addItem(mi)
            if !nested { parent = mi }
        }

        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let footer = NSMenuItem(title: "\(url.lastPathComponent) · updated \(ago(lastRun))", action: nil, keyEquivalent: "")
        footer.isEnabled = false
        menu.addItem(footer)
        let refresh = NSMenuItem(title: "Refresh", action: #selector(run), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        let folder = NSMenuItem(title: "Open Plugins Folder", action: #selector(openFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        item.menu = menu
    }

    private func makeItem(_ l: PluginLine) -> NSMenuItem {
        let mi = NSMenuItem(title: l.text, action: nil, keyEquivalent: "")
        mi.attributedTitle = l.attributed(defaultFont: NSFont.menuFont(ofSize: 0))
        mi.image = l.image
        mi.isEnabled = l.params["disabled"] != "true"
        if l.params["href"] != nil || l.shellCommand != nil || l.params["refresh"] == "true" {
            mi.action = #selector(clicked(_:))
            mi.target = self
            mi.representedObject = l.params
        }
        return mi
    }

    @objc private func clicked(_ sender: NSMenuItem) {
        guard let params = sender.representedObject as? [String: String] else { return }
        let l = PluginLine(params: params)
        if let href = params["href"], let u = URL(string: href) { NSWorkspace.shared.open(u) }
        if let cmd = l.shellCommand {
            let args = l.shellArgs
            let refresh = params["refresh"] == "true"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                _ = Shell.run(cmd, args: args, timeout: 60)
                if refresh { DispatchQueue.main.async { self?.run() } }
            }
        } else if params["refresh"] == "true" {
            run()
        }
    }

    @objc private func openFolder() { NSWorkspace.shared.open(PluginHost.dir) }
}

/// One output line: "Text | key=value key2="quoted value"".
struct PluginLine {
    var text: String
    var params: [String: String]

    init(params: [String: String]) {
        self.text = ""
        self.params = params
    }

    init(_ raw: String) {
        guard let bar = raw.range(of: "|") else {
            text = raw.trimmingCharacters(in: .whitespaces)
            params = [:]
            return
        }
        text = raw[..<bar.lowerBound].trimmingCharacters(in: .whitespaces)
        params = PluginLine.parse(String(raw[bar.upperBound...]))
    }

    static func parse(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        var i = s.startIndex
        func skipSpaces() { while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) } }
        while true {
            skipSpaces()
            guard i < s.endIndex else { break }
            let keyStart = i
            while i < s.endIndex, s[i] != "=", !s[i].isWhitespace { i = s.index(after: i) }
            let key = String(s[keyStart..<i])
            guard i < s.endIndex, s[i] == "=" else { continue }
            i = s.index(after: i)
            var value = ""
            if i < s.endIndex, s[i] == "\"" || s[i] == "'" {
                let q = s[i]
                i = s.index(after: i)
                let vs = i
                while i < s.endIndex, s[i] != q { i = s.index(after: i) }
                value = String(s[vs..<i])
                if i < s.endIndex { i = s.index(after: i) }
            } else {
                let vs = i
                while i < s.endIndex, !s[i].isWhitespace { i = s.index(after: i) }
                value = String(s[vs..<i])
            }
            if !key.isEmpty { out[key] = value }
        }
        return out
    }

    var shellCommand: String? { params["shell"] ?? params["bash"] }

    var shellArgs: [String] {
        (1...20).compactMap { params["param\($0)"] }
    }

    var image: NSImage? {
        guard let name = params["sfimage"],
              let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        return img
    }

    func attributed(defaultFont: NSFont) -> NSAttributedString {
        var font = defaultFont
        let size = params["size"].flatMap(Double.init).map { CGFloat($0) } ?? defaultFont.pointSize
        if let name = params["font"], let f = NSFont(name: name, size: size) {
            font = f
        } else if size != defaultFont.pointSize {
            font = NSFont.systemFont(ofSize: size)
        }
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        if let c = params["color"].flatMap(PluginLine.color) { attrs[.foregroundColor] = c }
        return NSAttributedString(string: text, attributes: attrs)
    }

    /// "#ff6b6b", "ff6b6b", or a few names. "light,dark" pairs use the first.
    static func color(_ raw: String) -> NSColor? {
        let s = raw.split(separator: ",").first.map(String.init)?.lowercased() ?? raw.lowercased()
        let names: [String: NSColor] = [
            "red": .systemRed, "orange": .systemOrange, "yellow": .systemYellow, "green": .systemGreen,
            "blue": .systemBlue, "purple": .systemPurple, "pink": .systemPink, "gray": .systemGray,
            "grey": .systemGray, "white": .white, "black": .black,
        ]
        if let n = names[s] { return n }
        let hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        return NSColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

enum Shell {
    /// Runs a file or command with a sensible PATH. Returns stdout, or nil if it couldn't start.
    static func run(_ path: String, args: [String], timeout: TimeInterval) -> String? {
        let p = Process()
        if FileManager.default.isExecutableFile(atPath: path) {
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", ([path] + args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }).joined(separator: " ")]
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + Readers.home + "/.local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["HEADROOM"] = "1"
        p.environment = env
        p.currentDirectoryURL = PluginHost.dir
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
