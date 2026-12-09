import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Carbon.HIToolbox

// MARK: - Paths & helpers

let HOME = FileManager.default.homeDirectoryForCurrentUser
let ROOT = HOME.appendingPathComponent("PortDeck")
let BIN = ROOT.appendingPathComponent("bin")
let SRC = ROOT.appendingPathComponent("src")
let META = ROOT.appendingPathComponent("meta")
let RUNTIMES = ROOT.appendingPathComponent("runtimes")
let CAPTURES = ROOT.appendingPathComponent("captures")
let RUNDIR = ROOT.appendingPathComponent("run")
let LOGS = ROOT.appendingPathComponent("logs")
let AGENT = HOME.appendingPathComponent("Library/LaunchAgents/local.portdeck.kiosk.plist")

private let captureDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f
}()

func readText(_ url: URL) -> String? {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

func writeText(_ url: URL, _ value: String) {
    try? (value + "\n").write(to: url, atomically: true, encoding: .utf8)
}

func entries(_ url: URL, dirs: Bool) -> [String] {
    let keys: [URLResourceKey] = [.isDirectoryKey]
    guard let urls = try? FileManager.default.contentsOfDirectory(
        at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
    ) else { return [] }
    var result: [String] = []
    result.reserveCapacity(urls.count)
    for u in urls {
        if let isDir = try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory, isDir == dirs {
            result.append(u.lastPathComponent)
        }
    }
    return result
}

private final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }
    func finalize(_ tail: Data) -> Data {
        lock.lock()
        if !tail.isEmpty { data.append(tail) }
        let out = data
        lock.unlock()
        return out
    }
}

/// Non-blocking async process runner (does not block GCD cooperative/global worker threads)
func shell(_ args: [String]) async -> (status: Int32, out: String) {
    await withCheckedContinuation { cont in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        let buffer = PipeBuffer()
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { fh in
            buffer.append(fh.availableData)
        }
        p.terminationHandler = { proc in
            handle.readabilityHandler = nil
            let finalData = buffer.finalize(handle.readDataToEndOfFile())
            let text = String(decoding: finalData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            cont.resume(returning: (proc.terminationStatus, text))
        }
        do {
            try p.run()
        } catch {
            handle.readabilityHandler = nil
            cont.resume(returning: (-1, error.localizedDescription))
        }
    }
}

func signedBytes(_ n: Int64) -> String {
    let s = ByteCountFormatter.string(fromByteCount: abs(n), countStyle: .file)
    return (n < 0 ? "−" : "+") + s
}

func acfValue(_ text: String, _ key: String) -> String? {
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
        if parts.count >= 4 && parts[1] == key { return String(parts[3]) }
    }
    return nil
}

// MARK: - Icon Cache

final class IconCache: @unchecked Sendable {
    static let shared = IconCache()
    private let lock = NSLock()
    private var fileCache: [String: (mtime: Date?, image: NSImage)] = [:]
    private var steamPathCache: [String: URL?] = [:]

    func image(at url: URL) -> NSImage? {
        let path = url.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            lock.lock()
            fileCache.removeValue(forKey: path)
            lock.unlock()
            return nil
        }
        let mtime = attrs[.modificationDate] as? Date
        lock.lock()
        if let hit = fileCache[path], hit.mtime == mtime {
            lock.unlock()
            return hit.image
        }
        lock.unlock()

        guard let img = NSImage(contentsOf: url) else { return nil }
        lock.lock()
        fileCache[path] = (mtime, img)
        lock.unlock()
        return img
    }

    func steamIcon(_ steam: URL, _ appid: String) -> NSImage? {
        let cacheKey = "\(steam.path)|\(appid)"
        lock.lock()
        if let cachedURLOpt = steamPathCache[cacheKey] {
            lock.unlock()
            if let u = cachedURLOpt, let img = image(at: u) { return img }
        } else {
            lock.unlock()
        }

        let cache = steam.appendingPathComponent("appcache").appendingPathComponent("librarycache")
        let direct = cache.appendingPathComponent("\(appid)_icon.jpg")
        if let img = image(at: direct) {
            lock.lock()
            steamPathCache[cacheKey] = direct
            lock.unlock()
            return img
        }
        var chosen: URL? = nil
        if let en = FileManager.default.enumerator(
            at: cache.appendingPathComponent(appid),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            var hashed: URL? = nil
            var header: URL? = nil
            for case let u as URL in en {
                let n = u.lastPathComponent.lowercased()
                guard n.hasSuffix(".jpg") || n.hasSuffix(".png") else { continue }
                if n.contains("icon") { chosen = u; break }
                if n.count == 44 && !n.contains("_") { hashed = u }
                if n.contains("header") { header = u }
            }
            if chosen == nil { chosen = hashed ?? header }
        }
        lock.lock()
        steamPathCache[cacheKey] = chosen
        lock.unlock()
        guard let u = chosen else { return nil }
        return image(at: u)
    }
}

// MARK: - Model

struct UpdateInfo: Equatable {
    let version: String
    let url: String
    let notes: String
}

struct SteamApp: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage?
    static func == (a: SteamApp, b: SteamApp) -> Bool {
        a.id == b.id && a.name == b.name && a.icon === b.icon
    }
}

struct DiffInfo: Equatable {
    let added: Int
    let changed: Int
    let removed: Int
    let delta: Int64
}

struct Version: Identifiable, Equatable {
    let id: String
    let exe: String
    let source: String
    let built: Date?
    var note: String
    let diff: DiffInfo?
    let captures: Int
}

struct Runtime: Identifiable, Equatable {
    let id: String
    let label: String
}

struct Game: Identifiable, Equatable {
    let id: String
    var name: String
    var engine: String
    var fullscreen: Bool
    var renderer: String
    var locale: String
    var runtime: String
    var kioskIdle: Int
    var autostart: Bool
    var icon: NSImage?
    var versions: [Version]

    static func == (a: Game, b: Game) -> Bool {
        a.id == b.id && a.name == b.name && a.engine == b.engine && a.fullscreen == b.fullscreen
            && a.renderer == b.renderer && a.locale == b.locale && a.runtime == b.runtime
            && a.kioskIdle == b.kioskIdle && a.autostart == b.autostart
            && a.icon === b.icon && a.versions == b.versions
    }
    var canToggleScreen: Bool { engine == "unity" || engine == "godot" }
    var engineLabel: String {
        switch engine {
        case "unity": return "Unity"
        case "godot": return "Godot"
        case "rpgmaker": return "RPG Maker"
        case "steam": return "Steam"
        default: return "Windows"
        }
    }
}

private struct ReloadSnapshot: @unchecked Sendable {
    let games: [Game]
    let runtimes: [Runtime]
    let steamApps: [SteamApp]
    let appVersion: String
    let updateRepo: String

    static func loadFromDisk() -> ReloadSnapshot {
        let agent = (try? String(contentsOf: AGENT, encoding: .utf8)) ?? ""
        var list: [Game] = []
        for gid in entries(META, dirs: true) {
            let m = META.appendingPathComponent(gid)
            let vdir = m.appendingPathComponent("versions")
            var versions: [Version] = []
            for vid in entries(vdir, dirs: true) {
                let vm = vdir.appendingPathComponent(vid)
                guard let exe = readText(vm.appendingPathComponent("exe")) else { continue }
                var built: Date? = nil
                if let s = readText(vm.appendingPathComponent("built")), let t = Double(s) {
                    built = Date(timeIntervalSince1970: t)
                }
                var diff: DiffInfo? = nil
                if let s = readText(vm.appendingPathComponent("diff")) {
                    let p = s.split(separator: " ").compactMap { Int64($0) }
                    if p.count == 4 {
                        diff = DiffInfo(added: Int(p[0]), changed: Int(p[1]), removed: Int(p[2]), delta: p[3])
                    }
                }
                let caps = entries(CAPTURES.appendingPathComponent(gid).appendingPathComponent(vid), dirs: false).count
                versions.append(Version(
                    id: vid, exe: exe,
                    source: readText(vm.appendingPathComponent("source")) ?? "",
                    built: built,
                    note: readText(vm.appendingPathComponent("note")) ?? "",
                    diff: diff, captures: caps))
            }
            if versions.isEmpty { continue }
            versions.sort { $0.id > $1.id }
            let args = readText(m.appendingPathComponent("args")) ?? ""
            list.append(Game(
                id: gid,
                name: readText(m.appendingPathComponent("name")) ?? gid,
                engine: readText(m.appendingPathComponent("engine")) ?? "other",
                fullscreen: args.contains("-screen-fullscreen 1") || args.contains("--fullscreen"),
                renderer: readText(m.appendingPathComponent("renderer")) ?? "auto",
                locale: readText(m.appendingPathComponent("locale")) ?? "ja",
                runtime: readText(m.appendingPathComponent("runtime")) ?? "",
                kioskIdle: Int(readText(m.appendingPathComponent("kiosk_idle")) ?? "") ?? 180,
                autostart: agent.contains("<string>\(gid)</string>"),
                icon: IconCache.shared.image(at: m.appendingPathComponent("icon.png")),
                versions: versions))
        }
        list.sort { ($0.versions.first?.id ?? "") > ($1.versions.first?.id ?? "") }

        let runtimes = entries(RUNTIMES, dirs: true)
            .filter { FileManager.default.fileExists(atPath: RUNTIMES.appendingPathComponent($0).appendingPathComponent("wine_path").path) }
            .sorted(by: >)
            .map { Runtime(id: $0, label: readText(RUNTIMES.appendingPathComponent($0).appendingPathComponent("label")) ?? $0) }

        var steamList: [SteamApp] = []
        if let dir = readText(META.appendingPathComponent("Steam").appendingPathComponent("steam_dir")) {
            let steamRoot = URL(fileURLWithPath: dir)
            let apps = steamRoot.appendingPathComponent("steamapps")
            for f in entries(apps, dirs: false) where f.hasPrefix("appmanifest_") && f.hasSuffix(".acf") {
                guard let text = try? String(contentsOf: apps.appendingPathComponent(f), encoding: .utf8),
                      let appid = acfValue(text, "appid"),
                      let name = acfValue(text, "name") else { continue }
                if appid == "228980" { continue }
                steamList.append(SteamApp(id: appid, name: name, icon: IconCache.shared.steamIcon(steamRoot, appid)))
            }
            steamList.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        let ver = readText(ROOT.appendingPathComponent("VERSION"))
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? "1.0.0"
        let repo = readText(META.appendingPathComponent("update_repo"))
            ?? readText(SRC.appendingPathComponent("update_repo"))
            ?? readText(BIN.appendingPathComponent("update_repo"))
            ?? ""

        return ReloadSnapshot(games: list, runtimes: runtimes, steamApps: steamList, appVersion: ver, updateRepo: repo)
    }
}

// MARK: - Store

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var games: [Game] = []
    @Published var runtimes: [Runtime] = []
    @Published var selection: String?
    @Published var busy: String?
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published var running: Set<String> = []
    @Published var failed: Set<String> = []
    @Published var kiosk: Set<String> = []
    @Published var highlight: String?
    @Published var isRecording = false
    @Published var steamApps: [SteamApp] = []
    @Published var hasLoadedOnce = false
    @Published var appVersion = "1.0.0"
    @Published var updateRepo = ""
    @Published var availableUpdate: UpdateInfo?
    @Published var dismissedUpdateVersion: String?
    @Published var showRepoPrompt = false

    private var queue: [URL] = []
    private var processing = false
    private var processes: [String: Process] = [:]
    private var started: [String: Date] = [:]
    private var stopping: Set<String> = []
    private var recorder: Process?
    private var timer: Timer?
    private var reloadGeneration: UInt64 = 0
    private var checkedUpdateOnLaunch = false

    var addScript: String { BIN.appendingPathComponent("add-game.sh").path }
    var launchScript: String { BIN.appendingPathComponent("launch.sh").path }
    var runtimeScript: String { BIN.appendingPathComponent("runtime.sh").path }
    var kioskScript: String { BIN.appendingPathComponent("kiosk.sh").path }
    var selfUpdateScript: String { BIN.appendingPathComponent("self-update.sh").path }
    var selectedGame: Game? { games.first { $0.id == selection } }

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in
                if !NSApp.isActive && Store.shared.kiosk.isEmpty { return }
                Store.shared.pollKiosk()
            }
        }
    }

    // MARK: load

    func reload(select selectID: String? = nil) {
        reloadGeneration &+= 1
        let gen = reloadGeneration
        pollKiosk()
        Task.detached(priority: .userInitiated) {
            let snap = ReloadSnapshot.loadFromDisk()
            await MainActor.run {
                let store = Store.shared
                guard gen == store.reloadGeneration else { return }
                if store.games != snap.games { store.games = snap.games }
                if store.runtimes != snap.runtimes { store.runtimes = snap.runtimes }
                if store.steamApps != snap.steamApps { store.steamApps = snap.steamApps }
                if store.appVersion != snap.appVersion { store.appVersion = snap.appVersion }
                if store.updateRepo != snap.updateRepo { store.updateRepo = snap.updateRepo }
                store.hasLoadedOnce = true
                if let selectID = selectID, snap.games.contains(where: { $0.id == selectID }) {
                    store.selection = selectID
                } else if store.selection == nil || !snap.games.contains(where: { $0.id == store.selection }) {
                    store.selection = snap.games.first?.id
                }
                if !store.checkedUpdateOnLaunch {
                    store.checkedUpdateOnLaunch = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        store.checkForUpdates(manual: false)
                    }
                }
            }
        }
    }

    // MARK: self-update

    func checkForUpdates(manual: Bool) {
        guard FileManager.default.fileExists(atPath: selfUpdateScript) else {
            if manual { errorMessage = "self-update.sh が見つかりません。PortDeckセットアップ.command を実行してください。" }
            return
        }
        let script = selfUpdateScript
        if manual { withAnimation { busy = "アップデートを確認中" } }
        Task { @MainActor in
            let r = await shell([script, "check"])
            if manual { withAnimation { self.busy = nil } }
            if r.status != 0 {
                if manual { self.errorMessage = r.out }
                return
            }
            let parts = r.out.components(separatedBy: "\t")
            let kind = parts.first ?? ""
            switch kind {
            case "available":
                if parts.count >= 3 {
                    let ver = parts[1]
                    let url = parts[2]
                    let notes = parts.count >= 4 ? parts[3] : ""
                    self.availableUpdate = UpdateInfo(version: ver, url: url, notes: notes)
                    if manual { self.dismissedUpdateVersion = nil }
                }
            case "uptodate":
                self.availableUpdate = nil
                if manual {
                    let v = parts.count >= 2 ? parts[1] : self.appVersion
                    self.notice = "PortDeck v\(v) は最新です"
                }
            case "unconfigured":
                if manual {
                    self.showRepoPrompt = true
                }
            default:
                break
            }
        }
    }

    func saveUpdateRepo(_ repoText: String) {
        let trimmed = repoText.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "https://github.com/", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return }
        let script = selfUpdateScript
        Task { @MainActor in
            let r = await shell([script, "set-repo", trimmed])
            if r.status != 0 {
                self.errorMessage = r.out
                return
            }
            self.updateRepo = trimmed
            self.checkForUpdates(manual: true)
        }
    }

    func applyUpdate() {
        guard let up = availableUpdate else { return }
        let script = selfUpdateScript
        withAnimation { busy = "PortDeck v\(up.version) に更新中…" }
        Task { @MainActor in
            let r = await shell([script, "apply", up.url])
            if r.status != 0 {
                withAnimation { self.busy = nil }
                self.errorMessage = r.out
                return
            }
            let pid = String(ProcessInfo.processInfo.processIdentifier)
            let appPath = HOME.appendingPathComponent("Applications/PortDeck.app").path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"", "_", pid, appPath]
            try? p.run()
            NSApp.terminate(nil)
        }
    }

    // MARK: steam

    func installSteam() {
        let script = addScript
        withAnimation { busy = "Steam をインストール中" }
        Task { @MainActor in
            let r = await shell([script, "steam-install"])
            withAnimation { self.busy = nil }
            if r.status != 0 { self.errorMessage = r.out; return }
            _ = await shell([script, "app", "Steam"])
            self.reload(select: "Steam")
        }
    }

    func launchSteamApp(_ appid: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [launchScript, "Steam", "latest", "-applaunch", appid]
        try? p.run()
    }

    func pollKiosk() {
        var alive: Set<String> = []
        for f in entries(RUNDIR, dirs: false) where f.hasPrefix("kiosk-") && f.hasSuffix(".pid") {
            let gid = String(f.dropFirst(6).dropLast(4))
            if let s = readText(RUNDIR.appendingPathComponent(f)), let pid = Int32(s), kill(pid, 0) == 0 {
                alive.insert(gid)
            }
        }
        if alive != kiosk { kiosk = alive }
    }

    // MARK: import

    func importItems(_ urls: [URL]) {
        queue.append(contentsOf: urls)
        if processing { return }
        processing = true
        Task { @MainActor in
            while !self.queue.isEmpty {
                let u = self.queue.removeFirst()
                withAnimation { self.busy = u.deletingPathExtension().lastPathComponent }
                let r = await shell([self.addScript, "import", u.path])
                if r.status != 0 {
                    self.errorMessage = r.out
                    continue
                }
                let parts = r.out.components(separatedBy: "\t")
                let gid = parts[0]
                let pr = await shell([self.addScript, "prefix", gid])
                if pr.status != 0 { self.errorMessage = pr.out }
                _ = await shell([self.addScript, "app", gid])
                self.reload(select: gid)
                if parts.count > 1 {
                    let k = "\(gid)/\(parts[1])"
                    self.highlight = k
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if self.highlight == k { withAnimation(.easeOut(duration: 0.8)) { self.highlight = nil } }
                    }
                }
            }
            withAnimation { self.busy = nil }
            self.processing = false
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.zip, .folder]
        if let exe = UTType(filenameExtension: "exe") { types.append(exe) }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK { importItems(panel.urls) }
    }

    // MARK: run

    func isRunning(_ gid: String) -> Bool { kiosk.contains(gid) || running.contains { $0.hasPrefix(gid + "/") } }
    func isRunning(_ gid: String, _ vid: String) -> Bool { running.contains("\(gid)/\(vid)") }

    func launch(_ gid: String, _ vid: String) {
        let k = "\(gid)/\(vid)"
        if processes[k] != nil || kiosk.contains(gid) { return }
        failed.remove(k)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [launchScript, gid, vid]
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            Task { @MainActor in Store.shared.finished(k, gid: gid, status: status) }
        }
        do { try p.run() } catch {
            errorMessage = error.localizedDescription
            return
        }
        processes[k] = p
        started[k] = Date()
        running.insert(k)
    }

    private func finished(_ k: String, gid: String, status: Int32) {
        let elapsed = Date().timeIntervalSince(started[k] ?? Date())
        processes[k] = nil
        started[k] = nil
        running.remove(k)
        if stopping.contains(gid) {
            if !isRunning(gid) { stopping.remove(gid) }
            return
        }
        if games.first(where: { $0.id == gid })?.engine == "steam" && status == 0 { return }
        if elapsed < 10 { failed.insert(k) }
    }

    func stop(_ gid: String) {
        stopping.insert(gid)
        let script = kiosk.contains(gid) ? kioskScript : launchScript
        let args = kiosk.contains(gid) ? [script, "--stop", gid] : [script, "--kill", gid]
        Task { @MainActor in
            _ = await shell(args)
            self.pollKiosk()
        }
    }

    func stopAll() {
        var ids = Set(running.map { String($0.split(separator: "/").first ?? "") })
        ids.formUnion(kiosk)
        for gid in ids where !gid.isEmpty { stop(gid) }
    }

    func toggle(_ gid: String, _ vid: String) {
        if isRunning(gid, vid) { stop(gid) } else { launch(gid, vid) }
    }

    func clearFailed(_ gid: String) { failed = failed.filter { !$0.hasPrefix(gid + "/") } }
    func hasFailed(_ gid: String) -> Bool { failed.contains { $0.hasPrefix(gid + "/") } }
    func openLog(_ gid: String) { NSWorkspace.shared.open(LOGS.appendingPathComponent("\(gid).log")) }

    // MARK: kiosk

    func startKiosk(_ gid: String) {
        stop(gid)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [kioskScript, gid]
        try? p.run()
        kiosk.insert(gid)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.stopping.remove(gid)
        }
    }

    func setAutostart(_ g: Game, _ on: Bool) {
        if on {
            let plist: [String: Any] = [
                "Label": "local.portdeck.kiosk",
                "ProgramArguments": ["/bin/bash", kioskScript, g.id],
                "RunAtLoad": true,
            ]
            try? FileManager.default.createDirectory(at: AGENT.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: AGENT)
            }
            for i in games.indices { games[i].autostart = (games[i].id == g.id) }
        } else if g.autostart {
            try? FileManager.default.removeItem(at: AGENT)
            if let idx = games.firstIndex(where: { $0.id == g.id }) { games[idx].autostart = false }
        }
    }

    // MARK: settings

    func setMeta(_ gid: String, _ key: String, _ value: String) {
        if let idx = games.firstIndex(where: { $0.id == gid }) {
            switch key {
            case "name": games[idx].name = value
            case "renderer": games[idx].renderer = value
            case "locale": games[idx].locale = value
            case "runtime": games[idx].runtime = value
            case "kiosk_idle": games[idx].kioskIdle = Int(value) ?? 180
            case "args": games[idx].fullscreen = value.contains("-screen-fullscreen 1") || value.contains("--fullscreen")
            default: break
            }
        }
        let url = META.appendingPathComponent(gid).appendingPathComponent(key)
        Task.detached(priority: .utility) { writeText(url, value) }
    }

    func setFullscreen(_ g: Game, _ on: Bool) {
        switch g.engine {
        case "unity": setMeta(g.id, "args", on ? "-screen-fullscreen 1" : "-screen-fullscreen 0 -screen-width 1280 -screen-height 720")
        case "godot": setMeta(g.id, "args", on ? "--fullscreen" : "--windowed")
        default: break
        }
    }

    func setNote(_ gid: String, _ vid: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let gi = games.firstIndex(where: { $0.id == gid }),
           let vi = games[gi].versions.firstIndex(where: { $0.id == vid }) {
            games[gi].versions[vi].note = t
        }
        let url = META.appendingPathComponent(gid).appendingPathComponent("versions").appendingPathComponent(vid).appendingPathComponent("note")
        Task.detached(priority: .utility) {
            if t.isEmpty { try? FileManager.default.removeItem(at: url) } else { writeText(url, t) }
        }
    }

    func rename(_ g: Game, to newName: String) {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        if n.isEmpty || n == g.name { return }
        if let idx = games.firstIndex(where: { $0.id == g.id }) { games[idx].name = n }
        let url = META.appendingPathComponent(g.id).appendingPathComponent("name")
        let script = addScript
        let gid = g.id
        Task {
            writeText(url, n)
            _ = await shell([script, "app", gid])
        }
    }

    func diffFiles(_ gid: String, _ vid: String) -> String {
        let url = META.appendingPathComponent(gid).appendingPathComponent("versions").appendingPathComponent(vid).appendingPathComponent("diff_files")
        let lines = (readText(url) ?? "").split(separator: "\n", omittingEmptySubsequences: true)
        let head = lines.prefix(400).joined(separator: "\n")
        return lines.count > 400 ? head + "\n…" : head
    }

    // MARK: files

    func versionDir(_ gid: String, _ vid: String) -> URL {
        ROOT.appendingPathComponent("games").appendingPathComponent(gid).appendingPathComponent(vid)
    }

    func reveal(_ g: Game, _ v: Version) {
        NSWorkspace.shared.activateFileViewerSelecting([versionDir(g.id, v.id).appendingPathComponent(v.exe)])
    }

    func openCaptures(_ gid: String, _ vid: String) {
        NSWorkspace.shared.open(CAPTURES.appendingPathComponent(gid).appendingPathComponent(vid))
    }

    private func trash(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    func deleteVersion(_ g: Game, _ v: Version) {
        if g.versions.count <= 1 { deleteGame(g); return }
        trash(versionDir(g.id, v.id))
        trash(META.appendingPathComponent(g.id).appendingPathComponent("versions").appendingPathComponent(v.id))
        reload()
        if v.id == g.versions.first?.id {
            let script = addScript
            let gid = g.id
            Task { @MainActor in
                _ = await shell([script, "app", gid])
                self.reload()
            }
        }
    }

    func deleteGame(_ g: Game) {
        if let w = readText(META.appendingPathComponent(g.id).appendingPathComponent("wrapper")) {
            trash(URL(fileURLWithPath: w))
        }
        if g.autostart { try? FileManager.default.removeItem(at: AGENT) }
        for sub in ["games", "meta", "prefixes", "captures"] {
            trash(ROOT.appendingPathComponent(sub).appendingPathComponent(g.id))
        }
        reload()
    }

    // MARK: engine & export

    func updateRuntime() {
        let script = runtimeScript
        withAnimation { busy = "エンジンを確認中" }
        Task { @MainActor in
            let r = await shell([script, "update"])
            withAnimation { self.busy = nil }
            if r.status != 0 {
                self.reload()
                self.errorMessage = r.out
                return
            }
            let parts = r.out.split(separator: " ")
            let rt = parts.count > 1 ? String(parts[1]) : ""
            let label = readText(RUNTIMES.appendingPathComponent(rt).appendingPathComponent("label")) ?? rt
            self.notice = r.out.hasPrefix("installed") ? "\(label) を追加しました" : "\(label) は最新です"
            self.reload()
        }
    }

    func exportInstaller(gameID: String? = nil) {
        let script = BIN.appendingPathComponent("export.sh").path
        let gid = gameID ?? "-"
        withAnimation { busy = "書き出し中" }
        Task { @MainActor in
            let r = await shell([script, gid])
            withAnimation { self.busy = nil }
            if r.status == 0 {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.out)])
            } else {
                self.errorMessage = r.out
            }
        }
    }

    // MARK: capture

    private func captureTarget() -> (gid: String, vid: String, window: CGWindowID?)? {
        var pidKey: [Int32: String] = [:]
        for (k, p) in processes where p.isRunning { pidKey[p.processIdentifier] = k }
        var directWindow: CGWindowID? = nil
        var directArea: CGFloat = 0
        var directKey: String? = nil
        var fallbackWindow: CGWindowID? = nil
        var fallbackArea: CGFloat = 0
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in info {
                guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = w[kCGWindowOwnerPID as String] as? Int32,
                      let num = w[kCGWindowNumber as String] as? UInt32 else { continue }
                let owner = ((w[kCGWindowOwnerName as String] as? String) ?? "").lowercased()
                var area: CGFloat = 0
                if let bd = w[kCGWindowBounds as String] as? NSDictionary,
                   let rect = CGRect(dictionaryRepresentation: bd as CFDictionary) {
                    area = rect.width * rect.height
                }
                if let key = pidKey[pid] {
                    if area > directArea {
                        directArea = area
                        directWindow = CGWindowID(num)
                        directKey = key
                    }
                } else if owner.contains("wine") || owner.hasSuffix(".exe") {
                    if area > fallbackArea {
                        fallbackArea = area
                        fallbackWindow = CGWindowID(num)
                    }
                }
            }
        }
        var k = directKey ?? running.first
        if k == nil, let gid = kiosk.first, let vid = games.first(where: { $0.id == gid })?.versions.first?.id {
            k = "\(gid)/\(vid)"
        }
        guard let key = k else { return nil }
        let parts = key.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1], directWindow ?? fallbackWindow)
    }

    private func captureURL(_ gid: String, _ vid: String, ext: String) -> URL {
        let dir = CAPTURES.appendingPathComponent(gid).appendingPathComponent(vid)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(captureDateFormatter.string(from: Date())).\(ext)")
    }

    func screenshot() {
        guard let t = captureTarget() else { NSSound.beep(); return }
        let url = captureURL(t.gid, t.vid, ext: "png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        if let w = t.window {
            p.arguments = ["-x", "-o", "-l", String(w), url.path]
        } else {
            p.arguments = ["-x", url.path]
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                NSSound(named: NSSound.Name("Pop"))?.play()
                Store.shared.reload()
            }
        }
        try? p.run()
    }

    func toggleRecording() {
        if let r = recorder {
            r.interrupt()
            recorder = nil
            isRecording = false
            NSSound(named: NSSound.Name("Pop"))?.play()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.reload()
            }
            return
        }
        guard let t = captureTarget() else { NSSound.beep(); return }
        let url = captureURL(t.gid, t.vid, ext: "mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-v", "-x", url.path]
        p.terminationHandler = { _ in
            Task { @MainActor in
                Store.shared.recorder = nil
                Store.shared.isRecording = false
                Store.shared.reload()
            }
        }
        do { try p.run() } catch { NSSound.beep(); return }
        recorder = p
        isRecording = true
        NSSound(named: NSSound.Name("Tink"))?.play()
    }
}

// MARK: - Global hot keys (⌃⌥Q / ⌃⌥S / ⌃⌥R)

func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hk = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    let id = hk.id
    Task { @MainActor in HotKeys.shared.actions[id]?() }
    return OSStatus(noErr)
}

@MainActor
final class HotKeys {
    static let shared = HotKeys()
    private var refs: [EventHotKeyRef?] = []
    var actions: [UInt32: () -> Void] = [:]

    func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, nil, nil)
        register(kVK_ANSI_Q, 1) { Store.shared.stopAll() }
        register(kVK_ANSI_S, 2) { Store.shared.screenshot() }
        register(kVK_ANSI_R, 3) { Store.shared.toggleRecording() }
    }

    private func register(_ key: Int, _ id: UInt32, _ action: @escaping () -> Void) {
        actions[id] = action
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x5044_434B), id: id)
        RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in HotKeys.shared.install() }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Store.shared.importItems(urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PortDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = Store.shared

    var body: some Scene {
        Window("PortDeck", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 820, minHeight: 480)
        }
        .defaultSize(width: 980, height: 620)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("アップデートを確認…") { store.checkForUpdates(manual: true) }
                Button("アップデート配信元を設定…") { store.showRepoPrompt = true }
            }
            CommandGroup(after: .newItem) {
                Button("ゲームを読み込む…") { store.openPanel() }
                    .keyboardShortcut("o")
                Divider()
                Button("Steam を追加") { store.installSteam() }
                Button("エンジンを更新") { store.updateRuntime() }
                Divider()
                Button("インストーラを書き出す（本体のみ）") { store.exportInstaller(gameID: nil) }
                if let g = store.selectedGame, g.engine != "steam" {
                    Button("「\(g.name)」同梱インストーラを書き出す") { store.exportInstaller(gameID: g.id) }
                }
            }
            CommandMenu("ゲーム") {
                Button("スクリーンショット") { store.screenshot() }
                    .keyboardShortcut("s", modifiers: [.control, .option])
                Button(store.isRecording ? "録画を停止" : "録画を開始") { store.toggleRecording() }
                    .keyboardShortcut("r", modifiers: [.control, .option])
                Divider()
                Button("すべて終了") { store.stopAll() }
                    .keyboardShortcut("q", modifiers: [.control, .option])
            }
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var dropTargeted = false
    @State private var renaming: Game?
    @State private var newName = ""
    @State private var repoDraft = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selection) {
                ForEach(store.games) { g in
                    GameRow(game: g, running: store.isRunning(g.id), kiosk: store.kiosk.contains(g.id))
                        .tag(g.id)
                        .contextMenu {
                            Button("名前を変更…") { newName = g.name; renaming = g }
                            Button("Finderで表示") { store.reveal(g, g.versions[0]) }
                            if g.engine != "steam" {
                                Button("同梱インストーラを書き出す") { store.exportInstaller(gameID: g.id) }
                            }
                            Divider()
                            Button("削除", role: .destructive) { store.deleteGame(g) }
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if let up = store.availableUpdate, store.dismissedUpdateVersion != up.version, store.busy == nil {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("PortDeck v\(up.version) が利用可能です").font(.callout.weight(.medium))
                            if !up.notes.isEmpty {
                                Text(up.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Button("今すぐ更新") { store.applyUpdate() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button { store.dismissedUpdateVersion = up.version } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.10))
                    Divider()
                }
                if store.hasLoadedOnce && store.runtimes.isEmpty && store.busy == nil {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        Text(FileManager.default.fileExists(atPath: store.runtimeScript)
                             ? "Wine エンジンがまだ入っていません"
                             : "初期セットアップが未完了です（PortDeckセットアップ.command を先に開いてください）")
                            .font(.callout)
                        Spacer()
                        if FileManager.default.fileExists(atPath: store.runtimeScript) {
                            Button("エンジンを取得") { store.updateRuntime() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.12))
                    Divider()
                }
                if let g = store.selectedGame {
                    GameDetail(game: g)
                } else {
                    EmptyDrop()
                }
            }
        }
        .overlay {
            if dropTargeted || store.busy != nil {
                DropOverlay(busy: store.busy)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if store.isRecording {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                    Text("REC").font(.caption.weight(.bold)).monospaced()
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(.regularMaterial))
                .padding(.top, 8)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            let group = DispatchGroup()
            let lock = NSLock()
            var urls: [(Int, URL)] = []
            for (idx, p) in providers.enumerated() {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        lock.lock()
                        urls.append((idx, url))
                        lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let ordered = urls.sorted { $0.0 < $1.0 }.map { $0.1 }
                if !ordered.isEmpty { Store.shared.importItems(ordered) }
            }
            return true
        }
        .alert("名前を変更", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("", text: $newName)
            Button("OK") {
                if let g = renaming { store.rename(g, to: newName) }
                renaming = nil
            }
            Button("キャンセル", role: .cancel) { renaming = nil }
        }
        .alert("アップデート配信元（GitHub）", isPresented: $store.showRepoPrompt) {
            TextField("owner/repo", text: $repoDraft)
            Button("保存して確認") { store.saveUpdateRepo(repoDraft) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("配布用 GitHub リポジトリを owner/repo 形式で入力してください（例: yourname/portdeck-releases）")
        }
        .onChange(of: store.showRepoPrompt) { _, showing in
            if showing { repoDraft = store.updateRepo }
        }
        .alert("うまくいきませんでした", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .alert(store.notice ?? "", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        }
        .onAppear { store.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.reload() }
    }
}

struct GameIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                    .overlay(
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: size * 0.42))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
    }
}

struct GameRow: View {
    let game: Game
    let running: Bool
    let kiosk: Bool

    var body: some View {
        HStack(spacing: 10) {
            GameIcon(image: game.icon, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(game.name).lineLimit(1)
                if let d = game.versions.first?.built {
                    Text(d, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if kiosk {
                Image(systemName: "play.tv.fill").font(.caption).foregroundStyle(.green)
            } else if running {
                Circle().fill(Color.green).frame(width: 7, height: 7)
            }
        }
        .padding(.vertical, 3)
    }
}

struct GameDetail: View {
    let game: Game
    @EnvironmentObject var store: Store
    @State private var showSettings = false
    @State private var showKiosk = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                GameIcon(image: game.icon, size: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.name)
                        .font(.system(size: 26, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Pill(text: game.engineLabel)
                        if let rt = store.runtimes.first(where: { $0.id == game.runtime }) { Pill(text: rt.label) }
                        if game.renderer != "auto" { Pill(text: game.renderer == "dxvk" ? "DXVK" : "DX11") }
                        if game.locale == "en" { Pill(text: "EN") }
                    }
                }
                Spacer()
                if game.canToggleScreen {
                    Picker("", selection: Binding(get: { game.fullscreen }, set: { store.setFullscreen(game, $0) })) {
                        Image(systemName: "macwindow").tag(false)
                        Image(systemName: "display").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                Button { showSettings.toggle() } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 15)).frame(width: 30, height: 26)
                }
                .buttonStyle(.bordered).controlSize(.large)
                .popover(isPresented: $showSettings, arrowEdge: .bottom) { GameSettingsView(game: game).environmentObject(store) }
                if game.engine != "steam" {
                    Button { showKiosk.toggle() } label: {
                        Image(systemName: store.kiosk.contains(game.id) ? "play.tv.fill" : "play.tv").font(.system(size: 15)).frame(width: 30, height: 26)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .tint(store.kiosk.contains(game.id) ? Color.green : nil)
                    .popover(isPresented: $showKiosk, arrowEdge: .bottom) { KioskView(game: game).environmentObject(store) }
                }
                BigPlayButton(game: game, version: game.versions[0])
            }
            .padding(24)

            if store.hasFailed(game.id) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("すぐに終了しました")
                    Spacer()
                    Button("ログ") { store.openLog(game.id) }
                    Button { store.clearFailed(game.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 9)
                .background(Color.orange.opacity(0.12))
            }

            Divider()

            if game.engine == "steam" {
                SteamLibraryView()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(game.versions.enumerated()), id: \.element.id) { item in
                            VersionRow(game: game, version: item.element, number: game.versions.count - item.offset, latest: item.offset == 0)
                            if item.offset < game.versions.count - 1 {
                                Divider().padding(.leading, 24)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }
}

struct SteamLibraryView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if store.steamApps.isEmpty {
            Image(systemName: "tray")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Color.secondary.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.steamApps) { app in
                        SteamAppRow(app: app)
                        Divider().padding(.leading, 24)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }
}

struct SteamAppRow: View {
    let app: SteamApp
    @EnvironmentObject var store: Store
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            GameIcon(image: app.icon, size: 32)
            Text(app.name).lineLimit(1)
            Spacer()
            Button { store.launchSteamApp(app.id) } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(hover ? Color.accentColor : Color.secondary.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(hover ? Color.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { store.launchSteamApp(app.id) }
    }
}

struct Pill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }
}

struct GameSettingsView: View {
    let game: Game
    @EnvironmentObject var store: Store

    var body: some View {
        Form {
            Picker("描画", selection: Binding(get: { game.renderer }, set: { store.setMeta(game.id, "renderer", $0) })) {
                Text("自動").tag("auto")
                if game.engine == "unity" { Text("DirectX 11").tag("d3d11") }
                Text("DXVK").tag("dxvk")
            }
            Picker("言語", selection: Binding(get: { game.locale }, set: { store.setMeta(game.id, "locale", $0) })) {
                Text("日本語").tag("ja")
                Text("English").tag("en")
            }
            Picker("エンジン", selection: Binding(get: { game.runtime }, set: { store.setMeta(game.id, "runtime", $0) })) {
                ForEach(store.runtimes) { rt in Text(rt.label).tag(rt.id) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 320)
    }
}

struct KioskView: View {
    let game: Game
    @EnvironmentObject var store: Store

    var body: some View {
        let on = store.kiosk.contains(game.id)
        VStack(alignment: .leading, spacing: 14) {
            Button {
                if on { store.stop(game.id) } else { store.startKiosk(game.id) }
            } label: {
                Label(on ? "展示モードを終了" : "展示モードで起動", systemImage: on ? "stop.fill" : "play.tv.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(on ? Color.red : Color.accentColor)
            Divider()
            Stepper(value: Binding(get: { game.kioskIdle / 60 }, set: { store.setMeta(game.id, "kiosk_idle", String(max(0, $0) * 60)) }), in: 0...30) {
                HStack {
                    Text("無操作でリセット")
                    Spacer()
                    Text(game.kioskIdle == 0 ? "オフ" : "\(game.kioskIdle / 60)分")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Toggle("ログイン時に展示モード", isOn: Binding(get: { game.autostart }, set: { store.setAutostart(game, $0) }))
        }
        .padding(16)
        .frame(width: 300)
    }
}

struct BigPlayButton: View {
    let game: Game
    let version: Version
    @EnvironmentObject var store: Store

    var body: some View {
        let running = store.isRunning(game.id, version.id) || store.kiosk.contains(game.id)
        Button {
            if running { store.stop(game.id) } else { store.launch(game.id, version.id) }
        } label: {
            Image(systemName: running ? "stop.fill" : "play.fill")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 26)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(running ? Color.red : Color.accentColor)
    }
}

struct VersionRow: View {
    let game: Game
    let version: Version
    let number: Int
    let latest: Bool
    @EnvironmentObject var store: Store
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    @State private var showDiff = false
    @FocusState private var focused: Bool

    var body: some View {
        let running = store.isRunning(game.id, version.id)
        let isNew = store.highlight == "\(game.id)/\(version.id)"
        let failed = store.failed.contains("\(game.id)/\(version.id)")
        HStack(spacing: 14) {
            Text("#\(number)")
                .font(.system(size: 15, weight: latest ? .bold : .regular, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(latest ? Color.accentColor : Color.secondary)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if failed {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                    }
                    if let b = version.built {
                        Text(b, format: .dateTime.year().month().day().hour().minute())
                            .monospacedDigit()
                            .fontWeight(latest ? .semibold : .regular)
                    }
                    if let d = version.diff {
                        Button { showDiff.toggle() } label: { DiffChip(diff: d) }
                            .buttonStyle(.plain)
                            .popover(isPresented: $showDiff, arrowEdge: .bottom) {
                                ScrollView {
                                    Text(store.diffFiles(game.id, version.id))
                                        .font(.system(size: 11, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(12)
                                }
                                .frame(width: 440, height: 300)
                            }
                    }
                }
                if editing {
                    TextField("", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .focused($focused)
                        .onSubmit { commit() }
                        .onExitCommand { editing = false }
                        .onAppear { focused = true }
                        .onChange(of: focused) { _, now in if !now && editing { commit() } }
                } else if !version.note.isEmpty {
                    Text(version.note).font(.callout).lineLimit(2)
                }
                Text(version.source)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if hover && !editing {
                Button {
                    draft = version.note
                    editing = true
                } label: {
                    Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if version.captures > 0 {
                Button { store.openCaptures(game.id, version.id) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "camera.fill")
                        Text("\(version.captures)").monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if let b = version.built {
                Text(b, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 60, alignment: .trailing)
            }
            Button {
                store.toggle(game.id, version.id)
            } label: {
                Image(systemName: running ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(running ? Color.red : ((hover || latest) ? Color.accentColor : Color.secondary.opacity(0.6)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(isNew ? Color.accentColor.opacity(0.14) : (hover ? Color.primary.opacity(0.04) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { if !editing { store.launch(game.id, version.id) } }
        .contextMenu {
            Button("メモを編集") { draft = version.note; editing = true }
            Button("Finderで表示") { store.reveal(game, version) }
            if version.captures > 0 { Button("キャプチャを開く") { store.openCaptures(game.id, version.id) } }
            Divider()
            Button("このビルドを削除", role: .destructive) { store.deleteVersion(game, version) }
        }
    }

    private func commit() {
        editing = false
        if draft != version.note { store.setNote(game.id, version.id, draft) }
    }
}

struct DiffChip: View {
    let diff: DiffInfo

    var body: some View {
        HStack(spacing: 6) {
            if diff.added > 0 { Text("+\(diff.added)").foregroundStyle(.green) }
            if diff.changed > 0 { Text("~\(diff.changed)").foregroundStyle(.orange) }
            if diff.removed > 0 { Text("−\(diff.removed)").foregroundStyle(.red) }
            if diff.added + diff.changed + diff.removed == 0 { Text("=").foregroundStyle(.secondary) }
            Text(signedBytes(diff.delta)).foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.1)))
    }
}

struct EmptyDrop: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .overlay(
                Image(systemName: "arrow.down.app")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(Color.secondary.opacity(0.5))
            )
            .padding(40)
    }
}

struct DropOverlay: View {
    let busy: String?

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                .padding(20)
            if let busy = busy {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(busy).font(.headline)
                }
            } else {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .transition(.opacity)
    }
}
