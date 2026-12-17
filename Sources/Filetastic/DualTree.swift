import AppKit
import SwiftUI

/// To mappetrær side om side (⌘3). Filer flyttes mellom dem ved å dra dem over, eller med knappene i midten.
@MainActor @Observable
final class DualTree {
    @ObservationIgnored unowned let browser: Browser
    let left: TreePane
    let right: TreePane
    /// Treet som sist ble klikket i (det får tastaturet).
    var activeIsLeft = true

    init(browser: Browser) {
        self.browser = browser
        left = TreePane(key: "dual_left", fallback: browser.url, browser: browser)
        right = TreePane(key: "dual_right", fallback: FileManager.default.homeDirectoryForCurrentUser, browser: browser)
    }

    func other(_ pane: TreePane) -> TreePane { pane === left ? right : left }

    /// Treet som har tastaturet.
    var active: TreePane { activeIsLeft ? left : right }

    /// ⇥: tastaturet går til det andre treet.
    func switchSide() { activeIsLeft.toggle() }

    /// Feltene ⇥ går mellom, i rekkefølge: venstre adresse, venstre tre, høyre adresse, høyre tre.
    enum Slot: Equatable {
        case address(left: Bool)
        case tree(left: Bool)
    }

    private static let tabOrder: [Slot] = [.address(left: true), .tree(left: true), .address(left: false), .tree(left: false)]

    private(set) var focusRequest: Slot?
    private(set) var focusTick = 0

    func focus(_ slot: Slot) {
        focusRequest = slot
        focusTick += 1
    }

    /// ⇥ går til neste felt, ⇧⇥ til forrige.
    func tab(from slot: Slot, backwards: Bool) {
        let order = Self.tabOrder
        let i = order.firstIndex(of: slot) ?? 0
        focus(order[(i + (backwards ? order.count - 1 : 1)) % order.count])
    }

    /// ⌥⌘U: trærne bytter rotmappe.
    func swapSides() {
        let l = left.root, r = right.root
        left.setRoot(r)
        right.setRoot(l)
    }

    /// ⌥⌘← / ⌥⌘→: mappen som er valgt i det aktive treet (eller mappen en valgt fil ligger i, eller roten)
    /// vises i treet på den siden pilen peker. Peker pilen mot det aktive treet, vises den der.
    func showSelection(inLeft: Bool) {
        let from = active
        var folder = from.root
        if let item = from.selectedItems.first {
            folder = item.isFolder ? item.url : item.url.deletingLastPathComponent()
        }
        (inLeft ? left : right).setRoot(folder)
        activeIsLeft = inLeft
    }

    /// Flytter eller kopierer det som er valgt i [from] til målmappen i det andre treet.
    func send(from: TreePane, move: Bool) {
        let items = from.selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        browser.transfer(items.map(\.url), to: other(from).target, move: move)
        if move { from.selection = [] }
    }
}

/// Et mappetre: en rotmappe der mapper kan foldes ut. Mappene som vises følges med på, så treet
/// oppdateres når filer flyttes inn eller ut (også fra det andre treet eller fra Finder).
@MainActor @Observable
final class TreePane {
    struct Row: Identifiable {
        let id: String
        let depth: Int
        var item: FileItem?
        /// En linje uten fil: «Laster …», «Mappen er tom» eller en feilmelding.
        var note: String?
        var isError = false
    }

    private(set) var root: URL
    private(set) var expanded: Set<String> = []
    private(set) var children: [String: [FileItem]] = [:]
    private(set) var errors: [String: LoadError] = [:]
    var selection: Set<String> = []
    private(set) var scrollTarget: String?
    private(set) var scrollTick = 0

    @ObservationIgnored private let key: String
    @ObservationIgnored unowned let browser: Browser
    @ObservationIgnored private var anchor: String?
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var watchers: [String: DirWatcher] = [:]
    @ObservationIgnored private var dirty: Set<String> = []
    @ObservationIgnored private var reloadWork: DispatchWorkItem?
    @ObservationIgnored private var pendingSelection: Set<String> = []
    /// Git-statusen for hvert repo som vises i treet, etter rotmappen i repoet (se Git.swift).
    var gitStates: [String: GitState] = [:]
    /// Repoet hver innlest mappe ligger i (nil utenfor et repo).
    @ObservationIgnored var gitRoots: [String: String?] = [:]
    @ObservationIgnored var gitWatchers: [String: RepoWatcher] = [:]
    @ObservationIgnored var gitWork: [String: DispatchWorkItem] = [:]

    init(key: String, fallback: URL, browser: Browser) {
        self.key = key
        self.browser = browser
        var start = fallback
        var isDir: ObjCBool = false
        if let saved = UserDefaults.standard.string(forKey: key),
           FileManager.default.fileExists(atPath: saved, isDirectory: &isDir), isDir.boolValue {
            start = URL(fileURLWithPath: saved)
        }
        root = start.standardizedFileURL
        load(root.path)
    }

    // MARK: Rot

    var canGoUp: Bool { root.path != "/" }

    func setRoot(_ url: URL) {
        let u = url.standardizedFileURL
        guard u.path != root.path else { return }
        let old = root.path
        root = u
        expanded = []
        children = [:]
        errors = [:]
        watchers = [:]
        resetGit()
        selection = []
        anchor = nil
        cursor = nil
        UserDefaults.standard.set(u.path, forKey: key)
        // Mappen man kom fra foldes ut når man går opp, så man ser hvor man var
        if old.hasPrefix(u.path == "/" ? "/" : u.path + "/") {
            var p = URL(fileURLWithPath: old)
            var chain: [String] = []
            while p.path != u.path && p.path != "/" {
                chain.append(p.path)
                p = p.deletingLastPathComponent().standardizedFileURL
            }
            for c in chain { expanded.insert(c); load(c) }
            selectOnly(old)
        }
        load(u.path)
    }

    func goUp() { if canGoUp { setRoot(root.deletingLastPathComponent()) } }

    /// Skrevet sti: en mappe blir roten, en fil vises i mappen sin. Gir false når stien ikke finnes.
    func goTo(address raw: String) -> Bool {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        s = (s as NSString).expandingTildeInPath
        if !s.hasPrefix("/") { s = root.appendingPathComponent(s).path }
        let target = URL(fileURLWithPath: s).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue { setRoot(target) } else { setRoot(target.deletingLastPathComponent()); selectOnly(target.path) }
        return true
    }

    // MARK: Innlesing

    private func load(_ path: String) {
        if watchers[path] == nil {
            watchers[path] = DirWatcher(path: path) { [weak self] in self?.scheduleReload(path) }
        }
        let dir = URL(fileURLWithPath: path)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FileItem.list(dir) }
            }.value
            guard path == root.path || expanded.contains(path) else { return }
            switch result {
            case .success(let list):
                children[path] = list.sorted { a, b in
                    if a.isFolder != b.isFolder { return a.isFolder }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                errors[path] = nil
                refreshGit(forDir: path)
                let found = pendingSelection.filter { p in list.contains { $0.path == p } }
                if !found.isEmpty {
                    pendingSelection = []
                    selection = found
                    anchor = found.first
                    cursor = found.first
                    scrollTarget = cursor
                    scrollTick += 1
                }
            case .failure(let e):
                children[path] = []
                errors[path] = LoadError(e)
            }
            pruneSelection()
        }
    }

    /// Tar bort valgte filer som ikke finnes lenger eller ligger i en mappe som er foldet inn.
    /// Filer i mapper som ennå ikke er lest inn, beholdes (de vises straks mappen er lest).
    private func pruneSelection() {
        let kept = selection.filter { p in
            let parent = URL(fileURLWithPath: p).deletingLastPathComponent().standardizedFileURL.path
            guard parent == root.path || expanded.contains(parent) else { return false }
            guard let list = children[parent] else { return true }
            return list.contains { $0.path == p }
        }
        if kept != selection { selection = kept }
    }

    /// En mappe er endret på disken. Mange endringer på rad gir én ny innlesing.
    private func scheduleReload(_ path: String) {
        dirty.insert(path)
        reloadWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let list = self.dirty
                self.dirty = []
                for p in list where p == self.root.path || self.expanded.contains(p) { self.load(p) }
            }
        }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func reload() {
        load(root.path)
        for p in expanded { load(p) }
    }

    // MARK: Utfolding

    func isExpanded(_ item: FileItem) -> Bool { expanded.contains(item.path) }

    func toggle(_ item: FileItem) {
        guard item.isFolder else { return }
        if expanded.contains(item.path) { collapse(item.path) } else { expand(item.path) }
    }

    private func expand(_ path: String) {
        expanded.insert(path)
        load(path)
    }

    private func collapse(_ path: String) {
        let prefix = path + "/"
        let gone = expanded.filter { $0 == path || $0.hasPrefix(prefix) }
        expanded.subtract(gone)
        for p in gone {
            children[p] = nil
            errors[p] = nil
            watchers[p] = nil
        }
        let inside = selection.filter { $0.hasPrefix(prefix) }
        if !inside.isEmpty {
            selection.subtract(inside)
            selection.insert(path)
            cursor = path
            anchor = path
        }
    }

    // MARK: Linjene i treet

    var rows: [Row] {
        var out: [Row] = []
        let hidden = browser.showHidden
        func add(_ dir: String, _ depth: Int) {
            if let e = errors[dir] {
                out.append(Row(id: "#" + dir, depth: depth, note: e.message, isError: true))
                return
            }
            guard let list = children[dir] else {
                out.append(Row(id: "#" + dir, depth: depth, note: L("dual_loading")))
                return
            }
            let shown = list.filter { hidden || !$0.isHidden }
            if shown.isEmpty {
                out.append(Row(id: "#" + dir, depth: depth, note: L("empty_folder")))
            }
            for item in shown {
                out.append(Row(id: item.path, depth: depth, item: item))
                if item.isFolder && expanded.contains(item.path) { add(item.path, depth + 1) }
            }
        }
        add(root.path, 0)
        return out
    }

    var itemRows: [FileItem] { rows.compactMap(\.item) }

    var selectedItems: [FileItem] { itemRows.filter { selection.contains($0.path) } }

    /// Velger [path] når mappen den ligger i er lest inn på nytt (etter å ha endret navn eller duplisert).
    func selectWhenLoaded(_ paths: Set<String>) {
        guard let first = paths.first else { return }
        let parent = URL(fileURLWithPath: first).deletingLastPathComponent().standardizedFileURL.path
        guard parent == root.path || expanded.contains(parent) else { return }
        pendingSelection = paths
        load(parent)
    }

    /// Mappen filer fra det andre treet havner i: den valgte mappen når det er valgt nøyaktig én, ellers roten.
    var target: URL {
        if selection.count == 1, let item = selectedItems.first, item.isFolder { return item.url }
        return root
    }

    // MARK: Utvalg

    func selectOnly(_ path: String) {
        selection = [path]
        anchor = path
        cursor = path
        scrollTarget = path
        scrollTick += 1
    }

    func clearSelection() {
        selection = []
        anchor = nil
        cursor = nil
    }

    /// Klikk: ⌘ legger til/fjerner, ⇧ velger et område, dobbeltklikk folder ut en mappe eller åpner en fil.
    func click(_ item: FileItem) {
        let event = NSApp.currentEvent
        let mods = event?.modifierFlags ?? []
        if (event?.clickCount ?? 1) >= 2 && !mods.contains(.command) && !mods.contains(.shift) {
            if item.isFolder { toggle(item) } else { openFile(item) }
            return
        }
        let list = itemRows
        if mods.contains(.command) {
            if selection.contains(item.path) { selection.remove(item.path) } else { selection.insert(item.path) }
            anchor = item.path
        } else if mods.contains(.shift), let a = anchor,
                  let i = list.firstIndex(where: { $0.path == a }),
                  let j = list.firstIndex(where: { $0.path == item.path }) {
            selection = Set(list[min(i, j)...max(i, j)].map(\.path))
        } else {
            selection = [item.path]
            anchor = item.path
        }
        cursor = item.path
    }

    func moveSelection(_ delta: Int, extend: Bool) {
        let list = itemRows
        guard !list.isEmpty else { return }
        let current = cursor.flatMap { c in list.firstIndex { $0.path == c } }
        let next = current.map { min(max($0 + delta, 0), list.count - 1) } ?? (delta > 0 ? 0 : list.count - 1)
        let path = list[next].path
        if extend, let a = anchor, let i = list.firstIndex(where: { $0.path == a }) {
            selection = Set(list[min(i, next)...max(i, next)].map(\.path))
            cursor = path
            scrollTarget = path
            scrollTick += 1
        } else {
            selectOnly(path)
        }
    }

    #if DEBUG
    /// Bare for skjermbilder: «rot|mappe,mappe|valgt,valgt» (se FILETASTIC_DUAL_LEFT og _RIGHT i App.swift).
    func debugShow(_ spec: String) {
        let parts = spec.components(separatedBy: "|")
        func list(_ i: Int) -> [String] {
            parts.count > i ? parts[i].split(separator: ",").map { URL(fileURLWithPath: String($0)).standardizedFileURL.path } : []
        }
        if let r = parts.first, !r.isEmpty { setRoot(URL(fileURLWithPath: r)) }
        for p in list(1) { expand(p) }
        let sel = list(2)
        if !sel.isEmpty {
            selection = Set(sel)
            anchor = sel.first
            cursor = sel.last
        }
    }
    #endif

    /// Et bilde vises i bildeviseren (med de andre bildene i samme mappe), andre filer i standardprogrammet.
    func openFile(_ item: FileItem) {
        guard ImageViewer.isImage(item.url), let b = Browser.active else { NSWorkspace.shared.open(item.url); return }
        let parent = item.url.deletingLastPathComponent().standardizedFileURL.path
        ImageViewer.show(item, among: children[parent] ?? [item], in: b)
    }

    /// ↩: en mappe blir roten i treet (man går inn i den), en fil åpnes.
    func openSelection() {
        let items = selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        let files = items.filter { !$0.isFolder }
        if files.count == 1, let file = files.first { openFile(file) } else { for item in files { NSWorkspace.shared.open(item.url) } }
        if let folder = items.first(where: \.isFolder) { setRoot(folder.url) }
    }

    /// → folder ut mappen, ← folder den inn eller går til mappen over.
    func expandOrCollapse(open: Bool) {
        guard let c = cursor, let item = itemRows.first(where: { $0.path == c }) else { moveSelection(1, extend: false); return }
        if open {
            if item.isFolder && !isExpanded(item) { expand(item.path) } else { moveSelection(1, extend: false) }
        } else if item.isFolder && isExpanded(item) {
            collapse(item.path)
        } else {
            let parent = item.url.deletingLastPathComponent().standardizedFileURL.path
            if parent != root.path && expanded.contains(parent) { selectOnly(parent) }
        }
    }
}

// MARK: - Visning

/// De to trærne med knappene for å flytte og kopiere mellom dem.
struct DualTreeView: View {
    @Environment(Browser.self) private var b
    private var d: DualTree { b.dual }

    var body: some View {
        HStack(spacing: 0) {
            TreePaneView(pane: d.left, isLeft: true)
            middle
            TreePaneView(pane: d.right, isLeft: false)
        }
        .padding(10)
    }

    private var middle: some View {
        VStack(spacing: 8) {
            Spacer()
            PButton(text: L("dual_move_right"), enabled: !d.left.selection.isEmpty, help: L("dual_move_right_help"), expand: true) {
                d.send(from: d.left, move: true)
            }
            PButton(text: L("dual_move_left"), enabled: !d.right.selection.isEmpty, help: L("dual_move_left_help"), expand: true) {
                d.send(from: d.right, move: true)
            }
            PDivider(color: PT.border.opacity(0.4)).padding(.vertical, 4)
            PButton(text: L("dual_copy_right"), enabled: !d.left.selection.isEmpty, help: L("dual_copy_right_help"), expand: true) {
                d.send(from: d.left, move: false)
            }
            PButton(text: L("dual_copy_left"), enabled: !d.right.selection.isEmpty, help: L("dual_copy_left_help"), expand: true) {
                d.send(from: d.right, move: false)
            }
            PDivider(color: PT.border.opacity(0.4)).padding(.vertical, 4)
            PButton(text: L("dual_path_right"), enabled: d.left.root != d.right.root, help: L("dual_path_right_help"), expand: true) {
                d.right.setRoot(d.left.root)
            }
            PButton(text: L("dual_path_left"), enabled: d.left.root != d.right.root, help: L("dual_path_left_help"), expand: true) {
                d.left.setRoot(d.right.root)
            }
            Spacer()
        }
        .frame(width: 112)
        .padding(.horizontal, 10)
    }
}

private struct TreePaneView: View {
    let pane: TreePane
    let isLeft: Bool
    @FocusState private var focused: Bool
    @FocusState private var addressFocused: Bool
    @ViewState private var dropTarget = false
    @ViewState private var address = ""

    @Environment(Browser.self) private var b
    private var active: Bool { b.dual.activeIsLeft == isLeft }

    var body: some View {
        VStack(spacing: 0) {
            header
            PDivider(color: PT.border.opacity(0.5))
            tree
            PDivider(color: PT.border.opacity(0.5))
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Treet som har tastaturet er litt lysere, så man ser hvor piltastene virker
            ZStack {
                PT.fg.opacity(PT.panelAlpha)
                Color.white.opacity(active && focused ? 0.08 : 0)
            }
        }
        .animation(.easeOut(duration: 0.12), value: active && focused)
        .pBorder(dropTarget || (active && focused) ? PT.link : PT.border, dropTarget ? 2 : 1)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { handleKey($0) }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { b.drop($0, into: pane.root) }
        .onChange(of: focused) { if focused { b.dual.activeIsLeft = isLeft } }
        .onChange(of: b.dual.activeIsLeft) { if b.dual.activeIsLeft == isLeft && !addressFocused { focused = true } }
        .onChange(of: addressFocused) { if addressFocused { b.dual.activeIsLeft = isLeft } }
        .onChange(of: b.dual.focusTick) {
            switch b.dual.focusRequest {
            case .address(let left) where left == isLeft: addressFocused = true
            case .tree(let left) where left == isLeft: focused = true
            default: break
            }
        }
        .onChange(of: pane.root, initial: true) { address = pane.root.path }
        .onAppear { if isLeft { focused = true } }
    }

    // MARK: Toppen: opp, steder og sti

    private var header: some View {
        HStack(spacing: 4) {
            TopIconButton(icon: "arrow.up", help: L("up"), enabled: pane.canGoUp) { pane.goUp() }
            Menu {
                Section(L("sidebar_favourites")) {
                    ForEach(b.favourites) { p in
                        Button(p.name) { pane.setRoot(p.url) }
                    }
                }
                if let agent = b.agent, !b.agentProjects.isEmpty {
                    Section(agent.name) {
                        ForEach(b.agentProjects) { p in
                            Button(p.name) { pane.setRoot(p.url) }
                        }
                    }
                }
                Section(L("sidebar_locations")) {
                    ForEach(b.volumes) { p in
                        Button(p.name) { pane.setRoot(p.url) }
                    }
                }
            } label: {
                Image(systemName: "folder").foregroundStyle(PT.topBarText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 6)
            .help(L("dual_places"))
            TopIconButton(icon: "house", help: L("place_home") + " (⇧⌘H)", enabled: pane.root.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path) {
                pane.setRoot(FileManager.default.homeDirectoryForCurrentUser)
            }
            PField(placeholder: L("address_placeholder"), text: $address, onSubmit: {
                if !pane.goTo(address: address) {
                    NSSound.beep()
                    b.ui.toast(L("error_path_not_found", address))
                    address = pane.root.path
                }
                focused = true
            }, focused: $addressFocused, onTab: { back in
                b.dual.tab(from: .address(left: isLeft), backwards: back)
            })
        }
        .padding(6)
        .background(PT.topBar.opacity(0.6))
    }

    // MARK: Treet

    private var tree: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pane.rows) { row in
                            if let item = row.item {
                                TreeRow(pane: pane, item: item, depth: row.depth, selected: pane.selection.contains(item.path)) {
                                    focused = true
                                }
                                .id(item.path)
                            } else if let note = row.note {
                                Text(note)
                                    .font(.system(size: PF.listSmall))
                                    .italic()
                                    .foregroundStyle(row.isError ? PT.red : PT.muted)
                                    .lineLimit(2)
                                    .padding(.leading, indent(row.depth) + 22)
                                    .frame(maxWidth: .infinity, minHeight: PF.rowHeight, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                    .background(Color.clear.contentShape(Rectangle()).onTapGesture {
                        pane.clearSelection()
                        focused = true
                    })
                }
                .onChange(of: pane.scrollTick) {
                    if let t = pane.scrollTarget { proxy.scrollTo(t) }
                }
            }
        }
    }

    // MARK: Bunnen: utvalg og mål

    private var footer: some View {
        HStack(spacing: 6) {
            if !pane.selection.isEmpty {
                Text(L("dual_selected", pane.selection.count))
                Text("·")
            }
            Image(systemName: "arrow.down.to.line").font(.system(size: 10))
            Text(L("dual_target", displayName(pane.target)))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(PT.muted)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .help(L("dual_target_help"))
    }

    private func displayName(_ url: URL) -> String {
        url.path == "/" ? "/" : FileManager.default.displayName(atPath: url.path)
    }

    // MARK: Tastatur

    private func handleKey(_ p: KeyPress) -> KeyPress.Result {
        let shift = p.modifiers.contains(.shift)
        let cmd = p.modifiers.contains(.command)
        // F5 kopierer og F6 flytter til det andre treet, som i Total Commander (med fn på de fleste Mac-tastaturer)
        switch p.characters {
        case "\u{F708}": b.dual.send(from: pane, move: false); return .handled
        case "\u{F709}": b.dual.send(from: pane, move: true); return .handled
        default: break
        }
        switch p.key {
        case .tab, KeyEquivalent("\u{19}"):
            b.dual.tab(from: .tree(left: isLeft), backwards: p.key != .tab || shift)
            return .handled
        case .return where !cmd:
            pane.openSelection()
            return .handled
        case .upArrow:
            if cmd { pane.goUp() } else { pane.moveSelection(-1, extend: shift) }
            return .handled
        case .downArrow:
            pane.moveSelection(1, extend: shift)
            return .handled
        case .rightArrow:
            pane.expandOrCollapse(open: true)
            return .handled
        case .leftArrow:
            pane.expandOrCollapse(open: false)
            return .handled
        case .escape:
            pane.clearSelection()
            return .handled
        case .deleteForward where !cmd:
            b.trash(urls: pane.selectedItems.map(\.url))
            return .handled
        default:
            return .ignored
        }
    }

    private func indent(_ depth: Int) -> CGFloat { CGFloat(depth) * 16 + 6 }
}

private struct TreeRow: View {
    let pane: TreePane
    let item: FileItem
    let depth: Int
    let selected: Bool
    let onClick: () -> Void
    @Environment(Browser.self) private var b
    @ViewState private var hover = false
    @ViewState private var dropTarget = false

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if item.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(PT.muted)
                        .rotationEffect(.degrees(pane.isExpanded(item) ? 90 : 0))
                        .frame(width: 16, height: PF.rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { pane.toggle(item) }
                } else {
                    Color.clear.frame(width: 16)
                }
            }
            FileIcon(item: item, size: PF.listIcon)
            Text(item.name)
                .font(.system(size: PF.list, weight: selected ? .semibold : .regular))
                .foregroundStyle(PT.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if item.isSymlink {
                Image(systemName: "arrow.turn.up.right").font(.system(size: 9, weight: .bold)).foregroundStyle(PT.muted)
            }
            GitBadge(item: item, state: pane.gitState(for: item))
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(depth) * 16 + 6)
        .padding(.trailing, 8)
        .frame(height: PF.rowHeight)
        .background(selected || dropTarget ? PT.pressedBg : hover ? PT.link.opacity(0.08) : Color.clear)
        .pBorder(selected || dropTarget ? PT.pressedBorder : Color.clear)
        .opacity(dimming(item, pane.gitState(for: item)))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            onClick()
            pane.click(item)
        }
        .onDrag { NSItemProvider(object: item.url as NSURL) }
        .if(item.isFolder) { $0.onDrop(of: [.fileURL], isTargeted: $dropTarget) { b.drop($0, into: item.url) } }
        .help(item.path)
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        let targets = pane.selection.contains(item.path) ? pane.selectedItems : [item]
        let d = b.dual
        if item.isFolder {
            Button(pane.isExpanded(item) ? L("dual_collapse") : L("dual_expand")) { pane.toggle(item) }
            Button(L("dual_set_root")) { pane.setRoot(item.url) }
            Button(L("dual_open_other")) { d.other(pane).setRoot(item.url) }
            if let agent = b.agent { Button(L("menu_open_in_agent", agent.name)) { b.openInAgent(item.url) } }
            if b.vscodeApp != nil { Button(L("menu_open_in_vscode")) { b.openInVSCode(item.url) } }
            if b.t3App != nil { Button(L("menu_open_in_t3")) { b.openInT3(item.url) } }
        } else {
            Button(L("menu_open")) { NSWorkspace.shared.open(item.url) }
        }
        Divider()
        Button(L("dual_move_to_other")) {
            pane.selection = Set(targets.map(\.path))
            d.send(from: pane, move: true)
        }
        Button(L("dual_copy_to_other")) {
            pane.selection = Set(targets.map(\.path))
            d.send(from: pane, move: false)
        }
        Divider()
        Button(L("menu_copy_path")) { b.copyPaths(targets) }
        Button(L("menu_reveal_in_finder")) { b.revealInFinder(targets) }
        Divider()
        Button(L("menu_trash")) { b.trash(targets) }
    }
}
