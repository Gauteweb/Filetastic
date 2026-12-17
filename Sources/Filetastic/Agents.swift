import AppKit
import SwiftUI

/// Kodeagentene Filetastic kan vise prosjekter for og starte i en mappe. Bare én av dem vises om gangen
/// (velges i Innstillinger, se [AgentSettings]), så grensesnittet ikke fylles med knapper.
enum Agent: String, CaseIterable, Identifiable, Sendable {
    case claude, codex, vibe, gemini

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .vibe: "Mistral Vibe"
        case .gemini: "Gemini CLI"
        }
    }

    /// Symbolet for prosjektene i sidepanelet og på knappen.
    var icon: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "terminal.fill"
        case .vibe: "wind"
        case .gemini: "sparkles"
        }
    }

    /// Fargen på knappen og på mappene i prosjektene, omtrent som i logoene.
    var color: NSColor {
        switch self {
        case .claude: NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        case .codex: NSColor(srgbRed: 0x5B / 255, green: 0x6B / 255, blue: 0xE8 / 255, alpha: 1)
        case .vibe: NSColor(srgbRed: 0xFA / 255, green: 0x50 / 255, blue: 0x0F / 255, alpha: 1)
        case .gemini: NSColor(srgbRed: 0x42 / 255, green: 0x85 / 255, blue: 0xF4 / 255, alpha: 1)
        }
    }

    /// Kommandoen agenten startes med.
    private var command: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .vibe: "vibe"
        case .gemini: "gemini"
        }
    }

    /// Kommandoen, om agenten er installert. Apper startet fra Finder får ikke brukerens PATH,
    /// så vi ser etter de vanlige installasjonsstedene.
    var cliPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var places = [
            "\(home)/.local/bin/\(command)",
            "/opt/homebrew/bin/\(command)",
            "/usr/local/bin/\(command)",
            "\(home)/.npm-global/bin/\(command)",
        ]
        switch self {
        case .claude: places.insert("\(home)/.claude/local/claude", at: 1)
        // Codex-appen har kommandoen med seg
        case .codex: places.append("/Applications/Codex.app/Contents/Resources/codex")
        case .vibe: places.append("\(home)/.cargo/bin/vibe")
        // MacPorts
        case .gemini: places.append("/opt/local/bin/gemini")
        }
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isInstalled: Bool { cliPath != nil }

    /// Argumentene som starter agenten med [prompt] som første beskjed (og lar den fortsette som vanlig).
    /// nil når vi ikke vet om agenten kan det.
    func promptArguments(_ prompt: String) -> [String]? {
        switch self {
        case .claude, .codex, .vibe: [prompt]
        case .gemini: ["-i", prompt]
        }
    }

    /// Agentene som er installert, i fast rekkefølge.
    static var installed: [Agent] { allCases.filter(\.isInstalled) }

    /// Egne navn og symboler for prosjektene, ett sett per agent.
    @MainActor var customizations: PlaceCustomizations {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .vibe: .vibe
        case .gemini: .gemini
        }
    }

    /// Mappene agenten har vært brukt i, sist brukte først. Leser filer, så kall den utenfor hovedtråden.
    nonisolated func projects() -> [Place] {
        let used: [String: Date]
        switch self {
        case .claude: used = AgentProjects.claude()
        case .codex: used = AgentProjects.codex()
        case .vibe: used = AgentProjects.vibe()
        case .gemini: used = AgentProjects.gemini()
        }
        return AgentProjects.places(used, icon: icon)
    }
}

/// Hvilken kodeagent som vises. Felles for alle vinduene og huskes mellom oppstarter.
@MainActor @Observable
final class AgentSettings {
    static let shared = AgentSettings()
    /// Sendes når agenten byttes, så vinduene kan lese prosjektene på nytt.
    static let changed = Notification.Name("FiletasticAgentChanged")

    /// Agenten brukeren har valgt. Uten noe valg: Claude Code.
    var preferred: Agent {
        didSet {
            guard preferred != oldValue else { return }
            UserDefaults.standard.set(preferred.rawValue, forKey: "agent")
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    private init() {
        preferred = Agent(rawValue: UserDefaults.standard.string(forKey: "agent") ?? "") ?? .claude
    }

    /// Agenten som vises: den valgte når den er installert, ellers den første som er installert. nil når ingen er det.
    var active: Agent? {
        preferred.isInstalled ? preferred : Agent.installed.first
    }
}

/// Leser hvor agentene har vært brukt. Hver funksjon gir mappen og når den sist ble brukt
/// (`.distantPast` når det ikke vites).
enum AgentProjects {
    /// Claude Code fører listen i `~/.claude.json` («projects»), og øktene ligger i
    /// `~/.claude/projects/<sti med - for tegn som ikke er bokstaver/tall>`; endringstiden på den mappen sier
    /// når prosjektet sist ble brukt.
    nonisolated static func claude() -> [String: Date] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = json["projects"] as? [String: Any]
        else { return [:] }
        let sessions = home.appendingPathComponent(".claude/projects")
        var found: [String: Date] = [:]
        for path in projects.keys {
            let p = URL(fileURLWithPath: path).standardizedFileURL.path
            let key = String(p.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            found[p] = (try? fm.attributesOfItem(atPath: sessions.appendingPathComponent(key).path)[.modificationDate] as? Date)
                ?? .distantPast
        }
        return found
    }

    /// Codex lagrer hver økt i `~/.codex/sessions/<år>/<måned>/<dag>/rollout-….jsonl`. Første linje
    /// («session_meta») har mappen i «cwd»; eldre økter har den i `<cwd>…</cwd>` lenger ned. Endringstiden på filen
    /// sier når økten sist ble brukt. Mapper som er godkjent i `~/.codex/config.toml` (`[projects."<sti>"]`) tas også med.
    nonisolated static func codex() -> [String: Date] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        var found: [String: Date] = [:]
        if let toml = try? String(contentsOf: root.appendingPathComponent("config.toml"), encoding: .utf8) {
            for path in matches(#"(?m)^\s*\[projects\.(?:"((?:[^"\\]|\\.)*)"|'([^']*)')\]"#, in: toml) {
                found[normalize(path)] = .distantPast
            }
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let e = fm.enumerator(at: root.appendingPathComponent("sessions"), includingPropertiesForKeys: keys) else { return found }
        var seen: Set<String> = []
        for case let file as URL in e where file.pathExtension == "jsonl" {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let modified = v.contentModificationDate ?? .distantPast
            seen.insert(file.path)
            let cwd = codexCache.cwd(file.path, modified: modified) {
                guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
                defer { try? h.close() }
                guard let data = try? h.read(upToCount: 256 * 1024), let text = String(data: data, encoding: .utf8)
                        ?? String(data: data.prefix(while: { $0 != 0 }), encoding: .ascii)
                else { return nil }
                return matches(#""cwd"\s*:\s*"((?:[^"\\]|\\.)*)""#, in: text, json: true).first
                    ?? matches(#"<cwd>([^<]+)</cwd>"#, in: text).first
            }
            guard let cwd else { continue }
            let p = normalize(cwd)
            if modified > found[p] ?? .distantPast { found[p] = modified }
        }
        codexCache.keep(seen)
        return found
    }

    /// Mistral Vibe lagrer hver økt i `~/.vibe/logs/session/…/meta.json` med mappen i
    /// «environment.working_directory» (eller «origin_directory») og tidene i «end_time» og «start_time».
    /// Eldre versjoner la øktene som JSON-filer rett i mappen, med de samme feltene under «metadata».
    /// Mapper som er godkjent i `~/.vibe/trusted_folders.toml` tas også med.
    nonisolated static func vibe() -> [String: Date] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".vibe")
        var found: [String: Date] = [:]
        if let toml = try? String(contentsOf: root.appendingPathComponent("trusted_folders.toml"), encoding: .utf8),
           let line = toml.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("trusted") }) {
            for path in matches(#""((?:[^"\\]|\\.)*)""#, in: String(line), json: true) {
                found[normalize(path)] = .distantPast
            }
        }
        let sessions = root.appendingPathComponent("logs/session")
        var files: [URL] = []
        for entry in (try? fm.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? [] {
            if entry.pathExtension == "json" {
                files.append(entry)
            } else {
                files.append(entry.appendingPathComponent("meta.json"))
                // Øktene ligger i en undermappe per type (som «unified»)
                for sub in (try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)) ?? [] {
                    files.append(sub.appendingPathComponent("meta.json"))
                }
            }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  var meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            if let inner = meta["metadata"] as? [String: Any] { meta = inner }
            let env = meta["environment"] as? [String: Any]
            guard let dir = env?["working_directory"] as? String ?? meta["origin_directory"] as? String else { continue }
            let time = (meta["end_time"] as? String ?? meta["start_time"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
                ?? (try? fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
                ?? .distantPast
            let p = normalize(dir)
            if time > found[p] ?? .distantPast { found[p] = time }
        }
        return found
    }

    /// Gemini CLI fører listen i `~/.gemini/projects.json` («projects»: sti → kortnavn), og øktene ligger i
    /// `~/.gemini/tmp/<kortnavn>/chats/session-….json(l)`; den nyeste endringstiden der sier når prosjektet sist
    /// ble brukt. Hver `tmp/<kortnavn>/` har også stien i `.project_root`, som brukes når listen mangler.
    /// Mapper som er godkjent i `~/.gemini/trustedFolders.json` (sti → «TRUST_FOLDER» o.l.) tas også med.
    /// Eldre versjoner (før omtrent 0.29) kalte mappene etter en SHA-256 av stien; dem kan vi ikke lese.
    nonisolated static func gemini() -> [String: Date] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        let tmp = root.appendingPathComponent("tmp")
        var slugs: [String: String] = [:]
        if let data = try? Data(contentsOf: root.appendingPathComponent("projects.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let projects = json["projects"] as? [String: String] {
            for (path, slug) in projects { slugs[normalize(path)] = slug }
        }
        for dir in (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
            guard let path = try? String(contentsOf: dir.appendingPathComponent(".project_root"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { continue }
            let p = normalize(path)
            if slugs[p] == nil { slugs[p] = dir.lastPathComponent }
        }
        var found: [String: Date] = [:]
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        for (path, slug) in slugs {
            let chats = tmp.appendingPathComponent(slug).appendingPathComponent("chats")
            let files = (try? fm.contentsOfDirectory(at: chats, includingPropertiesForKeys: keys)) ?? []
            found[path] = files
                .filter { $0.lastPathComponent.hasPrefix("session-") }
                .compactMap { try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate }
                .max() ?? .distantPast
        }
        if let data = try? Data(contentsOf: root.appendingPathComponent("trustedFolders.json")),
           let text = String(data: data, encoding: .utf8) {
            // Filen kan ha kommentarer; hver oppføring er «"sti": "NIVÅ"»
            let entries = matches(#""((?:[^"\\]|\\.)*)"\s*:\s*"(TRUST_FOLDER|TRUST_PARENT)""#, in: text, json: true)
            for path in entries where found[normalize(path)] == nil { found[normalize(path)] = .distantPast }
        }
        return found
    }

    /// Gjør mappene om til steder i sidepanelet, sist brukte først. Hjemmemappen, rotmappen og mapper som ikke
    /// finnes, tas ikke med. Mapper med samme navn får navnet på mappen over i parentes.
    nonisolated static func places(_ used: [String: Date], icon: String) -> [Place] {
        let fm = FileManager.default
        let homePath = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var found: [(url: URL, used: Date)] = []
        for (path, date) in used {
            var isDir: ObjCBool = false
            guard path != homePath, path != "/", fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            found.append((URL(fileURLWithPath: path), date))
        }
        found.sort { $0.used != $1.used ? $0.used > $1.used : $0.url.path < $1.url.path }
        let names = found.map { fm.displayName(atPath: $0.url.path) }
        return found.enumerated().map { i, p in
            var name = names[i]
            if names.filter({ $0 == name }).count > 1 {
                name += " (\(fm.displayName(atPath: p.url.deletingLastPathComponent().path)))"
            }
            return Place(url: p.url, name: name, icon: icon)
        }
    }

    private nonisolated static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// Første fangede gruppe som ikke er tom, for hvert treff. Med [json] tolkes den som en JSON-streng
    /// (så `\"` og `\\` blir riktige tegn).
    private nonisolated static func matches(_ pattern: String, in text: String, json: Bool = false) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            for g in 1..<m.numberOfRanges where m.range(at: g).location != NSNotFound {
                let s = ns.substring(with: m.range(at: g))
                guard json else { return s }
                let data = Data("\"\(s)\"".utf8)
                return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? String ?? s
            }
            return nil
        }
    }

    /// Mappen i hver Codex-økt, så filene bare leses på nytt når de er endret.
    private nonisolated static let codexCache = SessionCache()
}

/// Husker mappen for hver øktfil (etter sti og endringstid). Trådsikker.
private final class SessionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (modified: Date, cwd: String?)] = [:]

    func cwd(_ path: String, modified: Date, read: () -> String?) -> String? {
        lock.lock()
        let hit = entries[path]
        lock.unlock()
        if let hit, hit.modified == modified { return hit.cwd }
        let cwd = read()
        lock.lock()
        entries[path] = (modified, cwd)
        lock.unlock()
        return cwd
    }

    /// Glemmer filer som ikke finnes lenger.
    func keep(_ paths: Set<String>) {
        lock.lock()
        entries = entries.filter { paths.contains($0.key) }
        lock.unlock()
    }
}

// MARK: - Innstillinger

/// Innstillinger (⌘,): kodeagenten til venstre, tema og tekststørrelse til høyre.
struct SettingsDialog: View {
    var body: some View {
        PDialog(L("settings_title"), buttons: [.close()], width: 780) {
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 16) {
                    AgentSettingsColumn()
                    PDivider(color: PT.border.opacity(0.5))
                    FullDiskAccessInfo()
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                Rectangle().fill(PT.border.opacity(0.5)).frame(width: 1)
                ThemeSettings().frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// Kort forklaring om full disktilgang, med lenke til dokumentasjonen på GitHub. Under agentvalget i Innstillinger.
private struct FullDiskAccessInfo: View {
    static let docs = URL(string: "https://github.com/Gauteweb/Filetastic#access-to-protected-folders")!
    @ViewState private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings_fda")).bold().foregroundStyle(PT.text)
            Text(L("settings_fda_help"))
                .foregroundStyle(PT.muted)
                .font(.system(size: PF.small))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSWorkspace.shared.open(Self.docs)
            } label: {
                HStack(spacing: 6) {
                    Text(L("settings_fda_docs"))
                    Image(systemName: "arrow.up.right.square")
                }
                .font(.system(size: PF.small, weight: .semibold))
                .foregroundStyle(PT.link)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(hover ? PT.link.opacity(0.1) : Color.clear)
                .pBorder(PT.border)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(Self.docs.absoluteString)
        }
    }
}

/// Hvilken kodeagent som vises i sidepanelet, over fillisten og i menyene. Venstre kolonne i Innstillinger.
private struct AgentSettingsColumn: View {
    var body: some View {
        let settings = AgentSettings.shared
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings_agent")).bold().foregroundStyle(PT.text)
            Text(L("settings_agent_help"))
                .foregroundStyle(PT.muted)
                .font(.system(size: PF.small))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
            ForEach(Agent.allCases) { agent in
                let installed = agent.isInstalled
                let active = agent == settings.active
                HStack(spacing: 12) {
                    Image(systemName: agent.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color(nsColor: agent.color))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.name)
                            .fontWeight(active ? .bold : .regular)
                            .foregroundStyle(PT.text)
                        if !installed {
                            Text(L("settings_not_installed"))
                                .font(.system(size: PF.small))
                                .foregroundStyle(PT.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if active {
                        Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)).foregroundStyle(PT.topBarText)
                    }
                }
                .padding(8)
                .pBorder(active ? PT.border : PT.border.opacity(0.35))
                .opacity(installed ? 1 : 0.5)
                .contentShape(Rectangle())
                .onTapGesture { if installed { settings.preferred = agent } }
                .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
            }
            if Agent.installed.isEmpty {
                Text(L("settings_none_installed"))
                    .foregroundStyle(PT.muted)
                    .font(.system(size: PF.small))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
