import SwiftUI

/// Hvor mye plass mappene i fillisten bruker, som kakediagram. Bare mappene som vises (filteret og
/// «vis skjulte filer» gjelder). Størrelsene telles i bakgrunnen, og diagrammet fylles ut etter hvert.
/// Klikk på en mappe i listen for å åpne den.
struct DiskUsageDialog: View {
    @Environment(Browser.self) private var b
    /// Mappene som telles, i rekkefølgen fra fillisten (fryses når dialogen åpnes).
    @ViewState private var folders: [FileItem] = []
    @ViewState private var sizes: [String: Int64] = [:]
    /// Filene rett i mappen (ikke i undermappene), som får én felles bit.
    @ViewState private var files: (count: Int, bytes: Int64) = (0, 0)
    @ViewState private var hovered: String?

    /// Så mange mapper får egen bit; resten slås sammen til «Andre».
    private static let maxSlices = 10
    private static let othersID = "\u{0}others"
    private static let filesID = "\u{0}files"

    private struct Slice: Identifiable {
        let id: String
        let name: String
        let bytes: Int64
        let color: Color
    }

    var body: some View {
        PDialog(L("usage_title", FileManager.default.displayName(atPath: b.url.path)), buttons: [.close()], width: 560) {
            VStack(alignment: .leading, spacing: 14) {
                if folders.isEmpty && files.count == 0 {
                    Text(L("usage_no_folders") + (b.showHidden ? "" : " *")).foregroundStyle(PT.muted)
                } else {
                    content
                }
                // Skjulte filer og mapper telles ikke, verken her eller i undermappene.
                if !b.showHidden {
                    Text("* " + L("usage_hidden_excluded"))
                        .font(.system(size: PF.small))
                        .foregroundStyle(PT.muted)
                }
            }
        }
        // Telles på nytt når «vis skjulte filer» slås av eller på mens dialogen er åpen.
        .task(id: b.showHidden) { await count() }
    }

    @ViewBuilder private var content: some View {
        let slices = self.slices
        let total = slices.reduce(Int64(0)) { $0 + $1.bytes }
        let done = sizes.count == folders.count
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if !done { Spinner(size: 13) }
                Text((done
                     ? L("usage_total", formatBytes(total), contents)
                     : L("usage_progress", sizes.count, folders.count, formatBytes(total)))
                    + (b.showHidden ? "" : " *"))
                    .foregroundStyle(PT.muted)
            }
            if total > 0 {
                pie(slices, total: total)
                    .frame(width: 260, height: 260)
                    .frame(maxWidth: .infinity)
                    .animation(.easeOut(duration: 0.15), value: hovered)

                PDivider(color: PT.border.opacity(0.5))
                legend(slices, total: total)
            }
        }
    }

    /// Kakediagrammet (en smultring), tegnet med egne former. Teksten i midten viser mappen musen er over.
    private func pie(_ slices: [Slice], total: Int64) -> some View {
        var angles: [(Slice, Double, Double)] = []
        var start = 0.0
        for s in slices {
            let sweep = Double(s.bytes) / Double(total) * 360
            angles.append((s, start, start + sweep))
            start += sweep
        }
        return ZStack {
            ForEach(angles, id: \.0.id) { s, from, to in
                let active = hovered == s.id
                PieSlice(start: from, end: to, inner: 0.5, outer: active ? 1 : 0.93)
                    .fill(s.color)
                    .opacity(hovered == nil || active ? 1 : 0.45)
                    .overlay(PieSlice(start: from, end: to, inner: 0.5, outer: active ? 1 : 0.93).stroke(PT.fg, lineWidth: 1.5))
            }
            VStack(spacing: 2) {
                if let h = slices.first(where: { $0.id == hovered }) {
                    Text(h.name).bold().lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
                    Text(formatBytes(h.bytes))
                    Text(percent(h.bytes, of: total)).foregroundStyle(PT.muted)
                } else {
                    Text(formatBytes(total)).bold()
                }
            }
            .foregroundStyle(PT.text)
        }
        .contentShape(Circle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                // Vinkelen fra toppen, med klokka, og avstanden fra midten (i forhold til radiusen).
                let dx = p.x - 130, dy = p.y - 130
                let r = (dx * dx + dy * dy).squareRoot() / 130
                var a = atan2(dx, -dy) * 180 / .pi
                if a < 0 { a += 360 }
                let hit = r >= 0.5 && r <= 1 ? angles.first { a >= $0.1 && a < $0.2 }?.0.id : nil
                if hovered != hit { hovered = hit }
            case .ended:
                hovered = nil
            }
        }
        .onTapGesture {
            guard let h = hovered, let folder = folders.first(where: { $0.path == h }) else { return }
            b.ui.dismissDialog()
            b.go(folder.url)
        }
    }

    private func legend(_ slices: [Slice], total: Int64) -> some View {
        VStack(spacing: 2) {
            ForEach(slices) { s in
                let folder = folders.first { $0.path == s.id }
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 12, height: 12)
                    Text(s.name)
                        .foregroundStyle(PT.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(formatBytes(s.bytes)).foregroundStyle(PT.text).monospacedDigit()
                    Text(percent(s.bytes, of: total))
                        .foregroundStyle(PT.muted)
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(hovered == s.id ? PT.pressedBg : Color.clear)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = s.id } else if hovered == s.id { hovered = nil }
                }
                .onTapGesture {
                    guard let folder else { return }
                    b.ui.dismissDialog()
                    b.go(folder.url)
                }
                .help(folder.map { L("usage_open", $0.name) } ?? "")
            }
        }
    }

    /// «36 mapper og 12 filer» (eller bare den ene delen).
    private var contents: String {
        let parts = [
            folders.isEmpty ? nil : Lp("usage_folders", folders.count),
            files.count == 0 ? nil : Lp("info_files", files.count),
        ].compactMap { $0 }
        return parts.count == 2 ? L("usage_and", parts[0], parts[1]) : parts.first ?? ""
    }

    /// Bitene i diagrammet: de største mappene, størst først, og resten samlet. Filene rett i mappen er
    /// alltid én egen bit (sortert inn etter størrelse). Mapper som er tomme eller ikke ferdig talt, er ikke med.
    private var slices: [Slice] {
        var counted: [(id: String, name: String, bytes: Int64)] = []
        for f in folders {
            if let bytes = sizes[f.path], bytes > 0 { counted.append((f.path, f.name, bytes)) }
        }
        counted.sort { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        var top = counted.count > Self.maxSlices + 1 ? Array(counted.prefix(Self.maxSlices)) : counted
        let rest = counted.dropFirst(top.count)
        if files.bytes > 0 {
            let i = top.firstIndex { $0.bytes < files.bytes } ?? top.endIndex
            top.insert((Self.filesID, Lp("usage_loose_files", files.count), files.bytes), at: i)
        }
        var list = top.enumerated().map { i, p in
            Slice(id: p.id, name: p.name, bytes: p.bytes, color: Self.color(i))
        }
        if !rest.isEmpty {
            list.append(Slice(
                id: Self.othersID,
                name: L("usage_others", rest.count),
                bytes: rest.reduce(Int64(0)) { $0 + $1.bytes },
                color: PT.muted
            ))
        }
        return list
    }

    /// Godt adskilte farger rundt fargehjulet (gyldent snitt), så nabobitene ikke ligner.
    private static func color(_ i: Int) -> Color {
        let hue = (0.58 + Double(i) * 0.381966).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: 0.62, brightness: 0.86)
    }

    private func percent(_ part: Int64, of total: Int64) -> String {
        guard total > 0 else { return "–" }
        return (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(1)).locale(Lang.locale))
    }

    /// Teller mappene, noen om gangen, og viser hver størrelse så snart den er klar.
    /// Avbrytes når dialogen lukkes.
    private func count() async {
        let list = b.visible.filter { $0.isFolder || $0.isPackage }
        let skipHidden = !b.showHidden
        folders = list
        sizes = [:]
        let loose = b.visible.filter { !$0.isFolder && !$0.isPackage }
        files = (loose.count, loose.reduce(Int64(0)) { $0 + ($1.size ?? 0) })
        await withTaskGroup(of: (String, Int64).self) { group in
            var pending = list.makeIterator()
            func addNext() {
                guard let f = pending.next() else { return }
                let url = f.url, path = f.path
                group.addTask(priority: .utility) { (path, directorySize(url, skipHidden: skipHidden).bytes) }
            }
            for _ in 0..<4 { addNext() }
            for await (path, bytes) in group {
                sizes[path] = bytes
                addNext()
            }
        }
    }
}

/// En bit av en smultring: fra vinkelen [start] til [end] i grader, målt med klokka fra toppen.
/// [inner] og [outer] er radiusene i forhold til halve bredden.
private struct PieSlice: Shape {
    var start: Double
    var end: Double
    var inner: Double
    var outer: Double

    var animatableData: Double {
        get { outer }
        set { outer = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        // SwiftUI regner vinkler med klokka fra høyre; trekk fra 90° så 0 er rett opp.
        let a0 = Angle.degrees(start - 90), a1 = Angle.degrees(end - 90)
        var p = Path()
        if end - start >= 359.999 {
            p.addArc(center: c, radius: r * outer, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            p.addArc(center: c, radius: r * inner, startAngle: .degrees(360), endAngle: .zero, clockwise: true)
        } else {
            p.addArc(center: c, radius: r * outer, startAngle: a0, endAngle: a1, clockwise: false)
            p.addArc(center: c, radius: r * inner, startAngle: a1, endAngle: a0, clockwise: true)
        }
        p.closeSubpath()
        return p
    }
}
