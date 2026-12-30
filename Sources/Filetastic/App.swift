import AppKit
import Quartz
import SwiftUI

/// Programobjektet. Det ligger alltid i responder-kjeden, så det styrer Quick Look-panelet (mellomrom).
/// Navnet står som NSPrincipalClass i Info.plist.
@objc(FiletasticApplication)
final class FiletasticApplication: NSApplication, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { Browser.active?.previewURLs.count ?? 0 }
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            let urls = Browser.active?.previewURLs ?? []
            return urls.indices.contains(index) ? urls[index] as NSURL : nil
        }
    }

    /// Piltastene i Quick Look-panelet blar i fillisten, som i Finder.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        return MainActor.assumeIsolated {
            guard let b = Browser.active else { return false }
            let grid = b.viewMode == .grid
            switch Int(event.keyCode) {
            case 126: b.moveSelection(grid ? -b.gridColumns : -1, extend: false)
            case 125: b.moveSelection(grid ? b.gridColumns : 1, extend: false)
            case 123 where grid: b.moveSelection(-1, extend: false)
            case 124 where grid: b.moveSelection(1, extend: false)
            default: return false
            }
            panel.reloadData()
            return true
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct FiletasticApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup(L("app_name"), id: "main") {
            WindowRoot()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .commands { AppCommands() }
    }
}

/// Dialoger og korte meldinger nederst i vinduet.
@MainActor @Observable
final class UIState {
    /// Vinduet dialogene hører til (fokus går tilbake til fillisten når den siste lukkes).
    @ObservationIgnored weak var browser: Browser?

    struct Dialog: Identifiable {
        let id = UUID()
        let content: AnyView
    }

    private(set) var dialogs: [Dialog] = []
    private(set) var toastMessage: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func present<V: View>(_ view: V) { dialogs.append(Dialog(content: AnyView(view))) }

    func dismissDialog() {
        guard !dialogs.isEmpty else { return }
        dialogs.removeLast()
        if dialogs.isEmpty { browser?.requestListFocus() }
    }

    func toast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { toastMessage = nil }
        }
    }
}

/// Et tekstfelt har fokus (adresselinjen, filteret eller en dialog). Da skal ⌘⌫, ⌘↑ osv. virke på teksten.
@MainActor
private var editingText: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

/// Kjører en menykommando på vinduet som har fokus, men ikke mens en dialog er åpen. I visningen med to trær
/// virker bare kommandoene merket [dual] (de andre gjelder fillisten, som da er skjult).
@MainActor
private func run(dual: Bool = false, _ action: (Browser) -> Void) {
    guard let b = Browser.active, b.ui.dialogs.isEmpty else { return }
    if b.dualTree && !dual { return }
    action(b)
}

/// Kjører en kommando for de to trærne, bare når de vises og ingen dialog er åpen.
@MainActor
private func runDual(_ action: (DualTree) -> Void) {
    run(dual: true) { b in if b.dualTree { action(b.dual) } }
}

@MainActor
private func openCommand(_ b: Browser) {
    if b.dualTree { b.dual.active.openSelection() } else { b.openSelection() }
}

/// Menylinjen: Arkiv, Rediger, Vis og Gå, med de samme hurtigtastene som i Finder.
struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("menu_new_window")) {
                Browser.pendingStart = Browser.active?.url
                openWindow(id: "main")
            }
            .keyboardShortcut("n")
            Button(L("menu_new_folder")) { run { $0.presentNewFolder() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(L("menu_open")) {
                if let t = editingText { t.moveToEndOfDocument(nil) } else { run(dual: true) { openCommand($0) } }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            Button(L("menu_open")) { run(dual: true) { openCommand($0) } }
                .keyboardShortcut("o")
            Button(L("menu_quick_look")) { run { $0.toggleQuickLook() } }
                .keyboardShortcut("y")
            Divider()
            Button(L("menu_get_info")) { run(dual: true) { b in b.commandItems.first.map { b.presentInfo($0) } } }
                .keyboardShortcut("i")
            Button(L("menu_rename")) {
                run(dual: true) { b in
                    let items = b.commandItems
                    if items.count == 1 { b.presentRename(items[0]) } else { NSSound.beep() }
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            Button(L("menu_duplicate")) { run(dual: true) { $0.duplicate($0.commandItems) } }
                .keyboardShortcut("d")
            Divider()
            Button(L("menu_reveal_in_finder")) { run(dual: true) { $0.revealInFinder($0.commandItems) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button(L("menu_open_in_terminal")) { run { $0.openInTerminal($0.url) } }
                .keyboardShortcut("t", modifiers: [.command, .option])
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.tabby") != nil {
                Button(L("menu_open_in_tabby")) { run { $0.openInTabby($0.url) } }
            }
            if let agent = AgentSettings.shared.active {
                Button(L("menu_open_in_agent", agent.name)) { run(dual: true) { $0.openAgentHere() } }
                    .keyboardShortcut("k", modifiers: [.command, .option])
            }
            Divider()
            Button(L("menu_trash")) {
                if let t = editingText { t.deleteToBeginningOfLine(nil) } else { run(dual: true) { $0.trash($0.commandItems) } }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            Button(L("menu_empty_trash")) { run { $0.presentEmptyTrash() } }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L("menu_copy_path")) { run(dual: true) { $0.copyPaths($0.commandItems) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button(L("menu_move_here")) {
                if editingText == nil { run { $0.paste(move: true) } }
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .toolbar) {
            Button(L("menu_as_list")) { run(dual: true) { $0.viewMode = .list; $0.dualTree = false } }
                .keyboardShortcut("1")
            Button(L("menu_as_icons")) { run(dual: true) { $0.viewMode = .grid; $0.dualTree = false } }
                .keyboardShortcut("2")
            Button(L("menu_dual")) { run(dual: true) { $0.dualTree.toggle() } }
                .keyboardShortcut("3")
            Menu(L("menu_dual_commands")) {
                Button(L("dual_copy_to_other") + "  F5") { runDual { $0.send(from: $0.active, move: false) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button(L("dual_move_to_other") + "  F6") { runDual { $0.send(from: $0.active, move: true) } }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button(L("dual_show_left")) { runDual { $0.showSelection(inLeft: true) } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button(L("dual_show_right")) { runDual { $0.showSelection(inLeft: false) } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button(L("dual_swap")) { runDual { $0.swapSides() } }
                    .keyboardShortcut("u", modifiers: [.command, .option])
                Button(L("dual_switch_side")) { runDual { $0.switchSide() } }
            }
            Divider()
            Button(L("menu_toggle_hidden")) { run(dual: true) { $0.showHidden.toggle() } }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button(L("menu_folders_first")) { run { $0.foldersFirst.toggle() } }
            Button(L("menu_toggle_sidebar")) { run { $0.showSidebar.toggle() } }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button(L("menu_toggle_monitor")) { run { $0.showMonitor.toggle() } }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
            Button(L("menu_filter")) { run { $0.focusFilter() } }
                .keyboardShortcut("f")
            Divider()
        }
        CommandMenu(L("menu_go")) {
            Button(L("back")) { run { $0.goBack() } }
                .keyboardShortcut("[")
            Button(L("forward")) { run { $0.goForward() } }
                .keyboardShortcut("]")
            Button(L("up")) {
                if let t = editingText {
                    t.moveToBeginningOfDocument(nil)
                } else {
                    run(dual: true) { b in if b.dualTree { b.dual.active.goUp() } else { b.goUp() } }
                }
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            Divider()
            ForEach(Array(Place.builtIn.prefix(5).enumerated()), id: \.offset) { i, p in
                Button(p.name) { run(dual: true) { b in if b.dualTree { b.dual.active.setRoot(p.url) } else { b.go(p.url) } } }
                    .keyboardShortcut(KeyEquivalent(["h", "d", "o", "l", "a"][i]), modifiers: i == 3 ? [.command, .option] : [.command, .shift])
            }
            Divider()
            Button(L("menu_go_to_address")) { run { $0.focusAddress() } }
                .keyboardShortcut("l")
            Button(L("menu_refresh")) {
                run(dual: true) { b in
                    if b.dualTree { b.dual.left.reload(); b.dual.right.reload() } else { b.reload() }
                }
            }
                .keyboardShortcut("r")
        }
        CommandGroup(replacing: .help) {
            Button(L("menu_shortcuts")) { run(dual: true) { $0.ui.present(ShortcutsDialog()) } }
                .keyboardShortcut("/", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .appInfo) {
            Button(L("menu_about")) { Browser.active?.ui.present(AboutDialog()) }
        }
        CommandGroup(replacing: .appSettings) {
            Button(L("menu_settings")) { run(dual: true) { $0.ui.present(SettingsDialog()) } }
                .keyboardShortcut(",")
        }
    }
}

/// Ett vindu med sin egen filutforsker (mappe, historikk, utvalg og dialoger).
struct WindowRoot: View {
    @ViewState private var browser: Browser?

    var body: some View {
        if let browser {
            RootView()
                .environment(browser)
        } else {
            AppBackground()
                .onAppear {
                    browser = Browser(start: Browser.pendingStart)
                    Browser.pendingStart = nil
                }
        }
    }
}

struct RootView: View {
    @Environment(Browser.self) private var b
    private var ui: UIState { b.ui }

    var body: some View {
        ZStack {
            AppBackground()
            MainView()
            dialogs
            toast
        }
        // AI Monitor-panelet trenger plass ved siden av fillisten; et smalere vindu gjøres bredere
        .frame(minWidth: b.showMonitor && !b.dualTree ? 760 + MonitorPanel.width : 680, minHeight: 400)
        .preferredColorScheme(PT.c.light ? .light : .dark)
        .tint(PT.link)
        .navigationTitle(title)
        .background(WindowConfigurator(browser: b))
    }

    private var title: String {
        if b.dualTree { return L("dual_title") }
        return b.url.lastPathComponent.isEmpty ? "/" : b.url.lastPathComponent
    }

    @ViewBuilder
    private var dialogs: some View {
        ForEach(ui.dialogs) { d in
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { ui.dismissDialog() }
                    d.content
                        // Innholdet kan bli så høyt som vinduet tillater: høyden minus tittel, knapper og marger
                        .environment(\.dialogContentHeight, max(300, geo.size.height - 210))
                        .padding(24)
                        .shadow(color: .black.opacity(0.35), radius: 16)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .transition(.opacity)
        }
        if !ui.dialogs.isEmpty {
            Button("") { ui.dismissDialog() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let message = ui.toastMessage {
            VStack {
                Spacer()
                Text(message)
                    .font(.system(size: PF.body))
                    .foregroundStyle(PT.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(PT.fg)
                    .pBorder(PT.border)
                    .shadow(color: .black.opacity(0.3), radius: 8)
                    .padding(.bottom, 48)
                    .padding(.horizontal, 24)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: ui.toastMessage)
        }
    }
}

/// Bakgrunnsbildet med temaets slør over (samme bilde som i FediMactastic).
struct AppBackground: View {
    private static let image: NSImage? = {
        if let url = Bundle.main.url(forResource: "bakgrunn", withExtension: "jpg") {
            return NSImage(contentsOf: url)
        }
        // Ved «swift run» fra kildekoden
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Support/bakgrunn.jpg")
        return NSImage(contentsOf: dev)
    }()

    var body: some View {
        ZStack {
            PT.bg
            if ThemeManager.shared.showBackgroundImage, let img = Self.image {
                GeometryReader { geo in
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                PT.overlay
            }
        }
        .ignoresSafeArea()
    }
}

/// Gir vinduet fargen til temaet før innholdet er tegnet, og følger med på hvilket vindu som har fokus.
private struct WindowConfigurator: NSViewRepresentable {
    let browser: Browser

    final class Coordinator {
        weak var browser: Browser?
        var observer: NSObjectProtocol?
        deinit { observer.map { NotificationCenter.default.removeObserver($0) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let coordinator = context.coordinator
        coordinator.browser = browser
        DispatchQueue.main.async { [weak coordinator] in
            guard let w = v.window, let coordinator, let browser = coordinator.browser else { return }
            if w.isKeyWindow || Browser.active == nil { Browser.active = browser }
            coordinator.observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main
            ) { [weak coordinator] _ in
                MainActor.assumeIsolated { if let b = coordinator?.browser { Browser.active = b } }
            }
            w.isMovableByWindowBackground = false
            w.titlebarAppearsTransparent = true
            w.backgroundColor = PT.c.bg.ns
            w.tabbingMode = .disallowed
            #if DEBUG
            debugSnapshot(w, browser)
            #endif
        }
        return v
    }

    #if DEBUG
    /// Bare for utvikling: FILETASTIC_SNAPSHOT=fil.png lagrer et bilde av vinduet etter oppstart
    /// (FILETASTIC_GO=sti, FILETASTIC_THEME=tema, FILETASTIC_GRID=1, FILETASTIC_DUAL=1, FILETASTIC_MONITOR=1, FILETASTIC_SIDEBAR=agent|nav og FILETASTIC_AGENT=claude|codex|vibe|gemini velger hva som vises, FILETASTIC_WINDOW=1200x1000 størrelsen, FILETASTIC_PULL=1 trykker på pull-knappen, FILETASTIC_WAIT=sekunder venter lenger før bildet tas, FILETASTIC_FRONT=x legger vinduet synlig foran de andre, FILETASTIC_AGENT_HOME=mappe leser agentøktene derfra;
    /// FILETASTIC_DUAL_LEFT og _RIGHT=«rot|utfoldede mapper|valgte», kommaseparert, styrer de to trærne).
    private func debugSnapshot(_ w: NSWindow, _ b: Browser) {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["FILETASTIC_SNAPSHOT"] else { return }
        if let t = env["FILETASTIC_THEME"] { ThemeManager.shared.theme = AppTheme.from(t) }
        if let size = env["FILETASTIC_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            w.setContentSize(NSSize(width: size[0], height: size[1]))
        }
        if let x = env["FILETASTIC_FRONT"].flatMap(Double.init) {
            // Synlig foran de andre vinduene uten å ta fokus, så tegningen kan måles
            w.level = .floating
            w.setFrameOrigin(NSPoint(x: x, y: 60))
            w.orderFrontRegardless()
        }
        if let p = env["FILETASTIC_GO"] { b.goTo(address: p) }
        if env["FILETASTIC_GRID"] != nil { b.viewMode = .grid }
        if let v = env["FILETASTIC_MONITOR"] { b.showMonitor = v != "0" }
        if env["FILETASTIC_HIDDEN"] != nil { b.showHidden = true }
        if env["FILETASTIC_DUAL"] != nil { b.dualTree = true }
        if let v = env["FILETASTIC_AGENT"], let a = Agent(rawValue: v) { AgentSettings.shared.preferred = a }
        if let v = env["FILETASTIC_SIDEBAR"] { b.sidebarShowsAgent = v != "nav" }
        if let s = env["FILETASTIC_DUAL_LEFT"] { b.dual.left.debugShow(s) }
        if let s = env["FILETASTIC_DUAL_RIGHT"] { b.dual.right.debugShow(s) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if env["FILETASTIC_SELECT"] != nil { b.moveSelection(2, extend: false) }
            if env["FILETASTIC_DIALOG"] == "info", let i = b.visible.first { b.presentInfo(i) }
            if env["FILETASTIC_DIALOG"] == "usage" { b.ui.present(DiskUsageDialog()) }
            if env["FILETASTIC_DIALOG"] == "settings" { b.ui.present(SettingsDialog()) }
            if env["FILETASTIC_DIALOG"] == "image", let i = b.visible.first(where: { ImageViewer.isImage($0.url) }) { b.open([i]) }
            if env["FILETASTIC_PULL"] != nil { b.pullGit() }
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(env["FILETASTIC_WAIT"] ?? "") ?? 1.5)) {
                // FILETASTIC_SCALE=2 gir skarpe bilder også på en skjerm som ikke er Retina
                let scale = CGFloat(Double(env["FILETASTIC_SCALE"] ?? "") ?? 0)
                guard let view = w.contentView?.superview ?? w.contentView,
                      let rep = scale > 0
                        ? NSBitmapImageRep(
                            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                        : view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                print("NSApp:", type(of: NSApp!))
                let times = AIMonitor.shared.samples.map(\.time)
                print("AI Monitor:", times.count, "målinger, lengste opphold", zip(times.dropFirst(), times).map { $0.timeIntervalSince($1) }.max() ?? 0,
                      "s, synlig:", NSApp.occlusionState.contains(.visible))
                NSApp.terminate(nil)
            }
        }
    }
    #endif

    func updateNSView(_ v: NSView, context: Context) {
        v.window?.backgroundColor = PT.c.bg.ns
    }
}
