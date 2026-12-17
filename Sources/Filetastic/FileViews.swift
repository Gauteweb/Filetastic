import AppKit
import SwiftUI

/// Panelet med filene (liste eller symboler). Tar imot tastatur, utklippstavle og filer som slippes.
struct ContentArea: View {
    @Environment(Browser.self) private var b
    @FocusState private var focused: Bool
    @ViewState private var dropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            if !b.filterText.isEmpty {
                SearchScopeBar()
                PDivider(color: PT.border.opacity(0.5))
            } else if b.agent != nil || b.vscodeApp != nil,
                      AgentFolders.shared.isProject(b.url.standardizedFileURL.path) {
                ProjectBar()
                PDivider(color: PT.border.opacity(0.5))
            }
            ZStack {
                if let error = b.loadError, !b.isSearching {
                    ErrorView(error: error)
                } else {
                    if b.viewMode == .list { FileListView() } else { FileGridView() }
                    if b.visible.isEmpty && !(b.isSearching ? b.searchRunning : b.loading) {
                        Text(emptyText)
                            .font(.system(size: PF.body))
                            .foregroundStyle(PT.muted)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PT.fg.opacity(PT.panelAlpha))
        .pBorder(dropTarget ? PT.link : PT.border, dropTarget ? 2 : 1)
        .padding(10)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { handleKey($0) }
        .onCommand(#selector(NSText.copy(_:))) { b.copyToPasteboard(b.selectedItems) }
        .onCommand(#selector(NSText.paste(_:))) { b.paste(move: false) }
        .onCommand(#selector(NSResponder.selectAll(_:))) { b.selectAll() }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { b.drop($0, into: b.url) }
        .onChange(of: b.focusListTick) { focused = true }
        .onAppear { focused = true }
        .contextMenu { FolderMenu() }
    }

    private var emptyText: String {
        if b.isSearching { return L("empty_search", b.filterText) }
        if !b.filter.isEmpty { return L("empty_filter", b.filter) }
        let hidden = b.items.filter(\.isHidden).count
        if !b.showHidden && hidden > 0 { return Lp("empty_only_hidden", hidden) }
        return L("empty_folder")
    }

    private func handleKey(_ p: KeyPress) -> KeyPress.Result {
        let cmd = p.modifiers.contains(.command)
        let shift = p.modifiers.contains(.shift)
        let grid = b.viewMode == .grid
        switch p.key {
        case .tab, KeyEquivalent("\u{19}"):
            b.tab(from: .list, backwards: p.key != .tab || shift)
            return .handled
        case .upArrow:
            if cmd { b.goUp() } else { b.moveSelection(grid ? -b.gridColumns : -1, extend: shift) }
            return .handled
        case .downArrow:
            if cmd { b.openSelection() } else { b.moveSelection(grid ? b.gridColumns : 1, extend: shift) }
            return .handled
        case .leftArrow where grid:
            b.moveSelection(-1, extend: shift)
            return .handled
        case .rightArrow where grid:
            b.moveSelection(1, extend: shift)
            return .handled
        case .home:
            b.selectEdge(last: false)
            return .handled
        case .end:
            b.selectEdge(last: true)
            return .handled
        case .return where !cmd:
            // ↩ åpner: går inn i mappen eller åpner filen. ⌘↩ endrer navn (menykommandoen).
            b.openSelection()
            return .handled
        case .space:
            b.toggleQuickLook()
            return .handled
        case .escape:
            if !b.filter.isEmpty { b.filter = "" } else { b.clearSelection() }
            return .handled
        case "r" where cmd && b.isSearching:
            // ⌘R: vis filen i mappen den ligger i, som i Finder
            if let item = b.selectedItems.first { b.showInEnclosingFolder(item) }
            return .handled
        case .deleteForward where !cmd && !p.modifiers.contains(.option) && !p.modifiers.contains(.control):
            // ⌦ flytter til papirkurven, ⇧⌦ sletter permanent (etter bekreftelse)
            let items = b.selectedItems
            if shift { b.presentDeletePermanently(items) } else { b.trash(items) }
            return .handled
        default:
            break
        }
        if cmd || p.modifiers.contains(.control) || p.modifiers.contains(.option) { return .ignored }
        let chars = p.characters
        if !chars.isEmpty, chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            b.typeSelect(chars)
            return .handled
        }
        return .ignored
    }
}

/// Linjen over fillisten når det står noe i filteret: hvor søket leter, og hvor mange treff det har gitt.
private struct SearchScopeBar: View {
    @Environment(Browser.self) private var b

    var body: some View {
        HStack(spacing: 4) {
            Text(L("search_in"))
                .foregroundStyle(PT.muted)
                .padding(.trailing, 4)
            scopeButton(.folder, L("search_scope_folder", FileManager.default.displayName(atPath: b.url.path)))
            scopeButton(.subfolders, L("search_scope_subfolders"))
            scopeButton(.computer, L("search_scope_computer"))
            Spacer(minLength: 8)
            if b.isSearching {
                if b.searchRunning { Spinner(size: 12) }
                Text(countText)
                    .foregroundStyle(PT.muted)
                    .lineLimit(1)
            }
        }
        .font(.system(size: PF.small))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(PT.topBar.opacity(0.35))
    }

    private var countText: String {
        let shown = b.visible.count
        if b.searchTotal > shown { return L("search_count_capped", shown, b.searchTotal) }
        if b.searchRunning && shown == 0 { return L("search_running") }
        return Lp("search_count", shown)
    }

    private func scopeButton(_ scope: SearchScope, _ title: String) -> some View {
        let active = b.searchScope == scope
        return Button {
            b.searchScope = scope
        } label: {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: PF.small, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? PT.navActive : PT.link)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(active ? PT.pressedBg : Color.clear)
                .pBorder(active ? PT.pressedBorder : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Linjen over fillisten i en prosjektmappe for kodeagenten (ikke undermappene): knapper som åpner mappen
/// i kodeagenten (Claude Code, Codex, Mistral Vibe eller Gemini CLI, valgt i Innstillinger), Visual Studio Code og T3 Code. Hver knapp vises bare når programmet er installert.
private struct ProjectBar: View {
    @Environment(Browser.self) private var b

    /// Lyseblå, med mørk tekst så den er lett å lese.
    private static let vscodeBlue = Color(.sRGB, red: 0x8C / 255, green: 0xCB / 255, blue: 0xF7 / 255)
    private static let vscodeText = Color(.sRGB, red: 0x0B / 255, green: 0x25 / 255, blue: 0x40 / 255)
    /// Mørkegrå med lysegrå kant.
    private static let t3Gray = Color(white: 0.17)
    private static let t3Border = Color(white: 0.72)

    var body: some View {
        HStack(spacing: 8) {
            if let agent = b.agent {
                HStack(spacing: 1) {
                    ProjectButton(text: L("menu_open_in_agent", agent.name) + "  ⌥⌘K", icon: agent.icon,
                                  background: Color(nsColor: agent.color), foreground: .white) {
                        b.openInAgent(b.url)
                    }
                    if agent.canResume { SessionsButton(agent: agent) }
                }
                InstructionsButton(agent: agent)
            }
            if b.vscodeApp != nil {
                ProjectButton(text: L("menu_open_in_vscode"), icon: "chevron.left.forwardslash.chevron.right",
                              background: Self.vscodeBlue, foreground: Self.vscodeText) {
                    b.openInVSCode(b.url)
                }
            }
            if b.t3App != nil {
                ProjectButton(text: L("menu_open_in_t3"), icon: "bubble.left.and.bubble.right.fill",
                              background: Self.t3Gray, foreground: .white, border: Self.t3Border) {
                    b.openInT3(b.url)
                }
            }
            Spacer(minLength: 8)
            if let agent = b.agent, let e = AgentActivity.shared.entry(for: b.url.standardizedFileURL.path) {
                HStack(spacing: 5) {
                    ActivityBadge(path: b.url.standardizedFileURL.path, agent: agent)
                    Text(ActivityBadge.text(e, agent)).lineLimit(1)
                }
                .font(.system(size: PF.small))
                .foregroundStyle(PT.muted)
                .padding(.trailing, 6)
            }
            WorktreeInfo()
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(PT.topBar.opacity(0.35))
    }
}

/// ▾ ved siden av agentknappen: de siste øktene i prosjektet, som kan fortsettes. Leses når mappen åpnes og
/// når man går tilbake til appen.
private struct SessionsButton: View {
    let agent: Agent
    @Environment(Browser.self) private var b
    @ViewState private var sessions: [AgentSession] = []
    @ViewState private var hover = false

    var body: some View {
        Menu {
            Section(L("sessions_title")) {
                SessionMenuItems(agent: agent, folder: b.url, sessions: sessions)
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.white)
        .frame(width: 24, height: 24)
        .background(Color(nsColor: agent.color).opacity(hover ? 0.85 : 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(L("sessions_help"))
        .task(id: "\(agent.rawValue)|\(b.url.path)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        let folder = b.url.standardizedFileURL.path
        let list = await Task.detached(priority: .utility) { agent.sessions(in: folder) }.value
        if list != sessions { sessions = list }
    }
}

/// «Instrukser ▾»: filene som styrer agenten i prosjektet (se Instructions.swift).
private struct InstructionsButton: View {
    /// Grønn som er lysere enn det grønne temaet, men mørk nok til hvit tekst (kontrast omtrent 5:1).
    private static let green = Color(.sRGB, red: 0x2E / 255, green: 0x7D / 255, blue: 0x5B / 255)
    let agent: Agent
    @Environment(Browser.self) private var b
    @ViewState private var files: [InstructionFile] = []
    @ViewState private var hover = false

    var body: some View {
        Menu {
            InstructionMenuItems(agent: agent, folder: b.url, files: files)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").font(.system(size: 12, weight: .semibold))
                Text(L("instr_button")).font(.system(size: PF.small, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Self.green.opacity(hover ? 0.85 : 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help(L("instr_help", agent.name))
        .task(id: "\(agent.rawValue)|\(b.url.path)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        let folder = b.url.standardizedFileURL
        let list = await Task.detached(priority: .utility) { agent.instructionFiles(in: folder) }.value
        if list != files { files = list }
    }
}

/// Høyre side av knapperaden: i en worktree hvilket prosjekt og hvilken gren den hører til, med lenke tilbake;
/// i et prosjekt med worktrees en meny med dem.
private struct WorktreeInfo: View {
    @Environment(Browser.self) private var b

    var body: some View {
        let here = b.url.standardizedFileURL.path
        if let info = b.worktreeInfo(for: b.url) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                Text(L("worktree_of", info.worktree.branch)).lineLimit(1).foregroundStyle(PT.muted)
                Button { b.go(info.project.url) } label: {
                    Text("← " + info.project.name).foregroundStyle(PT.link).lineLimit(1)
                }
                .buttonStyle(.plain)
                .help(L("worktree_main_help", info.project.url.path))
            }
            .font(.system(size: PF.small))
            .foregroundStyle(PT.muted)
        } else if let list = b.agentWorktrees[here], !list.isEmpty {
            Menu {
                ForEach(list) { w in
                    Button(w.changes > 0 ? "\(w.branch)  ·  \(Lp("git_changes", w.changes))" : w.branch) { b.go(w.url) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                    Text(Lp("worktrees_count", list.count)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: PF.small))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(PT.link)
            .fixedSize()
        }
    }
}

private struct ProjectButton: View {
    let text: String
    let icon: String
    let background: Color
    let foreground: Color
    var border: Color? = nil
    let action: () -> Void
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(text).font(.system(size: PF.small, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(background.opacity(hover ? 0.85 : 1))
            .overlay { if let border { Rectangle().strokeBorder(border, lineWidth: 0.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(text)
    }
}

/// Mappen kunne ikke leses (mangler tilgang, finnes ikke …).
private struct ErrorView: View {
    let error: LoadError
    @Environment(Browser.self) private var b

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: error.permission ? "lock.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(PT.orange)
                Text(error.message)
                    .font(.system(size: PF.body))
                    .foregroundStyle(PT.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if error.permission {
                Text(L("error_no_access_hint"))
                    .font(.system(size: PF.small))
                    .foregroundStyle(PT.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                PButton(text: L("retry"), icon: "arrow.clockwise") { b.reload() }
                if b.canGoUp { PButton(text: L("up"), icon: "arrow.up") { b.goUp() } }
                if error.permission {
                    PButton(text: L("open_privacy_settings"), icon: "gearshape") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
        .panel(border: PT.red)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Listevisning

private enum Col {
    static let modified: CGFloat = 170
    static let size: CGFloat = 80
    static let kind: CGFloat = 150
    static let location: CGFloat = 220
}

private struct FileListView: View {
    @Environment(Browser.self) private var b

    var body: some View {
        VStack(spacing: 0) {
            header
            PDivider(color: PT.border.opacity(0.5))
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(b.visible) { item in
                                FileRow(item: item, selected: b.selection.contains(item.path))
                                    .id(item.path)
                            }
                        }
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                        .background(Color.clear.contentShape(Rectangle()).onTapGesture { b.clearSelection() })
                    }
                    .onChange(of: b.scrollTick) {
                        if let t = b.scrollTarget { proxy.scrollTo(t) }
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            headerCell(L("col_name"), .name).frame(maxWidth: .infinity, alignment: .leading)
            headerCell(L("col_modified"), .modified).frame(width: Col.modified, alignment: .leading)
            headerCell(L("col_size"), .size).frame(width: Col.size, alignment: .trailing)
            headerCell(L("col_kind"), .kind).frame(width: Col.kind, alignment: .leading).padding(.leading, 14)
            if b.isSearching {
                Text(L("col_location"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PT.muted)
                    .frame(width: Col.location, alignment: .leading)
                    .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(PT.topBar.opacity(0.6))
    }

    private func headerCell(_ title: String, _ key: SortKey) -> some View {
        let active = b.sortKey == key
        return Button {
            b.setSort(key)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if active {
                    Image(systemName: b.ascending ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                }
            }
            .font(.system(size: 12, weight: active ? .bold : .medium))
            .foregroundStyle(active ? PT.topBarText : PT.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("sort_by", title.lowercased()))
    }
}

private struct FileRow: View {
    let item: FileItem
    let selected: Bool
    @Environment(Browser.self) private var b
    @ViewState private var hover = false
    @ViewState private var dropTarget = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                FileIcon(item: item, size: PF.listIcon)
                Text(item.name)
                    .foregroundStyle(PT.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isSymlink {
                    Image(systemName: "arrow.turn.up.right").font(.system(size: 9, weight: .bold)).foregroundStyle(PT.muted)
                }
                GitBadge(item: item, state: b.git)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatDate(item.modified))
                .lineLimit(1)
                .frame(width: Col.modified, alignment: .leading)
            Text(formatSize(item))
                .lineLimit(1)
                .monospacedDigit()
                .frame(width: Col.size, alignment: .trailing)
            Text(item.kind)
                .lineLimit(1)
                .frame(width: Col.kind, alignment: .leading)
                .padding(.leading, 14)
            if b.isSearching {
                Text(location)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(width: Col.location, alignment: .leading)
                    .padding(.leading, 14)
                    .help(item.url.deletingLastPathComponent().path)
            }
        }
        .font(.system(size: PF.list))
        .foregroundStyle(PT.muted)
        .padding(.horizontal, 8)
        .frame(height: PF.rowHeight)
        .background(background)
        .pBorder(selected || dropTarget ? PT.pressedBorder : Color.clear)
        .opacity(dimming(item, b.git))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { b.click(item) }
        .onDrag { b.dragProvider(item) }
        .if(item.isFolder) { $0.onDrop(of: [.fileURL], isTargeted: $dropTarget) { b.drop($0, into: item.url) } }
        .contextMenu { ItemMenu(item: item) }
    }

    /// Mappen filen ligger i, med ~ for hjemmemappen.
    private var location: String {
        (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private var background: Color {
        if selected || dropTarget { return PT.pressedBg }
        if hover { return PT.link.opacity(0.08) }
        return .clear
    }
}

// MARK: - Symbolvisning

private struct FileGridView: View {
    @Environment(Browser.self) private var b
    private let spacing: CGFloat = 6
    private let pad: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: PF.gridCell, maximum: PF.gridCell), spacing: spacing)], spacing: spacing) {
                        ForEach(b.visible) { item in
                            GridCell(item: item, selected: b.selection.contains(item.path))
                                .id(item.path)
                        }
                    }
                    .padding(pad)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                    .background(Color.clear.contentShape(Rectangle()).onTapGesture { b.clearSelection() })
                }
                .onChange(of: b.scrollTick) {
                    if let t = b.scrollTarget { proxy.scrollTo(t) }
                }
            }
            .onChange(of: geo.size.width, initial: true) { updateColumns(geo.size.width) }
            .onChange(of: PF.gridCell) { updateColumns(geo.size.width) }
        }
    }

    private func updateColumns(_ width: CGFloat) {
        b.gridColumns = max(1, Int((width - 2 * pad + spacing) / (PF.gridCell + spacing)))
    }
}

private struct GridCell: View {
    let item: FileItem
    let selected: Bool
    @Environment(Browser.self) private var b
    @ViewState private var hover = false
    @ViewState private var dropTarget = false

    var body: some View {
        VStack(spacing: 4) {
            FileIcon(item: item, size: PF.gridIcon, thumbnail: true)
                .frame(width: PF.gridIcon + 8, height: PF.gridIcon + 8)
                .background(selected || dropTarget ? PT.pressedBg : Color.clear)
                .pBorder(selected || dropTarget ? PT.pressedBorder : Color.clear)
                .overlay(alignment: .bottomTrailing) { GitBadge(item: item, state: b.git).padding(3) }
            Text(item.name)
                .font(.system(size: PF.listSmall, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? PT.fg : PT.text)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(selected ? PT.link : Color.clear)
        }
        .padding(4)
        .frame(width: PF.gridCell, height: PF.gridCell + 12, alignment: .top)
        .background(hover && !selected ? PT.link.opacity(0.08) : Color.clear)
        .opacity(dimming(item, b.git))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { b.click(item) }
        .onDrag { b.dragProvider(item) }
        .if(item.isFolder) { $0.onDrop(of: [.fileURL], isTargeted: $dropTarget) { b.drop($0, into: item.url) } }
        .contextMenu { ItemMenu(item: item) }
        .help(item.name)
    }
}

/// Hvor synlig en fil er: ignorert av git er mest dempet, skjult litt mindre, ellers helt synlig.
func dimming(_ item: FileItem, _ git: GitState?) -> Double {
    if git?.isIgnored(item.path) == true { return 0.4 }
    return item.isHidden ? 0.6 : 1
}

/// Ikonet til en fil, eller et miniatyrbilde når [thumbnail] er sann og macOS kan lage et.
struct FileIcon: View {
    let item: FileItem
    let size: CGFloat
    var thumbnail = false
    @ViewState private var thumb: NSImage?

    var body: some View {
        // Leser listen og agenten så ikonet tegnes på nytt når en mappe blir (eller slutter å være) et prosjekt,
        // eller når en annen agent (med en annen farge) velges
        let _ = item.isFolder && AgentFolders.shared.paths.isEmpty && AgentFolders.shared.agent == nil
        Image(nsImage: thumb ?? IconCache.icon(item.path, folder: item.isFolder))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .task(id: "\(item.path)|\(size)|\(thumbnail)") {
                thumb = nil
                guard thumbnail, !item.isFolder, !item.isPackage else { return }
                thumb = await Thumbs.get(item, size: size)
            }
    }
}

// MARK: - Menyer

/// Høyreklikk på en fil. Handlingene gjelder hele utvalget når filen er med i det.
private struct ItemMenu: View {
    let item: FileItem
    @Environment(Browser.self) private var b

    var body: some View {
        let targets = b.targets(for: item)
        Button(L("menu_open")) { b.open(targets) }
        if !item.isFolder {
            Button(L("menu_open_with")) { b.ui.present(OpenWithDialog(items: targets)) }
        }
        Button(L("menu_quick_look")) {
            if !b.selection.contains(item.path) { b.selectOnly(item.path) }
            b.toggleQuickLook()
        }
        if b.isSearching {
            Button(L("menu_show_in_folder") + " (⌘R)") { b.showInEnclosingFolder(item) }
        }
        Divider()
        Button(L("menu_get_info")) { b.presentInfo(item) }
        Button(L("menu_rename")) { b.presentRename(item) }
        Button(L("menu_duplicate")) { b.duplicate(targets) }
        Divider()
        Button(L("menu_copy")) { b.copyToPasteboard(targets) }
        Button(L("menu_copy_path")) { b.copyPaths(targets) }
        Divider()
        Button(L("menu_reveal_in_finder")) { b.revealInFinder(targets) }
        if item.isFolder {
            Button(L("menu_open_in_terminal")) { b.openInTerminal(item.url) }
            if b.tabbyApp != nil { Button(L("menu_open_in_tabby")) { b.openInTabby(item.url) } }
            if let agent = b.agent { Button(L("menu_open_in_agent", agent.name)) { b.openInAgent(item.url) } }
            if b.vscodeApp != nil { Button(L("menu_open_in_vscode")) { b.openInVSCode(item.url) } }
            if b.t3App != nil { Button(L("menu_open_in_t3")) { b.openInT3(item.url) } }
            Button(b.isFavourite(item.url) ? L("menu_remove_favourite") : L("menu_add_favourite")) { b.toggleFavourite(item.url) }
        }
        Divider()
        Button(L("menu_trash")) { b.trash(targets) }
    }
}

/// Høyreklikk på tomt område i mappen.
private struct FolderMenu: View {
    @Environment(Browser.self) private var b

    var body: some View {
        if b.url.path == Place.trash.id {
            Button(L("menu_empty_trash")) { b.presentEmptyTrash() }
        } else {
            Button(L("menu_new_folder")) { b.presentNewFolder() }
            Button(L("menu_paste")) { b.paste(move: false) }
        }
        Divider()
        Button(b.showHidden ? L("hidden_hide") : L("hidden_show")) { b.showHidden.toggle() }
        Menu(L("menu_sort_by")) {
            ForEach([SortKey.name, .modified, .size, .kind], id: \.self) { k in
                Button {
                    b.setSort(k)
                } label: {
                    if b.sortKey == k { Label(sortLabel(k), systemImage: "checkmark") } else { Text(sortLabel(k)) }
                }
            }
            Divider()
            Button {
                b.foldersFirst.toggle()
            } label: {
                if b.foldersFirst { Label(L("menu_folders_first"), systemImage: "checkmark") } else { Text(L("menu_folders_first")) }
            }
        }
        if let git = b.git, git.canPull, !b.gitPulling {
            Divider()
            Button(L("git_pull_button", git.behind ?? 0)) { b.pullGit() }
        }
        Divider()
        Button(L("menu_copy_path")) { b.copyPaths([]) }
        Button(L("menu_open_in_terminal")) { b.openInTerminal(b.url) }
        if b.tabbyApp != nil { Button(L("menu_open_in_tabby")) { b.openInTabby(b.url) } }
        if let agent = b.agent { Button(L("menu_open_in_agent", agent.name)) { b.openInAgent(b.url) } }
        if b.vscodeApp != nil { Button(L("menu_open_in_vscode")) { b.openInVSCode(b.url) } }
        if b.t3App != nil { Button(L("menu_open_in_t3")) { b.openInT3(b.url) } }
        Button(L("menu_reveal_in_finder")) { b.revealInFinder([]) }
        Divider()
        Button(b.isFavourite(b.url) ? L("menu_remove_favourite") : L("menu_add_favourite")) { b.toggleFavourite(b.url) }
    }

    private func sortLabel(_ k: SortKey) -> String {
        switch k {
        case .name: return L("col_name")
        case .modified: return L("col_modified")
        case .size: return L("col_size")
        case .kind: return L("col_kind")
        }
    }
}
