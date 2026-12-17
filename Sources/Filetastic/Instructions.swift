import AppKit
import SwiftUI

/// Hvem en instruksfil gjelder for.
enum InstructionGroup: Int, CaseIterable, Sendable {
    /// Ligger i prosjektet og deles med de andre som jobber i det.
    case project
    /// Bare for deg i dette prosjektet (ikke i git).
    case personal
    /// For alle prosjektene dine.
    case global
    /// Det agenten selv har skrevet ned om prosjektet.
    case memory

    var title: String {
        switch self {
        case .project: L("instr_group_project")
        case .personal: L("instr_group_personal")
        case .global: L("instr_group_global")
        case .memory: L("instr_group_memory")
        }
    }
}

/// En fil som styrer agenten i et prosjekt.
struct InstructionFile: Identifiable, Hashable, Sendable {
    let url: URL
    let group: InstructionGroup
    /// Stien som vises: relativ til prosjektet, eller med ~ for hjemmemappen.
    let label: String

    var id: String { url.path }
}

extension Agent {
    /// Filen agenten leser i prosjektroten, og som `/init` lager.
    var instructionFileName: String {
        switch self {
        case .claude: "CLAUDE.md"
        case .codex, .vibe: "AGENTS.md"
        case .gemini: "GEMINI.md"
        }
    }

    /// Kommandoen som får agenten til å lage instruksfilen ut fra koden. nil når agenten ikke har en.
    var initCommand: String? {
        switch self {
        case .claude, .codex, .gemini: "/init"
        case .vibe: nil
        }
    }

    /// Filene som kan finnes, relativt til prosjektet eller hjemmemappen.
    private var candidates: [(path: String, group: InstructionGroup, inHome: Bool)] {
        switch self {
        case .claude:
            [("CLAUDE.md", .project, false), (".claude/CLAUDE.md", .project, false),
             ("CLAUDE.local.md", .personal, false), (".claude/CLAUDE.md", .global, true)]
        case .codex:
            [("AGENTS.override.md", .project, false), ("AGENTS.md", .project, false),
             (".codex/AGENTS.override.md", .global, true), (".codex/AGENTS.md", .global, true)]
        case .gemini:
            [("GEMINI.md", .project, false), (".gemini/GEMINI.md", .global, true)]
        case .vibe:
            [("AGENTS.md", .project, false), (".vibe/AGENTS.md", .global, true)]
        }
    }

    /// Instruksfilene som finnes for prosjektet [folder], gruppert og i fast rekkefølge.
    nonisolated func instructionFiles(in folder: URL) -> [InstructionFile] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var found: [InstructionFile] = []
        func add(_ url: URL, _ group: InstructionGroup, _ label: String) {
            guard fm.fileExists(atPath: url.path), !found.contains(where: { $0.url.path == url.path }) else { return }
            found.append(InstructionFile(url: url, group: group, label: label))
        }
        let path = folder.standardizedFileURL.path
        let projectNames = candidates.filter { $0.group == .project && !$0.inHome }.map(\.path)
        // Mappene over prosjektet: Claude Code leser instruksfiler helt opp (unntatt rotmappen), de andre opp til
        // roten i git-repoet
        var parents: [URL] = []
        let stop = self == .claude ? "/" : Git.root(of: path)
        if let stop, stop != path {
            var p = (path as NSString).deletingLastPathComponent
            while p != "/", p.count >= stop.count {
                parents.insert(URL(fileURLWithPath: p), at: 0)
                if p == stop { break }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        for dir in parents {
            for name in projectNames + (self == .claude ? ["CLAUDE.local.md"] : []) {
                let url = dir.appendingPathComponent(name)
                add(url, name == "CLAUDE.local.md" ? .personal : .project, (url.path as NSString).abbreviatingWithTildeInPath)
            }
        }
        for c in candidates {
            let url = (c.inHome ? home : folder).appendingPathComponent(c.path)
            add(url, c.group, c.inHome ? "~/" + c.path : c.path)
        }
        if self == .claude {
            // Uten CLAUDE.md-filer leser Claude Code AGENTS.md i stedet
            if !found.contains(where: { $0.group == .project || $0.group == .personal }) {
                for dir in parents + [folder] {
                    for name in ["AGENTS.md", ".claude/AGENTS.md"] {
                        let url = dir.appendingPathComponent(name)
                        add(url, .project, dir == folder ? name : (url.path as NSString).abbreviatingWithTildeInPath)
                    }
                }
            }
            // Reglene i .claude/rules (også i undermapper) gjelder også
            for (base, group, prefix) in [(folder, InstructionGroup.project, ""), (home, .global, "~/")] {
                let rules = base.appendingPathComponent(".claude/rules")
                guard let e = fm.enumerator(at: rules, includingPropertiesForKeys: nil) else { continue }
                let files = e.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
                for f in files { add(f, group, prefix + ".claude/rules/" + String(f.path.dropFirst(rules.path.count + 1))) }
            }
            // Organisasjonens instruksfil
            add(URL(fileURLWithPath: "/Library/Application Support/ClaudeCode/CLAUDE.md"), .global,
                "/Library/Application Support/ClaudeCode/CLAUDE.md")
            // Minnet Claude Code skriver selv: ~/.claude/projects/<sti med ->/memory/, MEMORY.md først. Stien er roten
            // i git-repoet (så undermapper deler minne), ellers prosjektmappen.
            let base = Git.root(of: path) ?? path
            let key = String(base.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            addMemory(home.appendingPathComponent(".claude/projects/\(key)/memory"))
        }
        if self == .gemini, let dir = AgentSessions.geminiProjectDir(path) {
            // Gemini sitt private minne for prosjektet (eldre versjoner: GEMINI.md i samme mappe)
            let memory = dir.appendingPathComponent("memory")
            add(memory.appendingPathComponent("MEMORY.md"), .memory, "MEMORY.md")
            if !found.contains(where: { $0.group == .memory }) {
                add(memory.appendingPathComponent("GEMINI.md"), .memory, "GEMINI.md")
            }
        }
        func addMemory(_ memory: URL) {
            let files = ((try? fm.contentsOfDirectory(at: memory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "md" }
                .sorted { a, b in
                    if (a.lastPathComponent == "MEMORY.md") != (b.lastPathComponent == "MEMORY.md") { return a.lastPathComponent == "MEMORY.md" }
                    return a.lastPathComponent < b.lastPathComponent
                }
            for f in files { add(f, .memory, f.lastPathComponent) }
        }
        // Stabil sortering etter gruppe (rekkefølgen innen gruppen beholdes)
        return found.enumerated().sorted { a, b in
            a.element.group.rawValue != b.element.group.rawValue ? a.element.group.rawValue < b.element.group.rawValue : a.offset < b.offset
        }.map(\.element)
    }
}

extension Browser {
    /// Åpner en instruksfil i Visual Studio Code, eller i standardappen når VS Code ikke er installert.
    func openInstruction(_ url: URL) {
        if let vscode = vscodeApp {
            NSWorkspace.shared.open([url], withApplicationAt: vscode, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Starter agenten med `/init`, så den lager instruksfilen ut fra koden.
    func createInstructions(in folder: URL) {
        guard let agent, let command = agent.initCommand else { return }
        openInAgent(folder, arguments: [command])
    }
}

/// Menypunktene for instruksfilene: én seksjon per gruppe, og et klikk på en fil åpner den (se openInstruction).
/// Uten filer i prosjektet tilbys det å la agenten lage en.
struct InstructionMenuItems: View {
    let agent: Agent
    let folder: URL
    let files: [InstructionFile]
    @Environment(Browser.self) private var b

    var body: some View {
        ForEach(InstructionGroup.allCases, id: \.self) { group in
            let list = files.filter { $0.group == group }
            if !list.isEmpty {
                Section(group.title) {
                    ForEach(list) { f in
                        Button(f.label) { b.openInstruction(f.url) }
                    }
                }
            }
        }
        if !files.contains(where: { $0.group == .project }) {
            if !files.isEmpty { Divider() }
            if agent.initCommand != nil {
                Button(L("instr_create", agent.instructionFileName, agent.name)) { b.createInstructions(in: folder) }
            } else {
                Text(L("instr_none", agent.instructionFileName))
            }
        }
    }
}
