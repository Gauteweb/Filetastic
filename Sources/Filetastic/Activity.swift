import AppKit
import Darwin
import SwiftUI

/// Om kodeagenten kjører i prosjektene og worktreene, og om den jobber eller venter på brukeren.
/// Sjekkes hvert tredje sekund mens et vindu i Filetastic synes på skjermen, også når en annen app er aktiv (som
/// terminalen agenten kjører i). Når ingen vinduer synes (skjult, minimert eller dekket), stopper sjekken.
@MainActor @Observable
final class AgentActivity {
    static let shared = AgentActivity()

    enum State: Equatable, Sendable {
        /// Agenten kjører og har skrevet til økten nylig.
        case working
        /// Agenten kjører, men økten har stått stille en stund.
        case waiting
    }

    struct Entry: Equatable, Sendable {
        let state: State
        /// Hvor mange agentprosesser som kjører i mappen.
        let count: Int
    }

    /// Tilstanden for hvert prosjekt og hver worktree (etter sti). Mapper uten agent er ikke med.
    private(set) var entries: [String: Entry] = [:]

    /// Så lenge kan økten stå stille før agenten regnes som ventende. Lange verktøykall (bygging, tester)
    /// skriver ikke til økten underveis, så grensen er romslig.
    nonisolated static let quietLimit: TimeInterval = 30

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if NSApp.occlusionState.contains(.visible) { AgentActivity.shared.start() } else { AgentActivity.shared.stop() }
            }
        }
    }

    func entry(for path: String) -> Entry? { entries[path] }

    /// Begynner å sjekke (med en gang, og så hvert tredje sekund).
    func start() {
        guard timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { AgentActivity.shared.scan() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func scan() {
        guard !running, let agent = AgentFolders.shared.agent else {
            if AgentFolders.shared.agent == nil, !entries.isEmpty { entries = [:] }
            return
        }
        let folders = AgentFolders.shared.paths
        running = true
        Task.detached(priority: .utility) {
            let found = AgentProcesses.activity(agent: agent, folders: folders)
            await MainActor.run {
                let s = AgentActivity.shared
                s.running = false
                if s.entries != found { s.entries = found }
            }
        }
    }
}

/// Finner agentprosessene og mappen de kjører i, og ser hvor nylig økten deres ble endret.
enum AgentProcesses {
    /// Tilstanden for hver av [folders] (prosjekter og worktrees) der [agent] kjører. En prosess i en undermappe
    /// regnes til den nærmeste av mappene over seg.
    nonisolated static func activity(agent: Agent, folders: Set<String>) -> [String: AgentActivity.Entry] {
        var cwds: [String: [String]] = [:]
        for (a, cwd) in running() where a == agent {
            guard let folder = nearest(cwd, in: folders) else { continue }
            cwds[folder, default: []].append(cwd)
        }
        var result: [String: AgentActivity.Entry] = [:]
        let now = Date()
        for (folder, list) in cwds {
            let last = Set(list).compactMap { lastActivity(agent: agent, cwd: $0) }.max()
            let working = last.map { now.timeIntervalSince($0) < AgentActivity.quietLimit } ?? false
            result[folder] = AgentActivity.Entry(state: working ? .working : .waiting, count: list.count)
        }
        return result
    }

    /// Den nærmeste mappen i [folders] som er [path] eller ligger over den.
    private nonisolated static func nearest(_ path: String, in folders: Set<String>) -> String? {
        var p = path
        while !p.isEmpty, p != "/" {
            if folders.contains(p) { return p }
            p = (p as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: Prosessene

    /// Agentprosessene til brukeren og mappen de står i.
    nonisolated static func running() -> [(Agent, String)] {
        let me = getpid()
        var result: [(Agent, String)] = []
        for pid in allPids() where pid != me {
            guard let agent = identify(pid), let cwd = cwd(of: pid), cwd != "/" else { continue }
            result.append((agent, URL(fileURLWithPath: cwd).standardizedFileURL.path))
        }
        return result
    }

    nonisolated static func allPids() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(n, 0))).filter { $0 > 0 }
    }

    /// Stien til programmet.
    nonisolated static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }

    /// Hvilken agent prosessen er, ut fra programmet og (for node og python) argumentene.
    nonisolated static func identify(_ pid: pid_t) -> Agent? {
        guard let path = path(of: pid) else { return nil }
        // Appene (Claude, Codex …) har egne prosesser som ikke er kommandolinjeagenten
        if path.contains(".app/Contents/") && !path.hasSuffix("/Resources/codex") { return nil }
        let name = (path as NSString).lastPathComponent
        // Claude Code sitt eget program heter etter versjonen (…/claude/versions/2.1.348)
        if path.contains("/claude/versions/") || name == "claude" { return .claude }
        if name == "codex" || name.hasPrefix("codex-") { return .codex }
        if name == "gemini" { return .gemini }
        if name == "vibe" || name == "vibe-rs" { return .vibe }
        // Node og Python: se på argumentene
        guard name.hasPrefix("node") || name.hasPrefix("python") || name == "bun" else { return nil }
        let args = arguments(of: pid).joined(separator: " ")
        if args.contains("@anthropic-ai/claude-code") || args.contains("/bin/claude") { return .claude }
        if args.contains("@openai/codex") || args.contains("/bin/codex") { return .codex }
        if args.contains("@google/gemini-cli") || args.contains("gemini-cli") || args.contains("/bin/gemini") { return .gemini }
        if args.contains("/bin/vibe") || args.contains("vibe/cli") { return .vibe }
        return nil
    }

    /// Mappen prosessen står i. nil for prosesser som ikke er brukerens egne.
    nonisolated static func cwd(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    /// Argumentene prosessen ble startet med (KERN_PROCARGS2: antall, programstien, så argumentene).
    nonisolated static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0 else { return [] }
        let argc = data.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        // Programstien, og nullene etter den
        while i < size, data[i] != 0 { i += 1 }
        while i < size, data[i] == 0 { i += 1 }
        var args: [String] = []
        while i < size, args.count < Int(argc) {
            let start = i
            while i < size, data[i] != 0 { i += 1 }
            args.append(String(decoding: data[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    // MARK: Øktene

    /// Når agenten sist skrev til en økt i [cwd]. nil når det ikke vites.
    nonisolated static func lastActivity(agent: Agent, cwd: String) -> Date? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        func newest(_ dir: URL, where keep: (URL) -> Bool = { _ in true }) -> Date? {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter(keep)
                .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
                .max()
        }
        switch agent {
        case .claude:
            let key = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            return newest(home.appendingPathComponent(".claude/projects/\(key)")) { $0.pathExtension == "jsonl" }
        case .gemini:
            guard let dir = AgentSessions.geminiProjectDir(cwd) else { return nil }
            return newest(dir.appendingPathComponent("chats"))
        case .codex:
            // Øktene ligger etter dato; i dag og i går holder for en økt som kjører
            let cal = Calendar.current
            var latest: Date?
            for offset in [0, -1] {
                guard let day = cal.date(byAdding: .day, value: offset, to: Date()) else { continue }
                let c = cal.dateComponents([.year, .month, .day], from: day)
                let dir = home.appendingPathComponent(String(format: ".codex/sessions/%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0))
                for file in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                where file.pathExtension == "jsonl" {
                    guard let m = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          m > latest ?? .distantPast,
                          AgentSessions.codexCwd(file, modified: m) == cwd else { continue }
                    latest = m
                }
            }
            return latest
        case .vibe:
            // Hver økt er en mappe med meta.json (mappen i «environment.working_directory») og loggfiler som
            // skrives til underveis
            let unified = home.appendingPathComponent(".vibe/logs/session/unified")
            var latest: Date?
            for dir in (try? fm.contentsOfDirectory(at: unified, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                      let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                let env = meta["environment"] as? [String: Any]
                guard let wd = env?["working_directory"] as? String ?? meta["origin_directory"] as? String,
                      URL(fileURLWithPath: wd).standardizedFileURL.path == cwd else { continue }
                for d in [dir, dir.appendingPathComponent("journal"), dir.appendingPathComponent("logs")] {
                    if let m = newest(d), m > latest ?? .distantPast { latest = m }
                }
            }
            return latest
        }
    }
}

/// Merket ved et prosjekt eller en worktree: pulserende prikk når agenten jobber, ring når den venter på deg.
struct ActivityBadge: View {
    let path: String
    let agent: Agent

    var body: some View {
        if let e = AgentActivity.shared.entry(for: path) {
            Group {
                if e.state == .working {
                    PulsingDot(color: agent.color).frame(width: 9, height: 9)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color(nsColor: agent.color))
                }
            }
                .help(ActivityBadge.text(e, agent))
                .accessibilityLabel(ActivityBadge.text(e, agent))
        }
    }

    static func text(_ e: AgentActivity.Entry, _ agent: Agent) -> String {
        let base = L(e.state == .working ? "activity_working" : "activity_waiting", agent.name)
        return e.count > 1 ? base + " · " + Lp("activity_sessions", e.count) : base
    }
}

/// En prikk som pulserer. Animasjonen går i Core Animation, utenfor appen: `symbolEffect(.pulse)` tegner den på nytt i
/// appen for hvert bilde, så lenge agenten jobber.
private struct PulsingDot: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) { view.color = color }

    final class DotView: NSView {
        var color = NSColor.clear { didSet { if color != oldValue { needsDisplay = true } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }

        /// Klikk går til raden under.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            layer?.add(pulse, forKey: "pulse")
        }
    }
}
