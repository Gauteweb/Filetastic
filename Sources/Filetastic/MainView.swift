import AppKit
import SwiftUI

/// Hovedvinduet: toppfelt med adresselinje, sidepanel, fillisten, AI Monitor-panelet og statuslinjen nederst.
struct MainView: View {
    @Environment(Browser.self) private var b

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            if b.dualTree {
                DualTreeView()
            } else {
                HStack(spacing: 0) {
                    if b.showSidebar {
                        Sidebar()
                    }
                    ContentArea()
                    if b.showMonitor {
                        MonitorPanel()
                    }
                }
            }
            StatusBar()
        }
    }
}

// MARK: - Toppfelt

private struct TopBar: View {
    @Environment(Browser.self) private var b

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                if b.dualTree {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 16))
                        .foregroundStyle(PT.topBarText)
                        .padding(.horizontal, 8)
                    Text(L("dual_hint"))
                        .font(.system(size: PF.small))
                        .foregroundStyle(PT.muted)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 6)
                } else {
                    TopIconButton(icon: "sidebar.left", help: L("menu_toggle_sidebar") + " (⌥⌘S)", active: b.showSidebar) {
                        b.showSidebar.toggle()
                    }
                    .padding(.trailing, 4)
                    TopIconButton(icon: "chevron.left", help: L("back") + " (⌘[)", enabled: b.canGoBack) { b.goBack() }
                    TopIconButton(icon: "chevron.right", help: L("forward") + " (⌘])", enabled: b.canGoForward) { b.goForward() }
                    TopIconButton(icon: "arrow.up", help: L("up") + " (⌘↑)", enabled: b.canGoUp) { b.goUp() }
                    AddressBar()
                        .padding(.horizontal, 6)
                    FilterField()
                        .frame(width: 170)
                        .padding(.trailing, 6)
                }
                TopIconButton(icon: "list.bullet", help: L("menu_as_list") + " (⌘1)", active: !b.dualTree && b.viewMode == .list) {
                    b.viewMode = .list
                    b.dualTree = false
                }
                TopIconButton(icon: "square.grid.2x2", help: L("menu_as_icons") + " (⌘2)", active: !b.dualTree && b.viewMode == .grid) {
                    b.viewMode = .grid
                    b.dualTree = false
                }
                TopIconButton(icon: "rectangle.split.2x1", help: L("menu_dual") + " (⌘3)", active: b.dualTree) {
                    b.dualTree.toggle()
                }
                .padding(.trailing, 4)
                if !b.dualTree {
                    TopIconButton(icon: "chart.pie", help: L("usage_button")) {
                        b.ui.present(DiskUsageDialog())
                    }
                }
                TopIconButton(
                    icon: b.showHidden ? "eye" : "eye.slash",
                    help: (b.showHidden ? L("hidden_hide") : L("hidden_show")) + " (⇧⌘.)",
                    active: b.showHidden
                ) {
                    b.showHidden.toggle()
                }
                TopIconButton(icon: "questionmark.circle", help: L("menu_shortcuts") + " (⌘?)") {
                    b.ui.present(ShortcutsDialog())
                }
                TopIconButton(icon: "gearshape.fill", help: L("settings_title") + " (⌘,)") {
                    b.ui.present(SettingsDialog())
                }
                if !b.dualTree {
                    TopIconButton(image: aiMonitorIcon, help: L("menu_toggle_monitor") + " (⌥⌘I)", active: b.showMonitor) {
                        b.showMonitor.toggle()
                    }
                    .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 50)
            PDivider()
        }
        .background(PT.topBar.ignoresSafeArea(edges: .top))
    }
}

/// Adresselinjen: hele stien til mappen, som i en nettleser. Skriv en sti og trykk ↩ for å gå dit,
/// ⇥ fullfører mappenavn, esc angrer. Ikonet til venstre gir en meny med mappene over.
private struct AddressBar: View {
    @Environment(Browser.self) private var b
    @ViewState private var text = ""
    @ViewState private var editing = false

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(ancestors, id: \.path) { u in
                    Button {
                        b.go(u)
                    } label: {
                        Label { Text(FileManager.default.displayName(atPath: u.path)) } icon: { Image(nsImage: smallIcon(u.path)) }
                    }
                }
            } label: {
                Image(nsImage: smallIcon(b.url.path))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("address_parents"))

            AddressField(
                text: $text,
                focusTick: b.focusAddressTick,
                showHidden: b.showHidden,
                currentPath: b.url.path,
                onTab: { b.tab(from: .address, backwards: $0) },
                onCommit: commit,
                onCancel: {
                    text = b.url.path
                    b.requestListFocus()
                },
                onEditing: { e in
                    editing = e
                    if !e { text = b.url.path }
                }
            )
            .frame(maxWidth: .infinity)

            if b.loading {
                Spinner(size: 13)
            }
            Button {
                b.copyPaths([])
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12))
                    .foregroundStyle(PT.link)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("address_copy"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 32)
        .background(PT.fg.opacity(0.85))
        .pBorder(editing ? PT.link : PT.border.opacity(0.8))
        .onChange(of: b.url, initial: true) { if !editing { text = b.url.path } }
    }

    private var ancestors: [URL] {
        var list = [b.url]
        var u = b.url
        while u.path != "/" {
            u = u.deletingLastPathComponent().standardizedFileURL
            list.append(u)
        }
        return list
    }

    private func smallIcon(_ path: String) -> NSImage {
        let img = IconCache.icon(path, folder: true).copy() as! NSImage
        img.size = NSSize(width: 18, height: 18)
        return img
    }

    private func commit(_ s: String) {
        if !b.goTo(address: s) {
            NSSound.beep()
            b.ui.toast(L("error_path_not_found", s))
        }
    }
}

/// Tekstfeltet i adresselinjen. Bygget på NSTextField, så ⇥ kan fullføre stier og esc angre.
private struct AddressField: NSViewRepresentable {
    @Binding var text: String
    var focusTick: Int
    var showHidden: Bool
    /// Mappen man står i. Er teksten uendret, flytter ⇥ fokus videre i stedet for å fullføre.
    var currentPath: String
    var onTab: (Bool) -> Void
    var onCommit: (String) -> Void
    var onCancel: () -> Void
    var onEditing: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.lineBreakMode = .byClipping
        f.font = .systemFont(ofSize: 13.5)
        f.delegate = context.coordinator
        f.placeholderString = L("address_placeholder")
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.lastTick = focusTick
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        f.textColor = PT.c.text.ns
        if f.currentEditor() == nil && f.stringValue != text {
            f.stringValue = text
        }
        if context.coordinator.lastTick != focusTick {
            context.coordinator.lastTick = focusTick
            DispatchQueue.main.async {
                f.window?.makeFirstResponder(f)
                f.currentEditor()?.selectAll(nil)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressField
        var lastTick = 0

        init(_ parent: AddressField) { self.parent = parent }

        func controlTextDidBeginEditing(_ obj: Notification) {
            if let tv = (obj.userInfo?["NSFieldEditor"] as? NSTextView) {
                tv.insertionPointColor = PT.c.link.ns
            }
            parent.onEditing(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) { parent.onEditing(false) }

        func controlTextDidChange(_ obj: Notification) {
            if let f = obj.object as? NSTextField { parent.text = f.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onCommit(textView.string)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            case #selector(NSResponder.insertTab(_:)):
                let t = textView.string
                if t.isEmpty || t == parent.currentPath || t == parent.currentPath + "/" {
                    parent.onTab(false)
                } else {
                    complete(textView)
                }
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                parent.onTab(true)
                return true
            default:
                return false
            }
        }

        /// ⇥: fullfører mappenavnet (så langt alle treff er like), som i Terminal.
        private func complete(_ tv: NSTextView) {
            let typed = tv.string
            let expanded = (typed as NSString).expandingTildeInPath
            let dir: String, prefix: String
            if expanded.hasSuffix("/") {
                dir = expanded
                prefix = ""
            } else {
                dir = (expanded as NSString).deletingLastPathComponent
                prefix = (expanded as NSString).lastPathComponent
            }
            let fm = FileManager.default
            let showHidden = parent.showHidden || prefix.hasPrefix(".")
            let matches = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { name in
                    var isDir: ObjCBool = false
                    return name.lowercased().hasPrefix(prefix.lowercased())
                        && (showHidden || !name.hasPrefix("."))
                        && fm.fileExists(atPath: (dir as NSString).appendingPathComponent(name), isDirectory: &isDir)
                        && isDir.boolValue
                }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            guard let first = matches.first else { NSSound.beep(); return }
            var common = first
            for m in matches.dropFirst() {
                let n = zip(common.lowercased(), m.lowercased()).prefix { $0 == $1 }.count
                common = String(common.prefix(n))
            }
            if matches.count > 1 && common.count <= prefix.count { NSSound.beep(); return }
            let unique = matches.count == 1
            var result = (dir as NSString).appendingPathComponent(common)
            if typed.hasPrefix("~") { result = (result as NSString).abbreviatingWithTildeInPath }
            if unique { result += "/" }
            tv.string = result
            parent.text = result
        }
    }
}

/// Filteret: viser bare filene der navnet inneholder teksten (⌘F).
private struct FilterField: View {
    @Environment(Browser.self) private var b
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var b = b
        HStack(spacing: 6) {
            PField(placeholder: L("filter_placeholder"), text: $b.filter, icon: "line.3.horizontal.decrease", focused: $focused,
                   onTab: { b.tab(from: .list, backwards: $0) })
                .overlay(alignment: .trailing) {
                    if !b.filter.isEmpty {
                        Button {
                            b.filter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(PT.muted).padding(.trailing, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
        }
        .onChange(of: b.focusFilterTick) { focused = true }
        .onExitCommand {
            b.filter = ""
            b.requestListFocus()
        }
    }
}

// MARK: - Sidepanel

private struct Sidebar: View {
    @Environment(Browser.self) private var b
    @FocusState private var focused: Bool
    @FocusState private var searchFocused: Bool
    /// Søket i prosjektene til kodeagenten.
    @ViewState private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            if let agent = b.agent {
                HStack(spacing: 6) {
                    tab(L("sidebar_tab_navigation"), active: !b.sidebarShowsAgent) { b.sidebarShowsAgent = false }
                    tab(agent.name, active: b.sidebarShowsAgent) { b.sidebarShowsAgent = true }
                }
                .padding([.horizontal, .top], 8)
            }
            if showsAgent && !b.agentProjects.isEmpty {
                PField(placeholder: L("sidebar_agent_search"), text: $search, icon: "magnifyingglass", onSubmit: {
                    if let first = agentMatches.first {
                        b.go(first.url)
                        b.requestListFocus()
                    }
                }, focused: $searchFocused)
                .onExitCommand {
                    if search.isEmpty { b.requestListFocus() } else { search = "" }
                }
                .padding([.horizontal, .top], 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let agent = b.agent, showsAgent {
                        if b.agentProjects.isEmpty {
                            Text(L("sidebar_agent_empty", agent.name))
                                .font(.system(size: 12))
                                .foregroundStyle(PT.muted)
                                .padding(.horizontal, 8)
                        }
                        if !b.agentProjects.isEmpty && agentMatches.isEmpty {
                            Text(L("sidebar_agent_no_match"))
                                .font(.system(size: 12))
                                .foregroundStyle(PT.muted)
                                .padding(.horizontal, 8)
                        }
                        ForEach(agentMatches) { p in
                            let worktrees = b.agentWorktrees[p.id] ?? []
                            let open = b.expandedWorktreeProjects.contains(p.id)
                            SidebarRow(place: p, customizable: .agent(agent), worktreeCount: worktrees.count, worktreesOpen: open)
                            if open {
                                ForEach(worktrees) { w in
                                    SidebarRow(place: b.worktreePlace(w), customizable: .agent(agent), indent: 1, changes: w.changes)
                                }
                            }
                        }
                    } else {
                        header(L("sidebar_favourites"))
                        ForEach(b.favourites) { SidebarRow(place: $0, customizable: .favourites) }
                        header(L("sidebar_locations")).padding(.top, 10)
                        ForEach(b.volumes) { SidebarRow(place: $0) }
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.never)
            PDivider(color: PT.border.opacity(0.5))
            SidebarRow(place: .trash, isTrash: true).padding(8)
        }
        .frame(width: 200)
        .background {
            // Litt lysere når sidepanelet har tastaturet (⇥), som trærne i to-tre-visningen
            ZStack {
                PT.fg.opacity(PT.panelAlpha)
                Color.white.opacity(focused ? 0.08 : 0)
            }
        }
        .animation(.easeOut(duration: 0.12), value: focused)
        .pBorder(focused ? PT.link : PT.border)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { handleKey($0) }
        .onChange(of: b.focusSidebarTick) { focused = true }
        .padding([.leading, .vertical], 10)
    }

    /// Stedene i den rekkefølgen de står, papirkurven nederst.
    private var places: [Place] {
        (showsAgent ? agentPlaces : b.favourites + b.volumes) + [.trash]
    }

    /// Prosjektene og de utfoldede worktreene, i den rekkefølgen de står.
    private var agentPlaces: [Place] {
        agentMatches.flatMap { p in
            [p] + (b.expandedWorktreeProjects.contains(p.id) ? (b.agentWorktrees[p.id] ?? []).map(b.worktreePlace) : [])
        }
    }

    /// Prosjektene til kodeagenten som passer søket (navnet, aliaset eller mappenavnet).
    private var agentMatches: [Place] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return b.agentProjects }
        return b.agentProjects.filter { p in
            p.name.localizedStandardContains(q) || (p.standardName ?? "").localizedStandardContains(q)
        }
    }

    /// ↑ ↓ går til stedet over eller under (mappen åpnes med en gang), ↩ og → går til fillisten.
    private func handleKey(_ p: KeyPress) -> KeyPress.Result {
        let backtab = p.key == KeyEquivalent("\u{19}") || (p.key == .tab && p.modifiers.contains(.shift))
        switch p.key {
        case .tab, KeyEquivalent("\u{19}"):
            b.tab(from: .sidebar, backwards: backtab)
            return .handled
        case .upArrow, .downArrow:
            let list = places
            guard !list.isEmpty else { return .handled }
            let i = list.firstIndex { b.isAt($0) }
            let next = i.map { min(max($0 + (p.key == .upArrow ? -1 : 1), 0), list.count - 1) } ?? (p.key == .upArrow ? list.count - 1 : 0)
            b.go(list[next].url)
            return .handled
        case .return, .rightArrow:
            b.requestListFocus()
            return .handled
        default:
            return .ignored
        }
    }

    /// Fanen for kodeagenten vises bare når en er installert.
    private var showsAgent: Bool { b.sidebarShowsAgent && b.agent != nil }

    /// En av de to fanene øverst i sidepanelet («Navigasjon» og kodeagenten, som «Claude Code»).
    private func tab(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
            .lineLimit(1)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(active ? PT.navActive : PT.link)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(active ? PT.pressedBg : PT.fg)
            .pBorder(active ? PT.pressedBorder : PT.border.opacity(0.6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(PT.topBarText)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
    }
}

private struct SidebarRow: View {
    let place: Place
    /// Papirkurven: slipp flytter til papirkurven, og menyen har bare det som gir mening der.
    var isTrash = false
    /// Raden står under Favoritter eller prosjektene til en kodeagent: menyen kan gi den eget navn og symbol.
    var customizable: Customizable? = nil
    enum Customizable { case favourites, agent(Agent) }
    /// Prosjekter med worktrees får en trekant som folder dem ut under prosjektet.
    var worktreeCount = 0
    var worktreesOpen = false
    /// Innrykk (worktrees står ett nivå inn) og antall endringer som ikke er committet (en prikk når det er noen).
    var indent = 0
    var changes = 0
    @Environment(Browser.self) private var b
    @ViewState private var hover = false
    @ViewState private var dropTarget = false

    var body: some View {
        let active = b.isAt(place)
        HStack(spacing: 8) {
            Image(systemName: place.icon)
                .font(.system(size: 13))
                .foregroundStyle(active ? PT.navActive : PT.link)
                .frame(width: 18)
            Text(place.name)
                .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                .foregroundStyle(PT.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if changes > 0 {
                Circle().fill(PT.orange).frame(width: 6, height: 6).help(Lp("git_changes", changes))
            }
            Spacer(minLength: 0)
            if case .agent(let agent) = customizable { ActivityBadge(path: place.id, agent: agent) }
            if worktreeCount > 0 {
                Button {
                    if worktreesOpen { b.expandedWorktreeProjects.remove(place.id) } else { b.expandedWorktreeProjects.insert(place.id) }
                } label: {
                    HStack(spacing: 2) {
                        Text("\(worktreeCount)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(worktreesOpen ? 90 : 0))
                    }
                    .foregroundStyle(PT.muted)
                    .frame(height: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Lp("worktrees_count", worktreeCount))
            }
            if place.ejectable {
                Button {
                    b.eject(place)
                } label: {
                    Image(systemName: "eject.fill").font(.system(size: 10)).foregroundStyle(PT.muted)
                }
                .buttonStyle(.plain)
                .help(L("eject"))
            }
        }
        .padding(.leading, 8 + CGFloat(indent) * 16)
        .padding(.trailing, 8)
        .frame(height: 28)
        .background(active || dropTarget ? PT.pressedBg : hover ? PT.link.opacity(0.1) : Color.clear)
        .pBorder(active || dropTarget ? PT.pressedBorder : Color.clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            b.go(place.url)
            b.requestListFocus()
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { isTrash ? b.dropToTrash($0) : b.drop($0, into: place.url) }
        .help(place.url.path)
        .contextMenu {
            if isTrash {
                Button(L("menu_empty_trash")) { b.presentEmptyTrash() }
                Divider()
                Button(L("menu_reveal_in_finder")) { NSWorkspace.shared.open(place.url) }
            } else {
                menu
            }
        }
    }

    @ViewBuilder private var menu: some View {
        Button(b.isFavourite(place.url) ? L("menu_remove_favourite") : L("menu_add_favourite")) { b.toggleFavourite(place.url) }
        if let customizable {
            Button(L("menu_customize_favourite")) {
                if case .agent(let agent) = customizable {
                    b.presentCustomizePlace(place, agent: agent)
                } else {
                    b.presentCustomizePlace(place, agent: nil)
                }
            }
        }
        Divider()
        Button(L("menu_open_in_terminal")) { b.openInTerminal(place.url) }
        if b.tabbyApp != nil { Button(L("menu_open_in_tabby")) { b.openInTabby(place.url) } }
        if let agent = b.agent {
            Button(L("menu_open_in_agent", agent.name)) { b.openInAgent(place.url) }
            if agent.canResume, case .agent = customizable {
                Menu(L("sessions_title")) {
                    SessionMenuItems(agent: agent, folder: place.url, sessions: agent.sessions(in: place.url.standardizedFileURL.path))
                }
            }
            if case .agent = customizable {
                Menu(L("instr_button")) {
                    InstructionMenuItems(agent: agent, folder: place.url, files: agent.instructionFiles(in: place.url.standardizedFileURL))
                }
            }
        }
        if b.vscodeApp != nil { Button(L("menu_open_in_vscode")) { b.openInVSCode(place.url) } }
        if b.t3App != nil { Button(L("menu_open_in_t3")) { b.openInT3(place.url) } }
        Button(L("menu_reveal_in_finder")) { NSWorkspace.shared.open(place.url) }
        Button(L("menu_copy_path")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(place.url.path, forType: .string)
        }
    }
}

// MARK: - Statuslinje

/// Grenen, commits foran og bak, og hvor mange filer som er endret, når mappen ligger i et git-repo.
private struct GitSummary: View {
    let git: GitState
    @Environment(Browser.self) private var b

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
            Text(git.host + ":")
            Text(git.branch).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .leading).fixedSize()
            if let a = git.ahead, a > 0 { Text("↑\(a)").monospacedDigit() }
            if let n = git.behind, n > 0 { Text("↓\(n)").monospacedDigit() }
            Text("·")
            Text(git.count == 0 ? L("git_clean") : Lp("git_changes", git.count))
                .foregroundStyle(git.count == 0 ? PT.muted : PT.orange)
            if let op = git.operation {
                Text("·")
                Text(op.label).foregroundStyle(PT.red)
            }
            if b.gitPulling {
                Spinner(size: 10)
                Text(L("git_pulling"))
            } else if git.canPull {
                Button { b.pullGit() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle").font(.system(size: 10, weight: .semibold))
                        Text(L("git_pull_button", git.behind ?? 0))
                    }
                    .foregroundStyle(PT.link)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .pBorder(PT.link.opacity(0.6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("git_pull_help", git.behind ?? 0))
            }
        }
        .help(L("git_summary_help", (git.root as NSString).abbreviatingWithTildeInPath))
        .padding(.trailing, 8)
    }
}

private struct StatusBar: View {
    @Environment(Browser.self) private var b

    var body: some View {
        VStack(spacing: 0) {
            PDivider()
            HStack(spacing: 6) {
                Text(b.dualTree ? L("dual_status") : summary)
                Spacer()
                if let git = b.git, !b.dualTree { GitSummary(git: git) }
                if b.showHidden {
                    Image(systemName: "eye").font(.system(size: 10))
                    Text(L("status_hidden_shown"))
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(PT.muted)
            .padding(.horizontal, 14)
            .frame(height: 26)
        }
        .background(PT.topBar.ignoresSafeArea(edges: .bottom))
    }

    private var summary: String {
        let n = b.visible.count
        var parts: [String] = []
        if b.selection.isEmpty {
            parts.append(Lp("status_items", n))
        } else {
            parts.append(L("status_selected", b.selection.count, n))
            if let size = b.selectionSize {
                parts.append(formatBytes(size))
            } else if b.selectionSizing {
                parts.append(L("status_size_calculating"))
            }
        }
        let hiddenCount = b.showHidden ? 0 : b.items.filter(\.isHidden).count
        if hiddenCount > 0 && b.filter.isEmpty { parts.append(Lp("status_hidden", hiddenCount)) }
        if b.isSearching { return parts.joined(separator: "  ·  ") }
        if let free = b.freeSpace { parts.append(L("status_free", formatBytes(free))) }
        return parts.joined(separator: "  ·  ")
    }
}
