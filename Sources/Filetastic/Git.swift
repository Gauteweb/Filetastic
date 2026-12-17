import AppKit
import CoreServices
import SwiftUI

/// Hvordan en fil er endret i forhold til siste commit. Rekkefølgen er alvorlighet: en mappe viser den
/// alvorligste endringen i filene under seg.
enum GitChange: Int, Comparable, Sendable {
    case untracked, added, modified, deleted, conflict

    static func < (a: GitChange, b: GitChange) -> Bool { a.rawValue < b.rawValue }

    /// Bokstaven ved filnavnet, som i VS Code.
    var letter: String {
        switch self {
        case .untracked: "U"
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .conflict: "!"
        }
    }

    var color: Color {
        switch self {
        case .untracked, .added: PT.green
        case .modified: PT.orange
        case .deleted, .conflict: PT.red
        }
    }

    var help: String {
        switch self {
        case .untracked: L("git_untracked")
        case .added: L("git_added")
        case .modified: L("git_modified")
        case .deleted: L("git_deleted")
        case .conflict: L("git_conflict")
        }
    }
}

/// Tilstanden til git-repoet mappen ligger i: grenen og hvilke filer som er endret.
struct GitState: Equatable, Sendable {
    /// Rotmappen i repoet (der `.git` ligger), med samme sti som mappen som vises (lenker ikke fulgt).
    let root: String
    /// Grenen, eller den forkortede commiten når ingen gren er sjekket ut.
    let branch: String
    /// Hvor repoet ligger: «GitHub», «GitLab», «Bitbucket», «Codeberg», «Forgejo» eller «Gitea» ut fra adressen
    /// til remoten, ellers «Git».
    var host = "Git"
    /// Commits foran og bak grenen den følger. nil uten upstream.
    let ahead: Int?
    let behind: Int?
    /// Endrede filer (og mapper som ikke spores i det hele tatt), med full sti.
    let files: [String: GitChange]
    /// Mapper som har endringer under seg, med den alvorligste endringen.
    let folders: [String: GitChange]
    /// Alle endringene i repoet, også slettede filer.
    let count: Int
    /// Remoten grenen følger (fra «origin/main»). nil uten upstream.
    var remote: String? = nil
    /// En fletting, rebase o.l. som er i gang (og venter på brukeren).
    var operation: GitOperation? = nil
    /// Filer og mapper git ignorerer (en ignorert mappe står som én sti; det som ligger i den, er også ignorert).
    var ignored: Set<String> = []

    /// Om git ignorerer [path], selv eller fordi den ligger i en ignorert mappe.
    func isIgnored(_ path: String) -> Bool {
        guard !ignored.isEmpty else { return false }
        var p = path
        while p.count > root.count {
            if ignored.contains(p) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Om pull kan prøves: grenen følger en upstream som har nye commits, og ingenting annet er i gang.
    var canPull: Bool { remote != nil && (behind ?? 0) > 0 && operation == nil }

    /// Endringen for en fil, eller den alvorligste under en mappe.
    func change(for item: FileItem) -> GitChange? {
        if let c = files[item.path] { return c }
        return item.isFolder ? folders[item.path] : nil
    }
}

/// Noe git har begynt på og venter på at brukeren gjør ferdig.
enum GitOperation: Sendable {
    case merge, rebase, cherryPick, revert

    var label: String {
        switch self {
        case .merge: L("git_op_merge")
        case .rebase: L("git_op_rebase")
        case .cherryPick: L("git_op_cherry_pick")
        case .revert: L("git_op_revert")
        }
    }
}

/// Hvordan en pull gikk.
enum PullResult: Sendable {
    case done
    /// Grenen og upstream har begge nye commits.
    case diverged
    /// Ulagrede endringer i filer pull ville endret.
    case localChanges([String])
    /// Git trengte passord, passordfrase eller lignende og fikk ikke spørre.
    case auth
    /// Noe annet; teksten er det git skrev.
    case failed(String)
}

/// En git-worktree: en egen mappe med en egen gren, som deler repoet med hovedmappen.
struct Worktree: Identifiable, Hashable, Sendable {
    let url: URL
    /// Grenen, eller den forkortede commiten når ingen gren er sjekket ut.
    let branch: String
    /// Endringer som ikke er committet.
    var changes = 0

    var id: String { url.path }
}

enum Git {
    /// Worktreene til repoet i [root], lest rett fra `.git/worktrees/<navn>/` uten å kjøre git: `gitdir` peker på
    /// `.git`-filen i worktreen, og `HEAD` sier hvilken gren den er på. Worktrees der mappen er borte, tas ikke med.
    nonisolated static func worktrees(of root: String) -> [Worktree] {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: root).appendingPathComponent(".git/worktrees")
        var list: [Worktree] = []
        for entry in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            guard let gitdir = try? String(contentsOf: entry.appendingPathComponent("gitdir"), encoding: .utf8) else { continue }
            let dotGit = gitdir.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = URL(fileURLWithPath: dotGit).deletingLastPathComponent().standardizedFileURL
            guard fm.fileExists(atPath: path.appendingPathComponent(".git").path) else { continue }
            let head = (try? String(contentsOf: entry.appendingPathComponent("HEAD"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : String(head.prefix(7))
            list.append(Worktree(url: path, branch: branch))
        }
        return list.sorted { $0.branch.localizedStandardCompare($1.branch) == .orderedAscending }
    }

    /// git-kommandoen. /usr/bin/git er bare en mellomstasjon som ber om å installere utviklerverktøyene
    /// når de mangler, så vi bruker den bare når verktøyene finnes.
    nonisolated static let path: String? = {
        let fm = FileManager.default
        let places = [
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        ]
        return places.first { fm.isExecutableFile(atPath: $0) }
    }()

    /// Rotmappen i repoet [path] ligger i: den nærmeste mappen over (eller lik) med `.git`.
    /// nil utenfor et repo, og for hjemmemappen og rotmappen (som kan være repoer for oppsettfiler, men da
    /// ville git lete gjennom hele disken etter nye filer).
    nonisolated static func root(of path: String) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var p = path
        while !p.isEmpty, p != "/" {
            if fm.fileExists(atPath: p + "/.git") { return p == home ? nil : p }
            p = (p as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Mappen git lagrer repoet i, så den kan overvåkes: `.git`, eller mappen en `.git`-fil peker på
    /// (i worktrees og undermoduler).
    nonisolated static func gitDir(of root: String) -> String? {
        let dotGit = root + "/.git"
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return dotGit }
        guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") })
        else { return nil }
        let dir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return dir.hasPrefix("/") ? dir : (root as NSString).appendingPathComponent(dir)
    }

    /// Kjører `git status` i [root]. nil når git mangler eller feiler. Tar ikke låsen på indeksen
    /// (GIT_OPTIONAL_LOCKS=0), så det ikke går ut over en kodeagent som bruker git samtidig.
    nonisolated static func status(root: String) -> GitState? {
        guard let git = path else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", root, "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignored"]
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Svært store repoer: gi opp heller enn å la en git henge igjen
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        guard p.terminationStatus == 0 else { return nil }
        var state = parse(data, root: root)
        state.host = host(root: root, remote: state.remote)
        state.operation = operation(root: root)
        return state
    }

    /// Flettingen, rebasen o.l. som er i gang, ut fra filene git legger igjen.
    nonisolated static func operation(root: String) -> GitOperation? {
        guard let dir = gitDir(of: root) else { return nil }
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: dir + "/" + name) }
        if has("rebase-merge") || has("rebase-apply") { return .rebase }
        if has("MERGE_HEAD") { return .merge }
        if has("CHERRY_PICK_HEAD") { return .cherryPick }
        if has("REVERT_HEAD") { return .revert }
        return nil
    }

    /// Kjører git i [root] uten å la den spørre om noe (ingen terminal, ingen passordvindu): trenger den
    /// innlogging som ikke ligger i Nøkkelring eller ssh-agenten, feiler den i stedet for å henge.
    /// Meldingene er på engelsk (LC_ALL=C), så de kan tolkes.
    nonisolated static func run(_ args: [String], in root: String, timeout: TimeInterval) -> (ok: Bool, output: String) {
        guard let git = path else { return (false, "") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", root] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env["GIT_ASKPASS"] = "/usr/bin/false"
        env["LC_ALL"] = "C"
        env["LANG"] = "C"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    /// Henter nytt fra remoten grenen følger, så ↓-telleren er riktig. Endrer ingen filer.
    nonisolated static func fetch(root: String, remote: String) -> Bool {
        run(["fetch", "--quiet", remote], in: root, timeout: 60).ok
    }

    /// `git pull --ff-only`: flytter grenen fram når det går rett fram, og endrer ingenting ellers.
    /// --no-rebase så en pull.rebase-innstilling ikke gjør det til en rebase.
    nonisolated static func pull(root: String) -> PullResult {
        let (ok, output) = run(["pull", "--ff-only", "--no-rebase"], in: root, timeout: 120)
        if ok { return .done }
        let lower = output.lowercased()
        if lower.contains("would be overwritten") {
            // Filene står på egne linjer, rykket inn med tabulator
            let files = output.split(separator: "\n").filter { $0.hasPrefix("\t") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return .localChanges(files)
        }
        if lower.contains("not possible to fast-forward") || lower.contains("diverg") { return .diverged }
        let auth = ["authentication failed", "could not read username", "could not read password", "permission denied",
                    "terminal prompts disabled", "host key verification failed", "could not read from remote"]
        if auth.contains(where: lower.contains) { return .auth }
        let lines = output.split(separator: "\n").suffix(6).joined(separator: "\n")
        return .failed(lines)
    }

    /// Navnet på tjenesten remoten ligger hos. Bruker remoten grenen følger, ellers «origin», ellers den første.
    /// Leser adressene med `git config`, så også worktrees og inkluderte oppsettfiler blir riktige.
    nonisolated static func host(root: String, remote: String?) -> String {
        guard let git = path else { return "Git" }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", root, "config", "--get-regexp", #"^remote\..*\.url$"#]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "Git" }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // Linjene er «remote.<navn>.url <adresse>»
        var urls: [(name: String, url: String)] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].dropFirst("remote.".count).dropLast(".url".count)
            urls.append((String(key), String(parts[1])))
        }
        let url = (urls.first { $0.name == remote } ?? urls.first { $0.name == "origin" } ?? urls.first)?.url.lowercased() ?? ""
        if url.contains("github") { return "GitHub" }
        if url.contains("gitlab") { return "GitLab" }
        if url.contains("bitbucket") { return "Bitbucket" }
        // Codeberg kjører Forgejo, men vises med eget navn. Andre Forgejo- og Gitea-tjenere har ofte eget domene
        // og kjennes bare igjen når navnet står i adressen.
        if url.contains("codeberg") { return "Codeberg" }
        if url.contains("forgejo") { return "Forgejo" }
        if url.contains("gitea") { return "Gitea" }
        return "Git"
    }

    /// Tolker `git status --porcelain=v2 -z --branch`. Stiene i utdataene er relative til rotmappen.
    nonisolated static func parse(_ data: Data, root: String) -> GitState {
        let records = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        var head = "", oid = "", upstream = ""
        var ahead: Int?, behind: Int?
        var files: [String: GitChange] = [:]
        var ignored: Set<String> = []
        var count = 0
        var i = 0

        func add(_ rel: String, _ change: GitChange) {
            count += 1
            // Mapper som ikke spores, kommer med / til slutt
            let clean = rel.hasSuffix("/") ? String(rel.dropLast()) : rel
            let full = root + "/" + clean
            files[full] = max(files[full] ?? change, change)
        }

        /// Endringen ut fra XY-feltet (X: indeksen, Y: arbeidsmappen).
        func change(_ xy: Substring) -> GitChange {
            let x = xy.first ?? ".", y = xy.last ?? "."
            if x == "D" || y == "D" { return .deleted }
            if x == "A" { return .added }
            return .modified
        }

        while i < records.count {
            let r = records[i]
            i += 1
            if r.hasPrefix("# ") {
                let parts = r.split(separator: " ", maxSplits: 2)
                guard parts.count == 3 else { continue }
                switch parts[1] {
                case "branch.head": head = String(parts[2])
                case "branch.oid": oid = String(parts[2])
                case "branch.upstream": upstream = String(parts[2])
                case "branch.ab":
                    for n in parts[2].split(separator: " ") {
                        if n.hasPrefix("+") { ahead = Int(n.dropFirst()) }
                        if n.hasPrefix("-") { behind = Int(n.dropFirst()) }
                    }
                default: break
                }
                continue
            }
            switch r.first {
            case "1":
                let f = r.split(separator: " ", maxSplits: 8)
                if f.count == 9 { add(String(f[8]), change(f[1])) }
            case "2":
                // Flyttet eller kopiert: neste post er den gamle stien
                let f = r.split(separator: " ", maxSplits: 9)
                if f.count == 10 { add(String(f[9]), .modified) }
                i += 1
            case "u":
                let f = r.split(separator: " ", maxSplits: 10)
                if f.count == 11 { add(String(f[10]), .conflict) }
            case "?":
                add(String(r.dropFirst(2)), .untracked)
            case "!":
                // Ignorerte mapper kommer med / til slutt, og git ser ikke inni dem
                let rel = String(r.dropFirst(2))
                ignored.insert(root + "/" + (rel.hasSuffix("/") ? String(rel.dropLast()) : rel))
            default:
                break
            }
        }

        // Mappene over hver endring, opp til rotmappen
        var folders: [String: GitChange] = [:]
        for (path, c) in files {
            var p = (path as NSString).deletingLastPathComponent
            while p.count >= root.count {
                if let old = folders[p], old >= c { break }
                folders[p] = c
                if p == root { break }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        // Slettede filer finnes ikke i mappen, så de vises bare som endringer i mappene over
        files = files.filter { $0.value != .deleted }

        let branch = head == "(detached)" || head.isEmpty ? String(oid.prefix(7)) : head
        // Upstream er «<remote>/<gren>», og remoten kan ikke inneholde /
        let remote = upstream.split(separator: "/", maxSplits: 1).first.map(String.init)
        return GitState(root: root, branch: branch, ahead: ahead, behind: behind, files: files, folders: folders, count: count,
                        remote: remote, ignored: ignored)
    }
}

extension Browser {
    /// Leser git-statusen for mappen som vises på nytt i bakgrunnen. Overvåker repoet (`.git`), så en commit
    /// eller en endring i indeksen også oppdaterer statusen.
    func refreshGit() {
        let here = url.standardizedFileURL.path
        guard Git.path != nil, let root = Git.root(of: here) else {
            if git != nil { git = nil }
            gitWatcher = nil
            gitWatchedDir = nil
            return
        }
        if gitWatchedDir != root {
            gitWatchedDir = root
            // Hele repoet: endringer i undermapper (og i .git) oppdaterer statusen. Endringer bare i mapper git
            // ignorerer (som .build under en bygging), gir ingen ny kjøring.
            gitWatcher = RepoWatcher(root: root) { [weak self] paths in
                guard let self else { return }
                if let state = self.git, paths.allSatisfy(state.isIgnored) { return }
                self.scheduleGitRefresh()
            }
            // En annen repo: ikke vis statusen til det forrige mens den nye leses
            if git?.root != root { git = nil }
        }
        gitGeneration += 1
        let generation = gitGeneration
        Task.detached(priority: .utility) {
            let state = Git.status(root: root)
            await MainActor.run { [weak self] in
                guard let self, generation == self.gitGeneration else { return }
                if self.git != state { self.git = state }
                if let state { self.fetchIfDue(state) }
            }
        }
    }

    /// Hvor ofte et repo hentes fra remoten (når du kommer inn i det eller går tilbake til appen).
    private static let fetchInterval: TimeInterval = 5 * 60

    /// Henter fra remoten i bakgrunnen når det er lenge siden sist. Når det er gjort, endres `.git`, og
    /// statusen (med ↓-telleren) leses på nytt av seg selv.
    private func fetchIfDue(_ state: GitState) {
        guard let remote = state.remote, state.operation == nil, !gitPulling else { return }
        let root = state.root
        if let last = Self.lastFetch[root], Date().timeIntervalSince(last) < Self.fetchInterval { return }
        Self.lastFetch[root] = Date()
        Task.detached(priority: .utility) { _ = Git.fetch(root: root, remote: remote) }
    }

    /// Når hvert repo sist ble hentet, felles for alle vinduene.
    private static var lastFetch: [String: Date] = [:]

    /// Pull-knappen: `git pull --ff-only` i repoet. Går det ikke, forklarer en dialog hvorfor og tilbyr agenten,
    /// Terminal og Visual Studio Code.
    func pullGit() {
        guard let state = git, state.canPull, !gitPulling else { return }
        let root = state.root, count = state.behind ?? 0
        gitPulling = true
        Task.detached(priority: .userInitiated) {
            let result = Git.pull(root: root)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.gitPulling = false
                if case .done = result {
                    self.ui.toast(Lp("git_pulled", count))
                    self.reload()
                } else {
                    self.ui.present(PullFailedDialog(state: state, result: result))
                }
                self.refreshGit()
            }
        }
    }

    /// Repoet er endret: les statusen på nytt, litt forsinket så mange endringer gir én oppdatering.
    func scheduleGitRefresh() {
        gitRefreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshGit() } }
        gitRefreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
}

extension TreePane {
    /// Git-statusen for filen eller mappen [item], fra repoet den ligger i.
    func gitState(for item: FileItem) -> GitState? {
        let parent = (item.path as NSString).deletingLastPathComponent
        if let root = gitRoots[parent] ?? nil { return gitStates[root] }
        // Roten i et repo som er foldet ut, når mappen over ikke ligger i et repo
        return item.isFolder ? gitStates[item.path] : nil
    }

    /// En mappe i treet er lest inn: finn repoet den ligger i, og les statusen for det (litt forsinket, så mange
    /// mapper i samme repo gir én git-kjøring). Repoet overvåkes, så en commit også oppdaterer merkene.
    func refreshGit(forDir path: String) {
        guard Git.path != nil else { return }
        let root: String?
        if let cached = gitRoots[path] {
            root = cached
        } else {
            root = Git.root(of: path)
            gitRoots[path] = root
        }
        guard let root else { return }
        if gitWatchers[root] == nil {
            gitWatchers[root] = RepoWatcher(root: root) { [weak self] paths in
                guard let self else { return }
                if let state = self.gitStates[root], paths.allSatisfy(state.isIgnored) { return }
                self.scheduleGit(root)
            }
        }
        scheduleGit(root)
    }

    func scheduleGit(_ root: String) {
        gitWork[root]?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                _ = Task.detached(priority: .utility) {
                    let state = Git.status(root: root)
                    await MainActor.run { [weak self] in
                        guard let self, self.gitWatchers[root] != nil else { return }
                        if self.gitStates[root] != state { self.gitStates[root] = state }
                    }
                }
            }
        }
        gitWork[root] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    /// Glemmer repoene (når treet får en ny rot).
    func resetGit() {
        gitStates = [:]
        gitRoots = [:]
        gitWatchers = [:]
        for w in gitWork.values { w.cancel() }
        gitWork = [:]
    }
}

/// Bokstaven ved en fil som er endret i git, eller en prikk ved en mappe med endringer under seg.
/// [state] er statusen til repoet filen ligger i.
struct GitBadge: View {
    let item: FileItem
    let state: GitState?

    var body: some View {
        if let c = state?.change(for: item) {
            if item.isFolder && state?.files[item.path] == nil {
                Circle()
                    .fill(c.color)
                    .frame(width: 6, height: 6)
                    .help(L("git_folder_changes"))
            } else {
                Text(c.letter)
                    .font(.system(size: PF.listSmall - 1, weight: .bold, design: .monospaced))
                    .foregroundStyle(c.color)
                    .help(c.help)
            }
        }
    }
}

/// Pull gikk ikke: hvorfor, og hvor det kan løses. Filetastic tar aldri valgene selv.
struct PullFailedDialog: View {
    let state: GitState
    let result: PullResult
    @Environment(Browser.self) private var b

    private var upstream: String { "\(state.remote ?? "origin")/\(state.branch)" }

    var body: some View {
        PDialog(L("pull_failed_title"), buttons: buttons, width: 520) {
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .foregroundStyle(PT.text)
                    .fixedSize(horizontal: false, vertical: true)
                if case .localChanges(let files) = result, !files.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files.prefix(12), id: \.self) { Text($0).font(.system(size: PF.small, design: .monospaced)) }
                        if files.count > 12 { Text(L("pull_more_files", files.count - 12)).font(.system(size: PF.small)) }
                    }
                    .foregroundStyle(PT.muted)
                }
                if case .failed(let output) = result, !output.isEmpty {
                    Text(output)
                        .font(.system(size: PF.small, design: .monospaced))
                        .foregroundStyle(PT.muted)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(L("pull_nothing_changed"))
                    .font(.system(size: PF.small))
                    .foregroundStyle(PT.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var message: String {
        switch result {
        case .done: ""
        case .diverged: L("pull_diverged", upstream)
        case .localChanges: L("pull_local_changes")
        case .auth: L("pull_auth")
        case .failed: L("pull_failed")
        }
    }

    /// Beskjeden agenten får, så den vet hva som skal løses.
    private var prompt: String {
        switch result {
        case .diverged: L("pull_prompt_diverged", upstream)
        case .localChanges(let files): L("pull_prompt_local", upstream, files.joined(separator: ", "))
        case .auth: L("pull_prompt_auth", upstream)
        case .failed(let output): L("pull_prompt_failed", upstream, output)
        case .done: ""
        }
    }

    private var buttons: [DialogButton] {
        let folder = URL(fileURLWithPath: state.root)
        var list: [DialogButton] = []
        if let agent = b.agent {
            list.append(DialogButton(text: L("pull_ask_agent", agent.name), closes: true) { b.openInAgent(folder, prompt: prompt) })
        }
        list.append(DialogButton(text: L("pull_open_terminal"), closes: true) {
            if b.tabbyApp != nil { b.openInTabby(folder) } else { b.openInTerminal(folder) }
        })
        if b.vscodeApp != nil {
            list.append(DialogButton(text: L("menu_open_in_vscode"), closes: true) { b.openInVSCode(folder) })
        }
        list.append(.close())
        return list
    }
}

/// Overvåker et helt repo med FSEvents: én strøm for rotmappen og alt under den (og mappen git lagrer repoet i,
/// når den ligger et annet sted, som i en worktree). Gir stiene som er endret, samlet i omganger på et halvt sekund.
/// Endringer mens ingen av vinduene til Filetastic synes (skjult, minimert eller dekket), sendes ikke videre:
/// statusen leses uansett på nytt når appen kommer frem igjen. Et vindu ved siden av terminalen følger med selv
/// om Filetastic ikke er den aktive appen.
final class RepoWatcher {
    private var stream: FSEventStreamRef?
    private let box: Box

    private final class Box {
        let onChange: @MainActor ([String]) -> Void
        /// FSEvents gir stiene med lenker fulgt (/private/tmp …); de gjøres om til stien repoet vises med.
        let root: String
        let realRoot: String
        init(_ f: @escaping @MainActor ([String]) -> Void, root: String) {
            onChange = f
            self.root = root
            realRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        }

        func shown(_ path: String) -> String {
            guard realRoot != root, path == realRoot || path.hasPrefix(realRoot + "/") else { return path }
            return root + path.dropFirst(realRoot.count)
        }
    }

    init?(root: String, onChange: @escaping @MainActor ([String]) -> Void) {
        box = Box(onChange, root: root)
        var paths = [root]
        if let dir = Git.gitDir(of: root), !dir.hasPrefix(root + "/") { paths.append(dir) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
            let list = (array as? [String] ?? []).prefix(count).map { box.shown($0.hasSuffix("/") ? String($0.dropLast()) : $0) }
            MainActor.assumeIsolated {
                guard NSApp.occlusionState.contains(.visible) else { return }
                box.onChange(Array(list))
            }
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        else { return nil }
        FSEventStreamSetDispatchQueue(s, .main)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return nil
        }
        stream = s
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
