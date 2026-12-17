import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Enkel bildeviser over vinduet: dobbeltklikk på et bilde viser det her i stedet for i Forhåndsvisning.
/// ← og → (eller knappene) blar i bildene i samme mappe, Esc lukker, ↩ åpner bildet i standardprogrammet.
enum ImageViewer {
    /// Bildeformater Filetastic viser selv. PDF og andre dokumenter går fortsatt til standardprogrammet.
    static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .pdf)
    }

    /// Viser [item] blant bildene i [siblings] (i den rekkefølgen de vises i listen).
    @MainActor
    static func show(_ item: FileItem, among siblings: [FileItem], in b: Browser) {
        let images = siblings.filter { !$0.isFolder && isImage($0.url) }.map(\.url)
        let list = images.contains(item.url) ? images : [item.url]
        b.ui.present(ImageViewerView(urls: list, index: list.firstIndex(of: item.url) ?? 0))
    }
}

struct ImageViewerView: View {
    @Environment(Browser.self) private var b
    let urls: [URL]
    @ViewState var index: Int = 0
    @ViewState private var image: NSImage? = nil
    @ViewState private var failed = false
    @FocusState private var focused: Bool

    private var url: URL { urls[index] }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        // Små bilder vises i sin egen størrelse, ikke forstørret
                        .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                } else if failed {
                    Text(L("viewer_failed")).foregroundStyle(PT.muted)
                } else {
                    Spinner(size: 20)
                }
                if urls.count > 1 {
                    HStack {
                        arrow("chevron.left", -1)
                        Spacer()
                        arrow("chevron.right", 1)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PT.bg)
        .pBorder(PT.border)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { key($0) }
        .onAppear { focused = true }
        .task(id: index) { await load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(url.lastPathComponent).bold().foregroundStyle(PT.text).lineLimit(1).truncationMode(.middle)
            if let image, let rep = image.representations.first, rep.pixelsWide > 0 {
                Text("\(rep.pixelsWide) × \(rep.pixelsHigh)").foregroundStyle(PT.muted)
            }
            Spacer(minLength: 8)
            if urls.count > 1 {
                Text("\(index + 1) / \(urls.count)").foregroundStyle(PT.muted).monospacedDigit()
            }
            PButton(text: L("viewer_open"), icon: "arrow.up.forward.app", help: L("viewer_open_help")) { openExternally() }
            PButton(text: L("close"), icon: "xmark") { b.ui.dismissDialog() }
        }
        .font(.system(size: PF.body))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PT.fg.opacity(PT.panelAlpha))
    }

    private func arrow(_ symbol: String, _ step: Int) -> some View {
        Button { go(step) } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.black.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .help(L(step < 0 ? "viewer_previous" : "viewer_next"))
    }

    private func key(_ p: KeyPress) -> KeyPress.Result {
        switch p.key {
        case .leftArrow, .upArrow: go(-1)
        case .rightArrow, .downArrow, .space: go(1)
        case .home: index = 0
        case .end: index = urls.count - 1
        case .return: openExternally()
        default: return .ignored
        }
        return .handled
    }

    /// Blar fremover eller bakover, rundt fra siste til første.
    private func go(_ step: Int) {
        guard urls.count > 1 else { return }
        index = (index + step + urls.count) % urls.count
    }

    private func openExternally() {
        NSWorkspace.shared.open(url)
        b.ui.dismissDialog()
    }

    private func load() async {
        failed = false
        let u = url
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: u) }.value
        guard u == url else { return }
        let loaded = data.flatMap { NSImage(data: $0) }
        image = loaded
        failed = loaded == nil
    }
}
