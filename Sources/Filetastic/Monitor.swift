import AppKit
import Darwin
import SwiftUI

/// Det AI Monitor-panelet måler: kodeagentene, Claude-appen og editorene. Rekkefølgen er den de vises i.
enum MonitorGroup: Int, CaseIterable, Sendable {
    case claude, codex, vibe, gemini, claudeApp, vscode, t3

    init(_ agent: Agent) {
        switch agent {
        case .claude: self = .claude
        case .codex: self = .codex
        case .vibe: self = .vibe
        case .gemini: self = .gemini
        }
    }

    var name: String {
        switch self {
        case .claude: Agent.claude.name
        case .codex: Agent.codex.name
        case .vibe: Agent.vibe.name
        case .gemini: Agent.gemini.name
        case .claudeApp: L("monitor_claude_app")
        case .vscode: "VS Code"
        case .t3: "T3 Code"
        }
    }

    /// App-ID-en til gruppene som er apper.
    var bundleID: String? {
        switch self {
        case .claudeApp: "com.anthropic.claudefordesktop"
        case .vscode: "com.microsoft.VSCode"
        case .t3: Browser.t3BundleID
        default: nil
        }
    }

    /// Fargen i grafene. Ikke agentenes egne farger: flere av dem er for like til å skilles i samme graf, også for
    /// fargeblinde.
    var color: Color {
        let (dark, light): (UInt32, UInt32) = switch self {
        case .vscode: (0xFF338CED, 0xFF257DE0)
        case .claude: (0xFFE76624, 0xFFF47230)
        case .t3: (0xFF00A888, 0xFF00B894)
        case .claudeApp: (0xFFD28E05, 0xFFF2A600)
        case .vibe: (0xFFE24D8B, 0xFFEE7FAC)
        case .codex: (0xFF0AAC23, 0xFF008A17)
        case .gemini: (0xFF9887EF, 0xFF6A4CE2)
        }
        return HexColor(PT.c.light ? light : dark).color
    }
}

/// CPU i prosent av én kjerne (som i Aktivitetsmonitor) og minne i byte.
struct MonitorLoad: Equatable, Sendable {
    var cpu = 0.0
    var bytes: UInt64 = 0
}

/// En agent som kjører, med prosessene den har startet (bygging, tester, MCP-servere …) regnet med.
struct MonitorSession: Identifiable, Sendable {
    let id: ProcessKey
    let agent: Agent
    /// Mappen den ble startet i.
    let cwd: String
    let started: Date
    var load = MonitorLoad()
    /// Hvor mange prosesser den har startet.
    var children = 0
}

/// Øktene i samme prosjekt (git-repo eller mappe).
struct MonitorProject: Identifiable, Sendable {
    let path: String
    /// Rotmappen i repoet. nil utenfor git.
    let root: String?
    var sessions: [MonitorSession]
    var id: String { path }

    var name: String {
        path == FileManager.default.homeDirectoryForCurrentUser.path ? "~" : (path as NSString).lastPathComponent
    }
}

/// En prosess. Starttiden er med fordi macOS bruker prosess-ID-er om igjen.
struct ProcessKey: Hashable, Sendable {
    let pid: pid_t
    let started: Date
}

/// Måler CPU og minne for kodeagentene og editorene hvert andre sekund, men bare mens AI Monitor-panelet vises i et
/// vindu som synes. Felles for alle vinduene.
@MainActor @Observable
final class AIMonitor {
    static let shared = AIMonitor()

    struct Sample: Sendable {
        let time: Date
        /// Gruppene som kjørte da. CPU mangler (nil) når det ikke finnes en fersk måling å regne fra.
        let cpu: [MonitorGroup: Double]?
        let bytes: [MonitorGroup: UInt64]
    }

    nonisolated static let interval: TimeInterval = 2
    /// Så langt tilbake grafene går.
    nonisolated static let span: TimeInterval = 5 * 60
    /// Er det lengre mellom to målinger, har målingen stått stille (panelet var skjult), og linjen brytes.
    nonisolated static let gap: TimeInterval = 10

    private(set) var samples: [Sample] = []
    private(set) var projects: [MonitorProject] = []
    /// Siste push, pull og commit for hvert repo, etter rotmappen.
    private(set) var git: [String: GitTimes] = [:]

    @ObservationIgnored private var viewers: Set<UUID> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var previous: ProcessScan?

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AIMonitor.shared.update() }
        }
    }

    /// Et panel vises eller skjules.
    func show(_ viewer: UUID) { viewers.insert(viewer); update() }
    func hide(_ viewer: UUID) { viewers.remove(viewer); update() }

    private func update() {
        guard !viewers.isEmpty, Self.windowsVisible else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        scan()
        let t = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { AIMonitor.shared.scan() }
        }
        t.tolerance = 0.2
        // .common: også mens en meny er åpen eller det rulles
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static var windowsVisible: Bool {
        #if DEBUG
        // Et testbilde tas gjerne med vinduet bak andre vinduer
        if ProcessInfo.processInfo.environment["FILETASTIC_SNAPSHOT"] != nil { return true }
        #endif
        return NSApp.occlusionState.contains(.visible)
    }

    private func scan() {
        guard !running else { return }
        running = true
        var apps: [(MonitorGroup, String)] = []
        for g in MonitorGroup.allCases {
            guard let id = g.bundleID else { continue }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                if let path = app.bundleURL?.path { apps.append((g, path + "/")) }
            }
        }
        let before = previous
        let known = git
        Task.detached(priority: .utility) { [apps] in
            let scan = ProcessScan(apps: apps)
            let (sample, projects) = scan.compare(with: before)
            var times: [String: GitTimes] = [:]
            for root in Set(projects.compactMap(\.root)) { times[root] = GitTimes.read(root: root, known: known[root]) }
            await MainActor.run { [times] in
                let m = AIMonitor.shared
                m.running = false
                m.previous = scan
                m.samples.removeAll { sample.time.timeIntervalSince($0.time) > Self.span + Self.gap }
                m.samples.append(sample)
                m.projects = projects
                if m.git != times { m.git = times }
            }
        }
    }
}

// MARK: - Målingen

/// Prosessene som hører til en gruppe, på ett tidspunkt.
struct ProcessScan: Sendable {
    private struct Entry: Sendable {
        let group: MonitorGroup
        /// Agentprosessen den hører til. nil for appene.
        let session: ProcessKey?
        /// CPU-tiden den har brukt til nå, i nanosekunder.
        let cpuTime: UInt64
        let bytes: UInt64
    }

    private let time = Date()
    private let uptime = DispatchTime.now().uptimeNanoseconds
    private var entries: [ProcessKey: Entry] = [:]
    private var sessions: [ProcessKey: MonitorSession] = [:]

    /// [apps]: mappene til appene som kjører, med skråstrek til slutt.
    init(apps: [(MonitorGroup, String)]) {
        struct Proc {
            let key: ProcessKey
            let parent: pid_t
            var agent: Agent?
            var helper = false
            var app: MonitorGroup?
        }
        var procs: [pid_t: Proc] = [:]
        let me = getpid()
        for pid in AgentProcesses.allPids() where pid != me {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            // Feiler for prosesser som ikke er brukerens egne
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  let path = AgentProcesses.path(of: pid) else { continue }
            let started = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
            var p = Proc(key: ProcessKey(pid: pid, started: started), parent: pid_t(info.pbi_ppid))
            p.agent = Self.agent(pid, path: path)
            if p.agent == .claude { p.helper = Self.isClaudeHelper(pid) }
            if p.agent == nil { p.app = apps.first { path.hasPrefix($0.1) }?.0 }
            procs[pid] = p
        }

        /// Forelderen. En «forelder» som er startet senere, er en ny prosess med samme ID.
        func parent(_ p: Proc) -> Proc? {
            guard p.parent > 1, let q = procs[p.parent], q.key.started <= p.key.started else { return nil }
            return q
        }
        /// Agentprosessen [p] hører til: den nærmeste over (eller lik), men den øverste når agenten har startet
        /// seg selv på nytt (som node-skallet rundt Codex).
        func owner(_ p: Proc) -> Proc? {
            var current: Proc? = p
            while let c = current, c.agent == nil {
                // Apper agenten har åpnet, er ikke en del av økten
                if c.app != nil { return nil }
                current = parent(c)
            }
            guard var top = current else { return nil }
            current = parent(top)
            while let c = current, c.app == nil {
                if let a = c.agent {
                    guard a == top.agent, !c.helper else { break }
                    top = c
                }
                current = parent(c)
            }
            return top
        }

        for p in procs.values {
            let top = p.app == nil ? owner(p) : nil
            guard let group = p.app ?? top?.agent.map(MonitorGroup.init), let usage = Self.usage(p.key.pid) else { continue }
            var session: ProcessKey?
            if let top, !top.helper, let agent = top.agent {
                if sessions[top.key] == nil, let cwd = AgentProcesses.cwd(of: top.key.pid), cwd != "/" {
                    sessions[top.key] = MonitorSession(id: top.key, agent: agent, cwd: URL(fileURLWithPath: cwd).standardizedFileURL.path,
                                                       started: top.key.started)
                }
                session = top.key
            }
            entries[p.key] = Entry(group: group, session: session, cpuTime: usage.cpuTime, bytes: usage.bytes)
        }
    }

    /// Forbruket per gruppe og økt. CPU regnes fra tiden brukt siden [before].
    func compare(with before: ProcessScan?) -> (AIMonitor.Sample, [MonitorProject]) {
        var cpu: [MonitorGroup: Double] = [:]
        var bytes: [MonitorGroup: UInt64] = [:]
        var found = sessions
        let recent = before.flatMap { time.timeIntervalSince($0.time) < AIMonitor.gap && uptime > $0.uptime ? $0 : nil }
        for (key, e) in entries {
            var percent = 0.0
            if let recent {
                // En prosess som er startet siden sist, teller fra null
                let start = recent.entries[key]?.cpuTime ?? (key.started >= recent.time ? 0 : e.cpuTime)
                if e.cpuTime > start { percent = Double(e.cpuTime - start) / Double(uptime - recent.uptime) * 100 }
            }
            cpu[e.group, default: 0] += percent
            bytes[e.group, default: 0] += e.bytes
            if let s = e.session {
                found[s]?.load.cpu += percent
                found[s]?.load.bytes += e.bytes
                if s != key { found[s]?.children += 1 }
            }
        }
        var projects: [String: MonitorProject] = [:]
        // Eldste økt først, så radene ikke bytter plass
        for s in found.values.sorted(by: { ($0.started, $0.id.pid) < ($1.started, $1.id.pid) }) {
            let root = Git.root(of: s.cwd)
            projects[root ?? s.cwd, default: MonitorProject(path: root ?? s.cwd, root: root, sessions: [])].sessions.append(s)
        }
        let list = projects.values.sorted { ($0.sessions[0].started, $0.path) < ($1.sessions[0].started, $1.path) }
        return (AIMonitor.Sample(time: time, cpu: recent == nil ? nil : cpu, bytes: bytes), list)
    }

    private static func agent(_ pid: pid_t, path: String) -> Agent? {
        if let a = AgentProcesses.identify(pid) { return a }
        // Claude-appen har sin egen kopi av Claude Code
        if path.contains("/Application Support/Claude/claude-code"), path.hasSuffix("/claude") { return .claude }
        // Vibe kan kjøre som python med «Vibe CLI» som tittel, og har et hjelpeprogram i …/vibe/_bin/
        if path.contains("/vibe/_bin/") { return .vibe }
        if (path as NSString).lastPathComponent.lowercased().hasPrefix("python"),
           AgentProcesses.arguments(of: pid).first == "Vibe CLI" { return .vibe }
        return nil
    }

    /// Bakgrunnsprosessene til Claude Code (nettlesertillegget, bakgrunnstjenesten og økten den holder klar). De
    /// regnes med i forbruket, men er ikke økter.
    private static func isClaudeHelper(_ pid: pid_t) -> Bool {
        let args = AgentProcesses.arguments(of: pid).dropFirst()
        return args.first == "daemon" || !Set(["--chrome-native-host", "--bg-pty-host", "--bg-spare"]).isDisjoint(with: args)
    }

    /// CPU-tiden kommer i mach-tikk, som ikke er nanosekunder på Apple Silicon.
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// CPU-tid og minne («Minne»-kolonnen i Aktivitetsmonitor).
    private static func usage(_ pid: pid_t) -> (cpuTime: UInt64, bytes: UInt64)? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0 }
        }
        guard ok else { return nil }
        return ((info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom), info.ri_phys_footprint)
    }
}

// MARK: - Git

/// Når repoet sist ble pushet, pullet og committet. Push og pull leses fra reflogen, så bare det som er gjort fra denne
/// maskinen er med, og bare når det var noe nytt.
struct GitTimes: Equatable, Sendable {
    /// Siste push, uansett gren.
    var push: Date?
    var pull: Date?
    /// Siste commit på grenen som er sjekket ut.
    var commit: Date?
    var subject: String?
    /// Endringstidene til filene tidspunktene kommer fra. Git kjøres bare på nytt når de er endret.
    private var signature: [Date?] = []

    static func read(root: String, known: GitTimes?) -> GitTimes? {
        guard Git.path != nil, let dir = Git.gitDir(of: root) else { return nil }
        // I en worktree ligger remotene i hovedrepoet
        var common = dir
        if let text = try? String(contentsOfFile: dir + "/commondir", encoding: .utf8) {
            let p = text.trimmingCharacters(in: .whitespacesAndNewlines)
            common = p.hasPrefix("/") ? p : ((dir as NSString).appendingPathComponent(p) as NSString).standardizingPath
        }
        let logs = remoteLogs(common)
        let signature = [dir + "/HEAD", dir + "/logs/HEAD"].map(modified) + [logs.first?.modified]
        if let known, known.signature == signature { return known }

        var t = GitTimes()
        t.signature = signature
        for log in logs {
            // Nyeste først: en logg som ikke er endret siden den nyeste pushen, kan ikke ha en nyere
            if let push = t.push, log.modified < push { break }
            if let date = lastPush(log.path), date > t.push ?? .distantPast { t.push = date }
        }
        t.pull = lastPull(root)
        if let text = line(["log", "-1", "--no-show-signature", "--format=%ct %s"], root),
           let space = text.firstIndex(of: " "), let time = TimeInterval(text[..<space]) {
            t.commit = Date(timeIntervalSince1970: time)
            t.subject = String(text[text.index(after: space)...])
        }
        return t
    }

    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Reflogene til grenene på remotene, sist endret først.
    private static func remoteLogs(_ common: String) -> [(path: String, modified: Date)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let files = FileManager.default.enumerator(at: URL(fileURLWithPath: common + "/logs/refs/remotes"), includingPropertiesForKeys: keys)
        return (files?.compactMap { $0 as? URL } ?? []).compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let date = v.contentModificationDate else { return nil }
            return (url.path, date)
        }.sorted { $0.modified > $1.modified }
    }

    /// Den siste pushen i en reflog. Linjene er «gammel ny navn <e-post> tid tidssone<tab>melding», nyeste til slutt.
    private static func lastPush(_ path: String) -> Date? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, parts[1].hasPrefix("update by push"),
                  let time = parts[0].split(separator: " ").suffix(2).first.flatMap({ TimeInterval($0) }) else { continue }
            return Date(timeIntervalSince1970: time)
        }
        return nil
    }

    private static func lastPull(_ root: String) -> Date? {
        guard let text = line(["log", "-g", "-1", "--no-show-signature", "--grep-reflog=^pull", "--date=unix", "--format=%gd", "HEAD", "--"], root),
              let open = text.range(of: "@{", options: .backwards),
              let time = TimeInterval(text[open.upperBound...].dropLast()) else { return nil }
        return Date(timeIntervalSince1970: time)
    }

    private static func line(_ args: [String], _ root: String) -> String? {
        let r = Git.run(args, in: root, timeout: 10)
        guard r.ok, let first = r.output.split(separator: "\n").first else { return nil }
        return String(first)
    }
}
