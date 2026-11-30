import AppKit

/// Hvor søket i filterfeltet leter: bare mappen som vises (filteret), mappen med undermapper, eller hele Macen.
enum SearchScope: String, CaseIterable { case folder, subfolders, computer }

/// Søk på filnavn med Spotlight (NSMetadataQuery). Treffene kommer fortløpende mens Spotlight leter, og
/// listen holdes oppdatert når filer endres. Der Spotlight ikke indekserer (nettverksdisker, eller ingen treff
/// i en mappe som er unntatt fra Spotlight), går søket gjennom mappene selv.
@MainActor
final class FileSearch {
    /// Høyst så mange treff vises, så store søk ikke gjør listen treg.
    nonisolated static let limit = 2000

    struct Update {
        /// nil: treffene som vises er de samme som sist (bare antallet er endret).
        let items: [FileItem]?
        /// Antall treff i alt (kan være flere enn de som vises).
        let total: Int
        let finished: Bool
    }

    private let onUpdate: (Update) -> Void
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var walkTask: Task<Void, Never>?
    /// Ferdig laget FileItem for hver sti, så hver oppdatering ikke bygger alle treffene på nytt.
    private var cache: [String: FileItem] = [:]
    /// Antall treff som ble gått gjennom sist.
    private var scanned = 0
    /// Spotlight henter disse verdiene sammen med treffene. Å spørre hvert NSMetadataItem er tusen ganger tregere.
    private static let attributes = [
        NSMetadataItemFSNameKey, "kMDItemContentTypeTree", NSMetadataItemKindKey, NSMetadataItemFSSizeKey,
        NSMetadataItemFSContentChangeDateKey, NSMetadataItemFSCreationDateKey,
    ]

    init(onUpdate: @escaping (Update) -> Void) { self.onUpdate = onUpdate }

    func stop() {
        query?.stop()
        query = nil
        let nc = NotificationCenter.default
        for o in observers { nc.removeObserver(o) }
        observers = []
        walkTask?.cancel()
        walkTask = nil
        cache = [:]
        scanned = 0
    }

    /// Starter et nytt søk (et søk som kjører, stoppes). [root]: mappen for .subfolders.
    func start(_ text: String, scope: SearchScope, root: URL, showHidden: Bool) {
        stop()
        if scope == .subfolders && !Self.isIndexed(root) {
            walk(text, root: root, showHidden: showHidden)
            return
        }
        let q = NSMetadataQuery()
        q.predicate = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
        q.searchScopes = scope == .computer ? [NSMetadataQueryLocalComputerScope] : [root.resolvingSymlinksInPath()]
        q.valueListAttributes = Self.attributes
        q.notificationBatchingInterval = 0.08
        q.operationQueue = .main
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [.NSMetadataQueryGatheringProgress, .NSMetadataQueryDidUpdate, .NSMetadataQueryDidFinishGathering]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: q, queue: .main) { [weak self] n in
                let finished = n.name != .NSMetadataQueryGatheringProgress
                MainActor.assumeIsolated { self?.collect(finished: finished, text: text, scope: scope, root: root, showHidden: showHidden) }
            })
        }
        query = q
        if !q.start() {
            stop()
            if scope == .subfolders { walk(text, root: root, showHidden: showHidden) } else { onUpdate(Update(items: [], total: 0, finished: true)) }
        }
    }

    private func collect(finished: Bool, text: String, scope: SearchScope, root: URL, showHidden: Bool) {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }
        let total = q.resultCount
        // Mens Spotlight leter, kommer nye treff bare til slutt i listen. Er listen full, er det bare antallet som endres.
        if q.isGathering && (cache.count >= Self.limit || scanned >= Self.limit * 10) {
            onUpdate(Update(items: nil, total: total, finished: false))
            return
        }
        // Ingen treff i en mappe: kanskje den er unntatt fra Spotlight. Let gjennom mappene selv.
        if finished && total == 0 && scope == .subfolders && !q.isGathering {
            walk(text, root: root, showHidden: showHidden)
            return
        }
        // Stien under [root] skal vise lenken man gikk gjennom (som ~/OneDrive), ikke målet
        let real = root.resolvingSymlinksInPath().path
        let shown = root.standardizedFileURL.path
        var items: [FileItem] = []
        items.reserveCapacity(min(total, Self.limit))
        var next: [String: FileItem] = [:]
        // Skjulte treff hoppes over, men ikke uten grense (et søk på «a» på hele Macen gir hundretusener)
        scanned = min(total, Self.limit * 10)
        for i in 0..<scanned {
            guard let m = q.result(at: i) as? NSMetadataItem,
                  var path = m.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            if scope == .subfolders && real != shown && path.hasPrefix(real + "/") {
                path = shown + path.dropFirst(real.count)
            }
            let item = cache[path] ?? FileItem(path: path) { q.value(ofAttribute: $0, forResultAt: i) }
            if !showHidden && (item.isHidden || Self.insideHidden(path, below: scope == .subfolders ? shown : "")) { continue }
            next[path] = item
            items.append(item)
            if items.count >= Self.limit { break }
        }
        cache = next
        onUpdate(Update(items: items, total: max(total, items.count), finished: finished && !q.isGathering))
    }

    /// Søker ved å gå gjennom mappene (uten Spotlight). Treffene sendes i små porsjoner.
    private func walk(_ text: String, root: URL, showHidden: Bool) {
        query?.stop()
        query = nil
        onUpdate(Update(items: [], total: 0, finished: false))
        walkTask = Task { [weak self] in
            let stream = AsyncStream<([FileItem], Bool)> { cont in
                let t = Task.detached(priority: .userInitiated) {
                    FileSearch.walkSync(text, root: root, showHidden: showHidden) { cont.yield(($0, $1)) }
                    cont.finish()
                }
                cont.onTermination = { _ in t.cancel() }
            }
            var all: [FileItem] = []
            for await (batch, done) in stream {
                guard let self, !Task.isCancelled else { return }
                all += batch
                self.onUpdate(Update(items: all, total: all.count, finished: done))
            }
        }
    }

    private static let library = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/"

    /// Ligger [path] i en skjult mappe under [root] (en mappe med punktum først, eller ~/Library)?
    private static func insideHidden(_ path: String, below root: String) -> Bool {
        let rel = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count)) : path
        if rel.contains("/.") { return true }
        return path.hasPrefix(library) && !root.hasPrefix(library) && root + "/" != library
    }

    /// Går gjennom mappene under [root] og sender treffene i porsjoner (omtrent hvert tiendels sekund).
    nonisolated private static func walkSync(_ text: String, root: URL, showHidden: Bool, send: ([FileItem], Bool) -> Void) {
        var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { opts.insert(.skipsHiddenFiles) }
        let base = root.resolvingSymlinksInPath()
        let prefix = base.path
        let shown = root.standardizedFileURL.path
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.nameKey], options: opts, errorHandler: { _, _ in true })
        else { return send([], true) }
        var batch: [FileItem] = []
        var count = 0
        var last = Date()
        while let u = en.nextObject() as? URL {
            if Task.isCancelled { break }
            guard u.lastPathComponent.localizedCaseInsensitiveContains(text) else { continue }
            let p = u.standardizedFileURL.path
            let path = p.hasPrefix(prefix + "/") ? shown + p.dropFirst(prefix.count) : p
            batch.append(FileItem(url: URL(fileURLWithPath: path)))
            count += 1
            if count >= limit { break }
            if Date().timeIntervalSince(last) > 0.1 {
                send(batch, false)
                batch = []
                last = Date()
            }
        }
        send(batch, true)
    }

    /// Indekserer Spotlight disken mappen ligger på? Nettverksdisker gjør det som regel ikke.
    private static func isIndexed(_ url: URL) -> Bool {
        let v = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeIsLocalKey])
        return v?.volumeIsLocal ?? true
    }
}

extension FileItem {
    /// Et treff fra Spotlight. Bruker verdiene Spotlight allerede har ([value] gir verdien for et attributt),
    /// så disken ikke må leses for hver fil.
    init(path: String, value: (String) -> Any?) {
        let types = value("kMDItemContentTypeTree") as? [String] ?? []
        let pkg = types.contains("com.apple.package")
        let dir = types.contains("public.folder") || types.contains("public.volume")
        let name = value(NSMetadataItemFSNameKey) as? String ?? (path as NSString).lastPathComponent
        let size = (value(NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value
        self.init(
            path: path,
            name: name,
            isFolder: dir && !pkg,
            isPackage: pkg,
            isHidden: name.hasPrefix("."),
            isSymlink: false,
            size: dir && !pkg ? nil : size ?? 0,
            modified: value(NSMetadataItemFSContentChangeDateKey) as? Date,
            created: value(NSMetadataItemFSCreationDateKey) as? Date,
            kind: value(NSMetadataItemKindKey) as? String ?? ""
        )
    }
}
