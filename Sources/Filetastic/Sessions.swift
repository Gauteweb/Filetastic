import Foundation
import SwiftUI

/// En tidligere økt med kodeagenten i en mappe, som kan fortsettes.
struct AgentSession: Identifiable, Hashable, Sendable {
    /// Det agenten trenger for å fortsette økten (som økt-id-en).
    let id: String
    let title: String
    /// Når økten sist ble brukt.
    let date: Date
}

extension Agent {
    /// Argumentene som fortsetter [session]. nil når vi ikke vet hvordan agenten gjør det.
    func resumeArguments(_ session: AgentSession) -> [String]? {
        switch self {
        case .claude, .gemini, .vibe: ["--resume", session.id]
        case .codex: ["resume", session.id]
        }
    }

    /// Om Filetastic kan vise og fortsette øktene til agenten.
    var canResume: Bool { true }

    /// De siste øktene i [folder], sist brukte først. Leser filer, men husker dem til de endres, så den er rask
    /// nok til å kalles når en meny åpnes.
    nonisolated func sessions(in folder: String, limit: Int = 10) -> [AgentSession] {
        switch self {
        case .claude: AgentSessions.claude(folder, limit: limit)
        case .codex: AgentSessions.codex(folder, limit: limit)
        case .gemini: AgentSessions.gemini(folder, limit: limit)
        case .vibe: AgentSessions.vibe(folder, limit: limit)
        }
    }
}

enum AgentSessions {
    /// Claude Code lagrer hver økt i `~/.claude/projects/<sti med - for tegn som ikke er bokstaver/tall>/<id>.jsonl`.
    /// Tittelen er den siste «ai-title»-linjen (eller «summary» i eldre versjoner), som ligger mot slutten av filen;
    /// uten den brukes den første meldingen fra brukeren. Økter uten meldinger fra brukeren tas ikke med.
    nonisolated static func claude(_ folder: String, limit: Int) -> [AgentSession] {
        let fm = FileManager.default
        let key = String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let dir = home.appendingPathComponent(".claude/projects/\(key)")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { u -> (URL, Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
                return (u, v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
        var result: [AgentSession] = []
        for (file, modified) in files {
            if result.count >= limit { break }
            let title = cache.title(file.path, modified: modified) { claudeTitle(file) }
            guard let title else { continue }
            result.append(AgentSession(id: file.deletingPathExtension().lastPathComponent, title: title, date: modified))
        }
        return result
    }

    /// Tittelen på en Claude Code-økt, eller nil når brukeren ikke har skrevet noe i den.
    private nonisolated static func claudeTitle(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        let chunk = 256 * 1024
        // Slutten av filen: den nyeste tittelen
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(chunk) ? size - UInt64(chunk) : 0)
        let tail = (try? h.read(upToCount: chunk)) ?? Data()
        var title: String?
        for line in lines(tail).reversed() {
            guard line.contains("\"ai-title\"") || line.contains("\"summary\"") else { continue }
            guard let d = json(line), let type = d["type"] as? String else { continue }
            if type == "ai-title", let t = d["aiTitle"] as? String, !t.isEmpty { title = t; break }
            if type == "summary", let t = d["summary"] as? String, !t.isEmpty { title = t; break }
        }
        // Begynnelsen: den første meldingen fra brukeren (som også viser at økten ikke er tom)
        try? h.seek(toOffset: 0)
        let head = (try? h.read(upToCount: chunk)) ?? Data()
        var first: String?
        for line in lines(head) where line.contains("\"type\":\"user\"") {
            guard let d = json(line), d["isMeta"] as? Bool != true, d["isSidechain"] as? Bool != true,
                  let message = d["message"] as? [String: Any] else { continue }
            var text: String?
            if let s = message["content"] as? String {
                text = s
            } else if let parts = message["content"] as? [[String: Any]] {
                text = parts.first { $0["type"] as? String == "text" }?["text"] as? String
            }
            guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
                  !t.hasPrefix("<"), !t.hasPrefix("Caveat:") else { continue }
            first = t
            break
        }
        guard let first else { return title }
        return title ?? shorten(first)
    }

    // MARK: Codex

    /// Codex lagrer hver økt i `~/.codex/sessions/<år>/<måned>/<dag>/rollout-….jsonl`. Første linje («session_meta»)
    /// har økt-id-en og mappen; meldingene fra brukeren er «event_msg» av typen «user_message» (eller «item_completed»
    /// med en «UserMessage» i nyere økter), uten instruksjonene Codex legger til selv. Navn brukeren har gitt øktene,
    /// står i `~/.codex/session_index.jsonl` (siste linje for en id gjelder).
    nonisolated static func codex(_ folder: String, limit: Int) -> [AgentSession] {
        let fm = FileManager.default
        let root = home.appendingPathComponent(".codex")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let e = fm.enumerator(at: root.appendingPathComponent("sessions"), includingPropertiesForKeys: keys) else { return [] }
        var files: [(URL, Date)] = []
        for case let file as URL in e where file.pathExtension == "jsonl" {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            files.append((file, v.contentModificationDate ?? .distantPast))
        }
        files.sort { $0.1 > $1.1 }
        var names: [String: String] = [:]
        if let text = try? String(contentsOf: root.appendingPathComponent("session_index.jsonl"), encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let d = json(String(line)), let id = d["id"] as? String, let name = d["thread_name"] as? String else { continue }
                names[id] = name.isEmpty ? nil : name
            }
        }
        var result: [AgentSession] = []
        for (file, modified) in files {
            if result.count >= limit { break }
            guard let info = codexCache.info(file.path, modified: modified, read: { codexInfo(file) }),
                  normalize(info.cwd) == folder else { continue }
            result.append(AgentSession(id: info.id, title: names[info.id] ?? info.title, date: modified))
        }
        return result
    }

    /// Mappen en Codex-økt kjører i (husket til filen endres). nil før brukeren har skrevet noe i den.
    nonisolated static func codexCwd(_ file: URL, modified: Date) -> String? {
        codexCache.info(file.path, modified: modified, read: { codexInfo(file) }).map { normalize($0.cwd) }
    }

    /// Id, mappe og første melding i en Codex-økt. nil uten meldinger fra brukeren.
    private nonisolated static func codexInfo(_ file: URL) -> SessionInfo? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        let all = lines((try? h.read(upToCount: 512 * 1024)) ?? Data())
        guard let first = all.first.flatMap(json), first["type"] as? String == "session_meta",
              let meta = first["payload"] as? [String: Any], let id = meta["id"] as? String, let cwd = meta["cwd"] as? String
        else { return nil }
        for line in all.dropFirst() where line.contains("\"event_msg\"") {
            guard let d = json(line), let p = d["payload"] as? [String: Any] else { continue }
            var text: String?
            if p["type"] as? String == "user_message" {
                text = p["message"] as? String
            } else if p["type"] as? String == "item_completed", let item = p["item"] as? [String: Any],
                      item["type"] as? String == "UserMessage", let parts = item["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
            }
            guard var t = text else { continue }
            if let r = t.range(of: "## My request for Codex:") { t = String(t[r.upperBound...]) }
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return SessionInfo(id: id, cwd: cwd, title: shorten(t)) }
        }
        return nil
    }

    // MARK: Gemini CLI

    /// Gemini CLI lagrer øktene i `~/.gemini/tmp/<kortnavn>/chats/session-….jsonl` (eldre: `.json`). Første linje har
    /// økt-id-en; så kommer meldingene («type»: «user», «gemini» …) og endringer («$set» med blant annet «summary»,
    /// «$rewindTo» som fjerner meldinger). Tittelen er «summary», ellers den første meldingen fra brukeren.
    /// Meldinger som begynner med / eller ?, eller som Gemini legger inn selv, teller ikke.
    nonisolated static func gemini(_ folder: String, limit: Int) -> [AgentSession] {
        guard let dir = geminiProjectDir(folder) else { return [] }
        let fm = FileManager.default
        let chats = dir.appendingPathComponent("chats")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let files = ((try? fm.contentsOfDirectory(at: chats, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("session-") && ["jsonl", "json"].contains($0.pathExtension) }
            .compactMap { u -> (URL, Date)? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
                return (u, v.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
        var result: [AgentSession] = []
        for (file, modified) in files {
            if result.count >= limit { break }
            guard let info = geminiCache.info(file.path, modified: modified, read: { geminiInfo(file) }) else { continue }
            result.append(AgentSession(id: info.id, title: info.title, date: modified))
        }
        return result
    }

    /// Mappen Gemini CLI bruker for prosjektet [folder]: `~/.gemini/tmp/<kortnavn>` (fra `projects.json`, ellers fra
    /// `.project_root` i hver mappe). nil når Gemini ikke har vært brukt der.
    nonisolated static func geminiProjectDir(_ folder: String) -> URL? {
        let fm = FileManager.default
        let root = home.appendingPathComponent(".gemini")
        let tmp = root.appendingPathComponent("tmp")
        var slug: String?
        if let data = try? Data(contentsOf: root.appendingPathComponent("projects.json")),
           let projects = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["projects"] as? [String: String] {
            slug = projects.first { normalize($0.key) == folder }?.value
        }
        if slug == nil {
            slug = ((try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []).first { dir in
                let p = try? String(contentsOf: dir.appendingPathComponent(".project_root"), encoding: .utf8)
                return p.map { normalize($0.trimmingCharacters(in: .whitespacesAndNewlines)) } == folder
            }?.lastPathComponent
        }
        return slug.map { tmp.appendingPathComponent($0) }
    }

    private nonisolated static func geminiInfo(_ file: URL) -> SessionInfo? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        var id: String?, summary: String?, subagent = false
        // Meldingene i rekkefølge, og teksten i dem som teller som meldinger fra brukeren
        var order: [String] = []
        var userText: [String: String] = [:]

        func message(_ d: [String: Any]) {
            guard let mid = d["id"] as? String else { return }
            order.append(mid)
            guard d["type"] as? String == "user" else { return }
            var text = ""
            if let s = d["content"] as? String {
                text = s
            } else if let parts = d["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let ignored = ["/", "?", "<session_context>", "<hook_context>"]
            if !text.isEmpty, !ignored.contains(where: text.hasPrefix) { userText[mid] = text }
        }
        func meta(_ d: [String: Any]) {
            if let s = d["sessionId"] as? String { id = s }
            if let s = d["summary"] as? String, !s.isEmpty { summary = s }
            if d["kind"] as? String == "subagent" { subagent = true }
        }

        if file.pathExtension == "json" {
            guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            meta(d)
            for m in d["messages"] as? [[String: Any]] ?? [] { message(m) }
        } else {
            for line in lines(data) {
                guard let d = json(line) else { continue }
                if let set = d["$set"] as? [String: Any] {
                    meta(set)
                } else if let to = d["$rewindTo"] as? String {
                    if let i = order.firstIndex(of: to) {
                        for gone in order[i...] { userText[gone] = nil }
                        order.removeSubrange(i...)
                    }
                } else if d["$patch"] != nil {
                    continue
                } else if d["sessionId"] is String, d["projectHash"] is String {
                    meta(d)
                } else if d["id"] is String {
                    message(d)
                }
            }
        }
        guard let id, !subagent, let first = order.lazy.compactMap({ userText[$0] }).first else { return nil }
        return SessionInfo(id: id, cwd: "", title: summary.map(shorten) ?? shorten(first))
    }

    // MARK: Mistral Vibe

    /// Mistral Vibe lagrer hver økt i en mappe under `~/.vibe/logs/session/` (`unified/<id>/` i nyere versjoner,
    /// `session_<tid>_<id>/` i eldre) med `meta.json`: «session_id», mappen i «environment.working_directory»
    /// (eller «origin_directory»), «title» og «first_prompt_preview». Eldre økter har meldingene i `messages.jsonl`.
    /// Arkiverte økter tas ikke med.
    nonisolated static func vibe(_ folder: String, limit: Int) -> [AgentSession] {
        let fm = FileManager.default
        let sessions = home.appendingPathComponent(".vibe/logs/session")
        var metas: [URL] = []
        for entry in (try? fm.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? [] where entry.pathExtension != "json" {
            metas.append(entry.appendingPathComponent("meta.json"))
            for sub in (try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)) ?? [] {
                metas.append(sub.appendingPathComponent("meta.json"))
            }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        var result: [AgentSession] = []
        for file in metas {
            guard let data = try? Data(contentsOf: file),
                  let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = meta["session_id"] as? String,
                  meta["archived_at"] == nil || meta["archived_at"] is NSNull
            else { continue }
            let env = meta["environment"] as? [String: Any]
            guard let dir = env?["working_directory"] as? String ?? meta["origin_directory"] as? String,
                  normalize(dir) == folder else { continue }
            var title = (meta["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (meta["first_prompt_preview"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if title == nil { title = vibeFirstMessage(file.deletingLastPathComponent().appendingPathComponent("messages.jsonl")) }
            let date = (meta["end_time"] as? String ?? meta["start_time"] as? String).flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) }
                ?? (try? fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
            result.append(AgentSession(id: id, title: shorten(title ?? L("session_untitled", String(id.suffix(8)))), date: date))
        }
        return Array(result.sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Den første meldingen fra brukeren i en eldre Vibe-økt.
    private nonisolated static func vibeFirstMessage(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        for line in lines((try? h.read(upToCount: 256 * 1024)) ?? Data()) {
            guard let d = json(line), d["role"] as? String == "user", d["injected"] as? Bool != true else { continue }
            var text = d["content"] as? String
            if text == nil, let parts = d["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
            }
            if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }

    /// Hjemmemappen øktene leses fra. I debug-bygg kan FILETASTIC_AGENT_HOME peke på en annen mappe (for testing).
    private nonisolated static var home: URL {
        #if DEBUG
        if let h = ProcessInfo.processInfo.environment["FILETASTIC_AGENT_HOME"] { return URL(fileURLWithPath: h) }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private nonisolated static func normalize(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private nonisolated static let codexCache = InfoCache()
    private nonisolated static let geminiCache = InfoCache()

    // MARK: Felles

    /// Første linje, høyst 80 tegn.
    nonisolated static func shorten(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 80 ? String(line.prefix(79)) + "…" : line
    }

    private nonisolated static func lines(_ data: Data) -> [String] {
        data.split(separator: UInt8(ascii: "\n")).compactMap { String(data: $0, encoding: .utf8) }
    }

    private nonisolated static func json(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    private nonisolated static let cache = TitleCache()
}

/// Det som leses fra en øktfil.
private struct SessionInfo: Sendable {
    let id: String
    let cwd: String
    let title: String
}

/// Husker det som er lest fra hver øktfil (etter sti og endringstid). Trådsikker.
private final class InfoCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (modified: Date, info: SessionInfo?)] = [:]

    func info(_ path: String, modified: Date, read: () -> SessionInfo?) -> SessionInfo? {
        lock.lock()
        let hit = entries[path]
        lock.unlock()
        if let hit, hit.modified == modified { return hit.info }
        let info = read()
        lock.lock()
        if entries.count > 20000 { entries.removeAll() }
        entries[path] = (modified, info)
        lock.unlock()
        return info
    }
}

/// Husker tittelen på hver øktfil (etter sti og endringstid). Trådsikker.
private final class TitleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (modified: Date, title: String?)] = [:]

    func title(_ path: String, modified: Date, read: () -> String?) -> String? {
        lock.lock()
        let hit = entries[path]
        lock.unlock()
        if let hit, hit.modified == modified { return hit.title }
        let title = read()
        lock.lock()
        if entries.count > 5000 { entries.removeAll() }
        entries[path] = (modified, title)
        lock.unlock()
        return title
    }
}

/// Menypunktene for å fortsette en økt: den siste øverst, så resten med tid. Brukes i menyen på agentknappen
/// og når man høyreklikker et prosjekt i sidepanelet.
struct SessionMenuItems: View {
    let agent: Agent
    let folder: URL
    let sessions: [AgentSession]
    @Environment(Browser.self) private var b

    var body: some View {
        if sessions.isEmpty {
            Text(L("sessions_none"))
        } else {
            ForEach(sessions) { s in
                Button("\(s.title)  ·  \(formatDate(s.date))") { b.resume(s, in: folder) }
            }
        }
    }
}

extension Browser {
    /// Starter agenten i [folder] og fortsetter [session].
    func resume(_ session: AgentSession, in folder: URL) {
        guard let agent, let args = agent.resumeArguments(session) else { return }
        openInAgent(folder, arguments: args)
    }
}
