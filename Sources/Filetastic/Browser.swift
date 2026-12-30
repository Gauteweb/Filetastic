import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

enum SortKey: String { case name, modified, size, kind }
enum ViewMode: String { case list, grid }

/// Feil ved lesing av en mappe.
struct LoadError: Equatable {
    let message: String
    /// macOS nekter tilgang (personvern), og brukeren kan gi den i Systeminnstillinger.
    let permission: Bool

    init(_ error: Error) {
        let ns = error as NSError
        permission = ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError
        if permission {
            message = L("error_no_access")
        } else if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
            message = L("error_not_found")
        } else {
            message = ns.localizedDescription
        }
    }
}

/// Tilstanden i filutforskeren: mappen som vises, historikken (tilbake/fremover), utvalget og innstillingene.
@MainActor @Observable
final class Browser {
    /// Vinduet som har fokus. Menykommandoene og Quick Look virker på det.
    static weak var active: Browser?
    /// Mappen et nytt vindu skal åpne (den som vises i vinduet som hadde fokus).
    static var pendingStart: URL?

    /// Dialogene og meldingene i dette vinduet.
    let ui = UIState()
    /// De to trærne (⌘3) i dette vinduet. Lages først når de trengs.
    var dual: DualTree {
        if let d = dualStorage { return d }
        let d = DualTree(browser: self)
        dualStorage = d
        return d
    }
    @ObservationIgnored private var dualStorage: DualTree?

    private(set) var url: URL
    /// Stier med lenker fulgt, så et sted i sidepanelet merkes også når mappen er åpnet gjennom en lenke
    /// (som `~/OneDrive - …` → `~/Library/CloudStorage/…`). Tømmes når listen blir for stor.
    @ObservationIgnored private var realPaths: [String: String] = [:]
    private(set) var items: [FileItem] = [] { didSet { recompute() } }
    /// Filene som vises: uten skjulte (om de er skjult), filtrert og sortert.
    private(set) var visible: [FileItem] = []
    private(set) var loadError: LoadError?
    private(set) var loading = false
    private(set) var backStack: [URL] = []
    private(set) var forwardStack: [URL] = []
    private(set) var freeSpace: Int64?
    private(set) var volumes: [Place] = Place.volumes()
    /// Mappene kodeagenten har vært brukt i (se [Agent.projects]). Lastes på nytt når appen blir aktiv
    /// og når en annen agent velges.
    private var agentProjectList: [Place] = []
    /// Agenten [agentProjectList] hører til.
    private var agentProjectOwner: Agent?
    /// Prosjektene til kodeagenten som vises, med egne navn og symboler.
    /// Worktreene til hvert prosjekt (etter prosjektets sti), med endringer som ikke er committet.
    private(set) var agentWorktrees: [String: [Worktree]] = [:]

    /// Prosjektet og worktreen [url] er, når det er en worktree av et av prosjektene.
    func worktreeInfo(for url: URL) -> (project: Place, worktree: Worktree)? {
        let path = url.standardizedFileURL.path
        for (project, list) in agentWorktrees {
            if let w = list.first(where: { $0.url.path == path }), let p = agentProjectList.first(where: { $0.id == project }) {
                return (p, w)
            }
        }
        return nil
    }

    var agentProjects: [Place] {
        guard let agent, agent == agentProjectOwner else { return [] }
        // Worktrees agenten har registrert som egne prosjekter, vises under prosjektet sitt i stedet
        let worktreePaths = Set(agentWorktrees.values.joined().map(\.url.path))
        return agentProjectList.filter { !worktreePaths.contains($0.id) }.map { agent.customizations.apply($0) }
    }

    /// Sidepanelplassen for en worktree: grennavnet og et grensymbol.
    func worktreePlace(_ w: Worktree) -> Place {
        Place(url: w.url, name: w.branch, icon: "arrow.triangle.branch")
    }

    /// Prosjektene der worktreene er foldet ut i sidepanelet. Huskes mellom oppstarter.
    var expandedWorktreeProjects: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "expanded_worktree_projects") ?? []) {
        didSet { UserDefaults.standard.set(Array(expandedWorktreeProjects), forKey: "expanded_worktree_projects") }
    }
    /// Om sidepanelet viser prosjektene til kodeagenten i stedet for favoritter og steder (bare når en er installert).
    var sidebarShowsAgent: Bool { didSet { save(sidebarShowsAgent, "sidebar_shows_claude") } }

    var selection: Set<String> = [] {
        didSet {
            if selection != oldValue {
                quickLookReload()
                updateSelectionSize()
            }
        }
    }
    /// Samlet størrelse på det som er valgt (mapper telles med alt innhold). nil mens den beregnes eller uten utvalg.
    private(set) var selectionSize: Int64?
    /// Mappestørrelsene beregnes i bakgrunnen.
    private(set) var selectionSizing = false
    /// Utgangspunktet for ⇧-klikk og ⇧-piltaster.
    private var anchor: String?
    /// Sist valgte element (der piltastene fortsetter fra).
    private var cursor: String?

    var filter = "" { didSet { if filter != oldValue { recompute(); scheduleSearch() } } }
    /// Hvor filterfeltet leter: bare denne mappen, med undermapper eller på hele Macen (Spotlight).
    var searchScope: SearchScope = .folder { didSet { if searchScope != oldValue { recompute(); scheduleSearch() } } }
    /// Treffene fra Spotlight-søket. nil før de første treffene har kommet.
    private(set) var searchResults: [FileItem]?
    /// Antall treff i alt (kan være flere enn de som vises).
    private(set) var searchTotal = 0
    private(set) var searchRunning = false
    /// Teksten i filteret, uten mellomrom før og etter.
    var filterText: String { filter.trimmingCharacters(in: .whitespaces) }
    /// Fillisten viser søketreff (fra undermapper eller hele Macen) i stedet for innholdet i mappen.
    var isSearching: Bool { searchScope != .folder && !filterText.isEmpty }

    var sortKey: SortKey { didSet { save(sortKey.rawValue, "sort_key"); recompute() } }
    var ascending: Bool { didSet { save(ascending, "sort_ascending"); recompute() } }
    var foldersFirst: Bool { didSet { save(foldersFirst, "folders_first"); recompute() } }
    var showHidden: Bool {
        didSet {
            save(showHidden, "show_hidden")
            recompute()
            if isSearching { scheduleSearch() }
            if !showHidden { selection = selection.filter { p in visible.contains { $0.path == p } } }
        }
    }
    var viewMode: ViewMode { didSet { save(viewMode.rawValue, "view_mode") } }
    /// To mappetrær side om side i stedet for fillisten (⌘3). Utvalget i fillisten tømmes, så menykommandoer
    /// ikke virker på filer som ikke vises.
    var dualTree = false { didSet { if dualTree { selection = [] } } }
    var showSidebar: Bool { didSet { save(showSidebar, "show_sidebar") } }
    /// AI Monitor-panelet til høyre.
    var showMonitor: Bool { didSet { save(showMonitor, "show_monitor") } }
    /// Stiene til favorittene i sidepanelet, i rekkefølge. Felles for alle vinduene.
    private var favouritePaths: [String] {
        get { Favourites.shared.paths }
        set { Favourites.shared.paths = newValue }
    }

    /// Signaler til visningene (fokus og rulling).
    private(set) var focusListTick = 0
    private(set) var focusAddressTick = 0
    private(set) var focusFilterTick = 0
    private(set) var focusSidebarTick = 0
    private(set) var scrollTarget: String?
    private(set) var scrollTick = 0
    /// Antall kolonner i symbolvisningen (for piltastene opp og ned).
    var gridColumns = 1

    @ObservationIgnored private var watcher: DirWatcher?
    /// Git-statusen til repoet mappen ligger i (se Git.swift). nil utenfor et repo.
    var git: GitState?
    @ObservationIgnored var gitWatcher: RepoWatcher?
    /// Rotmappen i repoet som overvåkes.
    @ObservationIgnored var gitWatchedDir: String?
    @ObservationIgnored var gitGeneration = 0
    @ObservationIgnored var gitRefreshWork: DispatchWorkItem?
    /// En pull er i gang.
    var gitPulling = false
    @ObservationIgnored private lazy var search = FileSearch { [weak self] u in self?.searchUpdated(u) }
    @ObservationIgnored private var searchWork: DispatchWorkItem?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadWork: DispatchWorkItem?
    @ObservationIgnored private var typeBuffer = ""
    @ObservationIgnored private var typeTime = Date.distantPast
    @ObservationIgnored nonisolated(unsafe) private var volumeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    @ObservationIgnored private var sizeGeneration = 0
    /// Det størrelsen sist ble regnet ut for (sti, størrelse og endringstid for hvert valgt element).
    @ObservationIgnored private var sizeSignature: [String] = []

    /// [start]: mappen vinduet åpner. Uten den brukes mappen som sist ble vist.
    init(start: URL? = nil) {
        let d = UserDefaults.standard
        sortKey = SortKey(rawValue: d.string(forKey: "sort_key") ?? "") ?? .name
        ascending = d.object(forKey: "sort_ascending") as? Bool ?? true
        foldersFirst = d.object(forKey: "folders_first") as? Bool ?? true
        showHidden = d.bool(forKey: "show_hidden")
        viewMode = ViewMode(rawValue: d.string(forKey: "view_mode") ?? "") ?? .list
        showSidebar = d.object(forKey: "show_sidebar") as? Bool ?? true
        showMonitor = d.bool(forKey: "show_monitor")
        sidebarShowsAgent = d.bool(forKey: "sidebar_shows_claude")

        var first = FileManager.default.homeDirectoryForCurrentUser
        var isDir: ObjCBool = false
        if let start {
            first = start
        } else if let last = d.string(forKey: "last_path"), FileManager.default.fileExists(atPath: last, isDirectory: &isDir), isDir.boolValue {
            first = URL(fileURLWithPath: last)
        }
        url = first.standardizedFileURL
        ui.browser = self
        load(select: nil)

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.volumes = Place.volumes() }
            })
        }
        volumeObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadAgentProjects()
                self?.refreshGit()
            }
        })
        volumeObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSApp.occlusionState.contains(.visible) { self?.refreshGit() }
            }
        })
        volumeObservers.append(NotificationCenter.default.addObserver(
            forName: AgentSettings.changed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAgentProjects() }
        })
        reloadAgentProjects()
        AgentActivity.shared.start()
    }

    deinit {
        for o in volumeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            NotificationCenter.default.removeObserver(o)
        }
    }

    /// Leser prosjektene til kodeagenten på nytt i bakgrunnen.
    func reloadAgentProjects() {
        guard let agent else {
            agentProjectList = []
            agentProjectOwner = nil
            AgentFolders.shared.agent = nil
            AgentFolders.shared.paths = []
            return
        }
        Task.detached(priority: .utility) {
            let list = agent.projects()
            var found: [String: [Worktree]] = [:]
            for p in list {
                var w = Git.worktrees(of: p.id)
                guard !w.isEmpty else { continue }
                for i in w.indices { w[i].changes = Git.status(root: w[i].url.path)?.count ?? 0 }
                found[p.id] = w
            }
            let worktrees = found
            await MainActor.run { [weak self] in
                // En annen agent kan ha blitt valgt mens listen ble lest
                guard let self, self.agent == agent else { return }
                if self.agentProjectList != list || self.agentProjectOwner != agent {
                    self.agentProjectList = list
                    self.agentProjectOwner = agent
                }
                if self.agentWorktrees != worktrees { self.agentWorktrees = worktrees }
                // Worktreene regnes som prosjekter (farget mappe og knappene over fillisten)
                let paths = Set(list.map(\.id)).union(worktrees.values.joined().map(\.url.path))
                let folders = AgentFolders.shared
                if folders.agent != agent { folders.agent = agent }
                if folders.paths != paths { folders.paths = paths }
            }
        }
    }

    private func save(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

    // MARK: Favoritter

    /// Favorittene som finnes på disken (en frakoblet disk eller slettet mappe skjules, men huskes).
    var favourites: [Place] {
        favouritePaths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { PlaceCustomizations.favourites.apply(Place.favourite(path: $0)) }
    }

    /// Om mappen som vises er [place], også når en av dem er nådd gjennom en lenke.
    func isAt(_ place: Place) -> Bool {
        let here = url.path
        if here == place.id { return true }
        return realPath(here) == realPath(place.id)
    }

    private func realPath(_ path: String) -> String {
        if let r = realPaths[path] { return r }
        if realPaths.count > 500 { realPaths.removeAll() }
        let r = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        realPaths[path] = r
        return r
    }

    func isFavourite(_ url: URL) -> Bool { favouritePaths.contains(url.standardizedFileURL.path) }

    func addFavourite(_ url: URL) {
        let p = url.standardizedFileURL.path
        if !favouritePaths.contains(p) { favouritePaths.append(p) }
    }

    func removeFavourite(_ url: URL) {
        let p = url.standardizedFileURL.path
        favouritePaths.removeAll { $0 == p }
        PlaceCustomizations.favourites.reset(path: p)
    }

    func toggleFavourite(_ url: URL) {
        if isFavourite(url) { removeFavourite(url) } else { addFavourite(url) }
    }

    // MARK: Navigasjon

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { url.path != "/" }

    /// Går til [target]. [select]: velg denne filen når mappen er lest (f.eks. mappen man kom fra).
    func go(_ target: URL, select: String? = nil) {
        let t = target.standardizedFileURL
        if t.path == url.path {
            if let select { selectOnly(select) }
            return
        }
        backStack.append(url)
        forwardStack.removeAll()
        show(t, select: select)
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(url)
        show(prev, select: url.path)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        show(next, select: url.path)
    }

    func goUp() {
        guard canGoUp else { return }
        go(url.deletingLastPathComponent(), select: url.path)
    }

    func goHome() { go(FileManager.default.homeDirectoryForCurrentUser) }

    /// Adresselinjen: en mappe åpnes, en fil vises i mappen sin. ~ og relative stier virker.
    /// Gir false når stien ikke finnes.
    @discardableResult
    func goTo(address raw: String) -> Bool {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return false }
        if s.hasPrefix("file://"), let u = URL(string: s) { s = u.path }
        s = (s as NSString).expandingTildeInPath
        if !s.hasPrefix("/") { s = url.appendingPathComponent(s).path }
        let target = URL(fileURLWithPath: s).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { return false }
        let pkg = (try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        if isDir.boolValue && !pkg {
            go(target)
        } else {
            go(target.deletingLastPathComponent(), select: target.path)
        }
        requestListFocus()
        return true
    }

    private func show(_ target: URL, select: String?) {
        url = target.standardizedFileURL
        filter = ""
        selection = []
        anchor = nil
        cursor = nil
        load(select: select)
    }

    func reload() { load(select: nil, keepSelection: true) }

    private func load(select: String?, keepSelection: Bool = false) {
        loadTask?.cancel()
        let target = url
        loading = true
        if !keepSelection {
            watcher = DirWatcher(path: target.path) { [weak self] in self?.scheduleReload() }
            UserDefaults.standard.set(target.path, forKey: "last_path")
        }
        loadTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FileItem.list(target) }
            }.value
            guard !Task.isCancelled, target == self.url else { return }
            loading = false
            switch result {
            case .success(let list):
                loadError = nil
                items = list
                refreshGit()
            case .failure(let e):
                items = []
                loadError = LoadError(e)
                refreshGit()
            }
            if keepSelection {
                let paths = Set(visible.map(\.path))
                let kept = selection.filter(paths.contains)
                if kept != selection { selection = kept }
                if let s = selection.first, selection.count == 1 { scrollTo(s) }
            } else if let select, visible.contains(where: { $0.path == select }) {
                selectOnly(select)
            }
            freeSpace = (try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
        }
    }

    /// Mappen er endret på disken: les den på nytt (litt forsinket, så mange endringer gir én oppdatering).
    private func scheduleReload() {
        reloadWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reload() } }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    private func recompute() {
        var list: [FileItem]
        if isSearching {
            list = searchResults ?? []
        } else {
            list = items
            if !showHidden { list = list.filter { !$0.isHidden } }
            let f = filterText
            if !f.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(f) } }
        }
        let key = sortKey, asc = ascending, ff = foldersFirst
        list.sort { a, b in
            if ff && a.isFolder != b.isFolder { return a.isFolder }
            let r: ComparisonResult
            switch key {
            case .name: r = a.name.localizedStandardCompare(b.name)
            case .modified: r = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .size: r = compare(a.size ?? -1, b.size ?? -1)
            case .kind: r = a.kind.localizedStandardCompare(b.kind)
            }
            if r == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return asc ? r == .orderedAscending : r == .orderedDescending
        }
        visible = list
        // Utvalget kan bli synlig først etter at mappen er lest, og filer kan endre seg
        updateSelectionSize(onlyIfChanged: true)
    }

    // MARK: Søk

    /// Starter søket litt etter siste tastetrykk, så det ikke startes på nytt for hver bokstav.
    private func scheduleSearch() {
        searchWork?.cancel()
        guard isSearching else {
            search.stop()
            searchRunning = false
            if searchResults != nil { searchResults = nil; searchTotal = 0 }
            return
        }
        searchRunning = true
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.startSearch() } }
        searchWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    private func startSearch() {
        guard isSearching else { return }
        search.start(filterText, scope: searchScope, root: url, showHidden: showHidden)
    }

    private func searchUpdated(_ u: FileSearch.Update) {
        guard isSearching else { return }
        searchTotal = u.total
        searchRunning = !u.finished
        guard let items = u.items else { return }
        searchResults = items
        recompute()
        let paths = Set(visible.map(\.path))
        let kept = selection.filter(paths.contains)
        if kept != selection { selection = kept }
    }

    /// Avslutter søket og går til mappen filen ligger i, med filen valgt.
    func showInEnclosingFolder(_ item: FileItem) {
        let parent = item.url.deletingLastPathComponent()
        filter = ""
        if parent.standardizedFileURL.path == url.path { selectOnly(item.path) } else { go(parent, select: item.path) }
        requestListFocus()
    }

    func setSort(_ key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = key == .name || key == .kind }
    }

    // MARK: Fokus og rulling

    func requestListFocus() { focusListTick += 1 }
    func focusAddress() { focusAddressTick += 1 }
    func focusFilter() { focusFilterTick += 1 }
    func focusSidebar() { focusSidebarTick += 1 }

    /// Områdene ⇥ går mellom i vanlig visning: adresselinjen, sidepanelet (når det vises) og fillisten.
    enum FocusArea { case address, sidebar, list }

    /// ⇥ går til neste område, ⇧⇥ til forrige.
    func tab(from area: FocusArea, backwards: Bool) {
        var order: [FocusArea] = [.address]
        if showSidebar { order.append(.sidebar) }
        order.append(.list)
        let i = order.firstIndex(of: area) ?? 0
        switch order[(i + (backwards ? order.count - 1 : 1)) % order.count] {
        case .address: focusAddress()
        case .sidebar: focusSidebar()
        case .list: requestListFocus()
        }
    }

    private func scrollTo(_ path: String) {
        scrollTarget = path
        scrollTick += 1
    }

    // MARK: Utvalg

    var selectedItems: [FileItem] { visible.filter { selection.contains($0.path) } }

    /// Det menykommandoene virker på: utvalget i fillisten, eller i det aktive treet når to trær vises.
    var commandItems: [FileItem] { dualTree ? dual.active.selectedItems : selectedItems }

    /// Regner ut størrelsen på utvalget. Filer er kjent fra før; mapper gås gjennom i bakgrunnen,
    /// og en pågående beregning avbrytes når utvalget endres.
    private func updateSelectionSize(onlyIfChanged: Bool = false) {
        let items = selectedItems
        let signature = items.map { "\($0.path)|\($0.size ?? -1)|\($0.modified?.timeIntervalSince1970 ?? 0)" }
        if onlyIfChanged && signature == sizeSignature { return }
        sizeSignature = signature
        sizeTask?.cancel()
        sizeGeneration += 1
        let fileTotal = items.compactMap(\.size).reduce(0, +)
        let dirs = items.filter { $0.size == nil }.map(\.url)
        guard !items.isEmpty else {
            selectionSize = nil
            selectionSizing = false
            return
        }
        guard !dirs.isEmpty else {
            selectionSize = fileTotal
            selectionSizing = false
            return
        }
        selectionSize = nil
        selectionSizing = true
        let generation = sizeGeneration
        sizeTask = Task.detached(priority: .utility) { [weak self] in
            var total = fileTotal
            for d in dirs {
                if Task.isCancelled { return }
                total += directorySize(d).bytes
            }
            if Task.isCancelled { return }
            await self?.finishSelectionSize(total, generation: generation)
        }
    }

    private func finishSelectionSize(_ total: Int64, generation: Int) {
        guard sizeGeneration == generation else { return }
        selectionSize = total
        selectionSizing = false
    }

    /// Elementene en handling i høyreklikkmenyen gjelder: hele utvalget hvis [item] er med i det.
    func targets(for item: FileItem) -> [FileItem] {
        selection.contains(item.path) ? selectedItems : [item]
    }

    func selectOnly(_ path: String) {
        selection = [path]
        anchor = path
        cursor = path
        scrollTo(path)
    }

    func selectAll() { selection = Set(visible.map(\.path)) }

    func clearSelection() {
        selection = []
        anchor = nil
        cursor = nil
        requestListFocus()
    }

    /// Klikk på en fil: ⌘ legger til/fjerner, ⇧ velger et område, dobbeltklikk åpner.
    func click(_ item: FileItem) {
        requestListFocus()
        let event = NSApp.currentEvent
        let mods = event?.modifierFlags ?? []
        if (event?.clickCount ?? 1) >= 2 && !mods.contains(.command) && !mods.contains(.shift) {
            open([item])
            return
        }
        if mods.contains(.command) {
            if selection.contains(item.path) { selection.remove(item.path) } else { selection.insert(item.path) }
            anchor = item.path
        } else if mods.contains(.shift), let a = anchor,
                  let i = visible.firstIndex(where: { $0.path == a }),
                  let j = visible.firstIndex(where: { $0.path == item.path }) {
            selection = Set(visible[min(i, j)...max(i, j)].map(\.path))
        } else {
            selection = [item.path]
            anchor = item.path
        }
        cursor = item.path
    }

    /// Piltastene: flytt utvalget [delta] plasser (⇧ utvider det).
    func moveSelection(_ delta: Int, extend: Bool) {
        guard !visible.isEmpty else { return }
        let current = cursor.flatMap { c in visible.firstIndex { $0.path == c } }
        let next: Int
        if let current {
            next = min(max(current + delta, 0), visible.count - 1)
        } else {
            next = delta > 0 ? 0 : visible.count - 1
        }
        let path = visible[next].path
        if extend, let a = anchor, let i = visible.firstIndex(where: { $0.path == a }) {
            selection = Set(visible[min(i, next)...max(i, next)].map(\.path))
            cursor = path
            scrollTo(path)
        } else {
            selectOnly(path)
        }
    }

    func selectEdge(last: Bool) {
        guard let item = last ? visible.last : visible.first else { return }
        selectOnly(item.path)
    }

    /// Skriv de første bokstavene i et navn for å hoppe dit (som i Finder).
    func typeSelect(_ chars: String) {
        let now = Date()
        if now.timeIntervalSince(typeTime) > 1 { typeBuffer = "" }
        typeTime = now
        typeBuffer += chars.lowercased()
        let prefix = typeBuffer
        if let hit = visible.first(where: { $0.name.lowercased().hasPrefix(prefix) }) {
            selectOnly(hit.path)
        } else if let hit = visible.first(where: { $0.name.lowercased() >= prefix }) {
            selectOnly(hit.path)
        }
    }

    // MARK: Åpne

    /// Mapper åpnes i Filetastic, filer og programmer med standardprogrammet.
    func open(_ list: [FileItem]) {
        // Ett bilde vises i bildeviseren, der man kan bla i de andre bildene i mappen
        if list.count == 1, let item = list.first, !item.isFolder, ImageViewer.isImage(item.url) {
            ImageViewer.show(item, among: visible, in: self)
            return
        }
        var folder: FileItem?
        for item in list {
            if item.isFolder {
                if folder == nil { folder = item }
            } else {
                NSWorkspace.shared.open(item.url)
            }
        }
        if let folder { go(folder.url) }
    }

    func openSelection() { open(selectedItems) }

    func open(_ items: [FileItem], with app: URL) {
        NSWorkspace.shared.open(items.map(\.url), withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func revealInFinder(_ items: [FileItem]) {
        if items.isEmpty {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
        }
    }

    func openInTerminal(_ folder: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Visual Studio Code, om den er installert.
    var vscodeApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") }

    /// Åpner [folder] som et prosjekt i Visual Studio Code.
    func openInVSCode(_ folder: URL) {
        guard let vscode = vscodeApp else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: vscode, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Tabby-appen, om den er installert.
    var tabbyApp: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.tabby") }

    /// Åpner et skall i [folder] i Tabby. Tabby tar ikke imot mapper som dokumenter, så vi bruker
    /// kommandolinjen («tabby open <mappe>»). En ny instans sender argumentene videre til Tabby om den allerede kjører.
    func openInTabby(_ folder: URL) {
        guard let tabby = tabbyApp else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["open", folder.path]
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: tabby, configuration: config)
    }

    /// T3 Code-appen, om den er installert.
    var t3App: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.t3BundleID) }
    nonisolated static let t3BundleID = "com.t3tools.t3code"

    /// Åpner [folder] som et prosjekt i T3 Code (beta). T3 Code tar ikke imot mapper som dokumenter, så vi bruker
    /// kommandolinjen («t3 app <mappe>»), som bare virker når appen kjører. Kjører den ikke, starter vi den og prøver
    /// igjen til den svarer.
    func openInT3(_ folder: URL) {
        guard let app = t3App else { return }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.t3BundleID).isEmpty
        if !wasRunning {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        let path = folder.path
        Task { [weak self] in
            let attempts = wasRunning ? 2 : 20
            var ok = false
            for i in 0..<attempts {
                if i > 0 { try? await Task.sleep(for: .seconds(1)) }
                ok = await Task.detached { Self.runT3App(app: app, path: path) }.value
                if ok { break }
            }
            if ok {
                NSRunningApplication.runningApplications(withBundleIdentifier: Self.t3BundleID).first?.activate()
            } else {
                self?.ui.toast(L("toast_t3_failed"))
            }
        }
    }

    /// Kjører «t3 app <sti>» og sier om det gikk. Bruker kommandoen T3 Code legger i ~/.local/bin, ellers den som
    /// følger med appen (Electron kjørt som Node). Avbrytes etter 10 sekunder.
    nonisolated private static func runT3App(app: URL, path: String) -> Bool {
        let p = Process()
        let wrapper = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/t3")
        if FileManager.default.isExecutableFile(atPath: wrapper.path) {
            p.executableURL = wrapper
            p.arguments = ["app", path]
        } else {
            guard let bundle = Bundle(url: app), let exe = bundle.executableURL else { return false }
            let cli = app.appendingPathComponent("Contents/Resources/app.asar/apps/server/dist/bin.mjs").path
            p.executableURL = exe
            p.arguments = [cli, "app", path]
            var env = ProcessInfo.processInfo.environment
            env["ELECTRON_RUN_AS_NODE"] = "1"
            p.environment = env
        }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let deadline = Date().addingTimeInterval(10)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if p.isRunning {
            p.terminate()
            return false
        }
        return p.terminationStatus == 0
    }

    /// Kodeagenten som vises (valgt i Innstillinger), om en er installert.
    var agent: Agent? { AgentSettings.shared.active }

    /// ⌥⌘K: åpner kodeagenten i den valgte mappen, ellers i mappen man står i
    /// (i to trær: det aktive treets valgte mappe, ellers roten).
    func openAgentHere() {
        let items = commandItems
        if items.count == 1, items[0].isFolder {
            openInAgent(items[0].url)
        } else {
            openInAgent(dualTree ? dual.active.root : url)
        }
    }

    /// Starter kodeagenten i [folder]: i en ny Tabby-fane om Tabby er installert, ellers i et nytt Terminal-vindu.
    /// Vi lager et lite .command-skript som terminalen kjører (Terminal krever da ingen automasjonstillatelse, og Tabby
    /// kjører .command-filer gitt på kommandolinjen uten å spørre). Skriptet sletter seg selv, og når agenten avsluttes
    /// står skallet igjen i mappen.
    /// Med [prompt] får agenten den som første beskjed (når agenten kan det; ellers legges den på utklippstavlen).
    /// [arguments] gis til agenten som de er (som `--resume <id>`).
    func openInAgent(_ folder: URL, prompt: String? = nil, arguments: [String] = []) {
        guard let agent, let cli = agent.cliPath else { return }
        let tabby = tabbyApp
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        guard tabby != nil || terminal != nil else { return }
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var args = arguments
        if let prompt {
            if let a = agent.promptArguments(prompt) {
                args += a
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                ui.toast(L("agent_prompt_copied"))
            }
        }
        let script = """
        #!/bin/sh
        rm -f -- "$0"
        cd \(quote(folder.path)) || exit 1
        clear
        \(([cli] + args).map(quote).joined(separator: " "))
        exec "${SHELL:-/bin/zsh}" -l

        """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("filetastic-\(agent.rawValue)-\(UUID().uuidString).command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            NSSound.beep()
            return
        }
        if let tabby {
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = [file.path]
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: tabby, configuration: config)
        } else if let terminal {
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Quick Look

    var previewURLs: [URL] { selectedItems.map(\.url) }

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !selection.isEmpty {
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    private func quickLookReload() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible {
            p.reloadData()
        }
    }

    // MARK: Endringer

    private var fm: FileManager { FileManager.default }

    private func registerUndo(_ name: String, _ action: @escaping @MainActor (Browser) -> Void) {
        guard let um = NSApp.keyWindow?.undoManager ?? NSApp.mainWindow?.undoManager else { return }
        um.registerUndo(withTarget: self) { b in MainActor.assumeIsolated { action(b) } }
        um.setActionName(name)
    }

    func trash(_ list: [FileItem]) { trash(urls: list.map(\.url)) }

    func trash(urls list: [URL]) {
        guard !list.isEmpty else { return }
        var moved: [(URL, URL)] = []
        var failed: String?
        for url in list {
            var result: NSURL?
            do {
                try fm.trashItem(at: url, resultingItemURL: &result)
                if let r = result as URL? { moved.append((url, r)) }
            } catch {
                failed = error.localizedDescription
            }
        }
        if !moved.isEmpty {
            registerUndo(L("undo_trash")) { $0.restore(moved) }
            ui.toast(Lp("toast_trashed", moved.count))
        }
        if let failed { ui.toast(failed) }
        selection = []
        reload()
    }

    /// Sletter for godt, uten papirkurven. Spør alltid først (se presentDeletePermanently).
    func deletePermanently(_ list: [FileItem]) {
        guard !list.isEmpty else { return }
        var deleted = 0
        var failed: String?
        for item in list {
            do {
                try fm.removeItem(at: item.url)
                deleted += 1
            } catch {
                failed = error.localizedDescription
            }
        }
        if deleted > 0 { ui.toast(Lp("toast_deleted", deleted)) }
        if let failed { ui.toast(failed) }
        selection = []
        reload()
    }

    /// Antall objekter i papirkurven, eller nil når macOS ikke gir tilgang (krever Full disktilgang).
    func trashItemCount() -> Int? {
        try? fm.contentsOfDirectory(atPath: Place.trash.url.path).filter { $0 != ".DS_Store" }.count
    }

    /// Ber Finder tømme papirkurven (også på eksterne disker). Det krever ikke Full disktilgang, men macOS spør
    /// første gang om Filetastic får styre Finder. Spør alltid brukeren først (se presentEmptyTrash).
    func emptyTrash() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"Finder\" to empty trash"]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let ok = proc.terminationStatus == 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if ok {
                        self.ui.toast(L("toast_trash_emptied"))
                    } else if message.contains("-1743") || message.contains("-10004") {
                        self.ui.toast(L("error_empty_trash_automation"))
                    } else {
                        self.ui.toast(message.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    if self.url.path == Place.trash.id { self.reload() }
                }
            }
        }
        do {
            try p.run()
        } catch {
            ui.toast(error.localizedDescription)
        }
    }

    private func restore(_ pairs: [(URL, URL)]) {
        var restored: Set<String> = []
        for (original, trashed) in pairs where (try? fm.moveItem(at: trashed, to: original)) != nil {
            restored.insert(original.standardizedFileURL.path)
        }
        selection = restored
        reload()
    }

    /// Gir en feilmelding, eller nil når navnet ble endret.
    func rename(_ item: FileItem, to newName: String) -> String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else { return L("error_invalid_name") }
        if name == item.name { return nil }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) && name.lowercased() != item.name.lowercased() {
            return L("error_name_taken", name)
        }
        do {
            try fm.moveItem(at: item.url, to: dest)
        } catch {
            return error.localizedDescription
        }
        let original = item.url
        registerUndo(L("undo_rename")) { b in
            if (try? FileManager.default.moveItem(at: dest, to: original)) != nil {
                b.selection = [original.path]
                b.reload()
            }
        }
        selection = [dest.standardizedFileURL.path]
        anchor = selection.first
        cursor = anchor
        reload()
        if dualTree { dual.active.selectWhenLoaded(selection) }
        return nil
    }

    /// Gir en feilmelding, eller nil når mappen ble laget.
    func createFolder(named raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else { return L("error_invalid_name") }
        let dest = url.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) { return L("error_name_taken", name) }
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        } catch {
            return error.localizedDescription
        }
        registerUndo(L("undo_new_folder")) { b in
            try? FileManager.default.trashItem(at: dest, resultingItemURL: nil)
            b.reload()
        }
        selection = [dest.standardizedFileURL.path]
        anchor = selection.first
        cursor = anchor
        reload()
        return nil
    }

    func duplicate(_ list: [FileItem]) {
        var created: Set<String> = []
        for item in list {
            let dest = uniqueURL(in: item.url.deletingLastPathComponent(), name: item.name, copy: true)
            do {
                try fm.copyItem(at: item.url, to: dest)
                created.insert(dest.standardizedFileURL.path)
            } catch {
                ui.toast(error.localizedDescription)
            }
        }
        if !created.isEmpty { selection = created }
        reload()
        if dualTree { dual.active.selectWhenLoaded(created) }
    }

    // MARK: Utklippstavle, dra og slipp

    func copyToPasteboard(_ list: [FileItem]) {
        guard !list.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(list.map { $0.url as NSURL })
        ui.toast(Lp("toast_copied_files", list.count))
    }

    func copyPaths(_ list: [FileItem]) {
        let paths = list.isEmpty ? [url.path] : list.map(\.path)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
        ui.toast(paths.count == 1 ? L("toast_path_copied") : Lp("toast_paths_copied", paths.count))
    }

    /// Limer inn filene på utklippstavlen i mappen som vises. [move]: flytt i stedet for å kopiere (⌥⌘V).
    func paste(move: Bool) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty { NSSound.beep(); return }
        transfer(urls, to: url, move: move)
    }

    /// Filer som slippes på en mappe: flyttes på samme disk, kopieres til en annen disk. ⌥ kopierer alltid.
    func drop(_ providers: [NSItemProvider], into dest: URL) -> Bool {
        let copyKey = NSEvent.modifierFlags.contains(.option)
        return loadURLs(providers) { urls in
            let destVolume = (try? dest.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
            let sameVolume = urls.allSatisfy {
                let v = (try? $0.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
                return v != nil && v == destVolume
            }
            let move = sameVolume && !copyKey
            // Mapper i et git-repo flyttes bare etter at brukeren har bekreftet: et slipp på feil mappe kan ellers
            // flytte hele kildekoden uten at man merker det.
            if move, self.needsMoveConfirmation(urls, to: dest) {
                self.presentConfirmMove(urls, to: dest)
            } else {
                self.transfer(urls, to: dest, move: move)
            }
        }
    }

    /// Om et slipp flytter minst én mappe som ligger i et git-repo (til et annet sted enn der den ligger).
    private func needsMoveConfirmation(_ urls: [URL], to dest: URL) -> Bool {
        let destPath = dest.standardizedFileURL.path
        return urls.contains { u in
            let s = u.standardizedFileURL
            guard s.deletingLastPathComponent().path != destPath, !destPath.hasPrefix(s.path + "/") else { return false }
            let isDir = (try? s.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return isDir && Git.root(of: s.path) != nil
        }
    }

    /// Filer sluppet på papirkurven i sidepanelet flyttes dit (kan angres med ⌘Z).
    func dropToTrash(_ providers: [NSItemProvider]) -> Bool {
        loadURLs(providers) { [weak self] in self?.trash(urls: $0) }
    }

    /// Henter fil-URL-ene fra et slipp og kaller [done] på hovedtråden (ikke om slippet var tomt).
    private func loadURLs(_ providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var urls: [URL] = []
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                if let u = obj as? URL {
                    lock.lock()
                    urls.append(u)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                guard !urls.isEmpty else { return }
                done(urls)
            }
        }
        return true
    }

    func dragProvider(_ item: FileItem) -> NSItemProvider {
        NSItemProvider(object: item.url as NSURL)
    }

    /// Kopierer eller flytter filer til [dest] i bakgrunnen. Navn som finnes fra før får et tall eller «kopi».
    func transfer(_ sources: [URL], to dest: URL, move: Bool) {
        let destPath = dest.standardizedFileURL.path
        let list = sources.map(\.standardizedFileURL).filter { s in
            // Ikke inn i seg selv, og flytting til mappen filen allerede ligger i gjør ingenting
            if destPath == s.path || destPath.hasPrefix(s.path + "/") { return false }
            if move && s.deletingLastPathComponent().path == destPath { return false }
            return true
        }
        guard !list.isEmpty else { return }
        Task {
            let (done, errors) = await Task.detached(priority: .userInitiated) { () -> ([String], [String]) in
                var done: [String] = []
                var errors: [String] = []
                let fm = FileManager.default
                for s in list {
                    let sameFolder = s.deletingLastPathComponent().path == destPath
                    let target = uniqueURL(in: dest, name: s.lastPathComponent, copy: sameFolder)
                    do {
                        if move { try fm.moveItem(at: s, to: target) } else { try fm.copyItem(at: s, to: target) }
                        done.append(target.standardizedFileURL.path)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
                return (done, errors)
            }.value
            if destPath == url.path {
                selection = Set(done)
                reload()
            }
            if let e = errors.first {
                ui.toast(e)
            } else if !done.isEmpty {
                ui.toast(Lp(move ? "toast_moved" : "toast_copied", done.count))
            }
        }
    }

    // MARK: Disker

    func eject(_ place: Place) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: place.url)
            if url.path.hasPrefix(place.id) { goHome() }
        } catch {
            ui.toast(error.localizedDescription)
        }
    }
}

/// Stiene til favorittene i sidepanelet. Felles for alle vinduene, så en ny favoritt vises i alle.
@MainActor @Observable
final class Favourites {
    static let shared = Favourites()

    var paths: [String] { didSet { UserDefaults.standard.set(paths, forKey: "favourites") } }

    private init() {
        paths = UserDefaults.standard.stringArray(forKey: "favourites") ?? Place.builtIn.map(\.id)
    }
}

/// Egne navn (alias) og symboler for steder i sidepanelet, etter sti. Favorittene og prosjektene til hver
/// kodeagent har hvert sitt sett, så de kan tilpasses hver for seg. Aliaset endrer bare navnet i sidepanelet, ikke mappen på disken.
/// Felles for alle vinduene.
@MainActor @Observable
final class PlaceCustomizations {
    static let favourites = PlaceCustomizations(key: "favourite")
    static let claude = PlaceCustomizations(key: "claude_project")
    static let codex = PlaceCustomizations(key: "codex_project")
    static let vibe = PlaceCustomizations(key: "vibe_project")
    static let gemini = PlaceCustomizations(key: "gemini_project")

    @ObservationIgnored private let key: String
    private(set) var names: [String: String] { didSet { UserDefaults.standard.set(names, forKey: key + "_names") } }
    private(set) var icons: [String: String] { didSet { UserDefaults.standard.set(icons, forKey: key + "_icons") } }

    private init(key: String) {
        self.key = key
        let d = UserDefaults.standard
        names = d.dictionary(forKey: key + "_names") as? [String: String] ?? [:]
        icons = d.dictionary(forKey: key + "_icons") as? [String: String] ?? [:]
    }

    /// [standard] med eget navn og symbol når det er satt.
    func apply(_ standard: Place) -> Place {
        var p = Place(url: standard.url, name: names[standard.id] ?? standard.name, icon: icons[standard.id] ?? standard.icon,
                      ejectable: standard.ejectable)
        p.standardName = standard.name
        p.standardIcon = standard.icon
        return p
    }

    /// Setter eget navn og symbol. nil (eller tomt navn) gir tilbake standardnavnet eller -symbolet.
    func customize(_ place: Place, name: String?, icon: String?) {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        names[place.id] = n.isEmpty || n == place.standardName ? nil : n
        icons[place.id] = icon == nil || icon == place.standardIcon ? nil : icon
    }

    func reset(path: String) {
        names[path] = nil
        icons[path] = nil
    }
}

private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
    a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
}

/// Følger med på endringer i en mappe (nye, slettede og omdøpte filer).
final class DirWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(path: String, onChange: @escaping @MainActor () -> Void) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link, .attrib], queue: .main
        )
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}
