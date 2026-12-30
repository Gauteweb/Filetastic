import AppKit
import SwiftUI

/// AI Monitor-panelet til høyre: CPU og minne for kodeagentene og editorene, øktene som kjører, og siste push, pull
/// og commit i prosjektene deres.
struct MonitorPanel: View {
    static let width: CGFloat = 250

    @ViewState private var id = UUID()
    /// Tidspunktet musen peker på i en av grafene. Begge viser verdiene fra da.
    @ViewState private var hover: Date?
    private var monitor: AIMonitor { AIMonitor.shared }

    var body: some View {
        VStack(spacing: 0) {
            // Står fast når resten rulles
            Text("AI Monitor")
                .font(.system(size: PF.body, weight: .semibold))
                .foregroundStyle(PT.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .accessibilityAddTraits(.isHeader)
            PDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let groups = shownGroups
                    UsageChart(title: "CPU", kind: .cpu, groups: groups, hover: $hover)
                    UsageChart(title: L("monitor_memory"), kind: .memory, groups: groups, hover: $hover)
                    PDivider(color: PT.border.opacity(0.5))
                    sessions
                }
                .padding(10)
            }
            .scrollIndicators(.never)
        }
        .frame(width: Self.width)
        .background(PT.fg.opacity(PT.panelAlpha))
        .pBorder(PT.border)
        .padding([.trailing, .vertical], 10)
        .onAppear { monitor.show(id) }
        .onDisappear { monitor.hide(id) }
    }

    /// Gruppene som kjører nå.
    private var shownGroups: [MonitorGroup] {
        guard let last = monitor.samples.last else { return [] }
        return MonitorGroup.allCases.filter { last.bytes[$0] != nil }
    }

    @ViewBuilder private var sessions: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(text: L("monitor_sessions"))
            if monitor.projects.isEmpty, !monitor.samples.isEmpty {
                Text(L("monitor_no_sessions")).font(.system(size: PF.small)).foregroundStyle(PT.muted)
            }
            ForEach(monitor.projects) { ProjectBlock(project: $0, git: $0.root.flatMap { monitor.git[$0] }) }
        }
    }
}

private struct PanelHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(PT.topBarText)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Grafene

private struct UsageChart: View {
    enum Kind { case cpu, memory }
    let title: String
    let kind: Kind
    let groups: [MonitorGroup]
    @Binding var hover: Date?

    var body: some View {
        let samples = AIMonitor.shared.samples
        let end = samples.last?.time ?? Date()
        let top = scale(samples)
        let shown = hover.flatMap { h in samples.min { abs($0.time.timeIntervalSince(h)) < abs($1.time.timeIntervalSince(h)) } }
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                PanelHeader(text: title)
                Spacer()
                Text(shown.map { $0.time.formatted(.dateTime.hour().minute().second().locale(Lang.locale)) } ?? L("monitor_span"))
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(PT.muted)
            }
            Canvas { ctx, size in draw(ctx, size, samples: samples, end: end, top: top, marked: shown?.time) }
                .frame(height: 70)
                .overlay(alignment: .topLeading) {
                    Text(format(top)).font(.system(size: 9)).monospacedDigit().foregroundStyle(PT.muted).padding(2)
                }
                .overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                            if case .active(let p) = phase {
                                hover = end.addingTimeInterval((p.x / max(geo.size.width, 1) - 1) * AIMonitor.span)
                            } else {
                                hover = nil
                            }
                        }
                    }
                }
                .accessibilityHidden(true)
            VStack(spacing: 2) {
                ForEach(groups, id: \.self) { g in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1).fill(g.color).frame(width: 10, height: 3)
                        Text(g.name).foregroundStyle(PT.text).lineLimit(1)
                        Spacer(minLength: 4)
                        Text((shown ?? samples.last).flatMap { value($0, g) }.map(format) ?? "–")
                            .monospacedDigit().foregroundStyle(PT.text)
                    }
                    .font(.system(size: PF.small))
                    .accessibilityElement(children: .combine)
                }
            }
            if groups.isEmpty, !samples.isEmpty {
                Text(L("monitor_nothing_running")).font(.system(size: PF.small)).foregroundStyle(PT.muted)
            }
        }
        .help(kind == .cpu ? L("monitor_cpu_help") : L("monitor_memory_help"))
    }

    private func value(_ s: AIMonitor.Sample, _ g: MonitorGroup) -> Double? {
        switch kind {
        case .cpu: s.cpu?[g]
        case .memory: s.bytes[g].map { Double($0) }
        }
    }

    private func format(_ v: Double) -> String { kind == .cpu ? MonitorFormat.cpu(v) : MonitorFormat.bytes(UInt64(v)) }

    /// Toppen av grafen: et rundt tall over den høyeste verdien.
    private func scale(_ samples: [AIMonitor.Sample]) -> Double {
        let highest = samples.flatMap { s in groups.compactMap { value(s, $0) } }.max() ?? 0
        let unit: Double = kind == .cpu ? 1 : 1_073_741_824
        let steps: [Double] = kind == .cpu ? [10, 25, 50, 100, 200, 400, 800, 1600, 3200] : [0.25, 0.5, 1, 2, 4, 8, 16, 32, 64, 128]
        return (steps.first { $0 * unit >= highest } ?? highest / unit) * unit
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, samples: [AIMonitor.Sample], end: Date, top: Double, marked: Date?) {
        func x(_ t: Date) -> CGFloat { size.width * (1 + t.timeIntervalSince(end) / AIMonitor.span) }
        func y(_ v: Double) -> CGFloat { size.height - 1 - (size.height - 3) * min(v / top, 1) }
        for level in [0, 0.5, 1] {
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(top * level)))
            line.addLine(to: CGPoint(x: size.width, y: y(top * level)))
            ctx.stroke(line, with: .color(PT.border.opacity(level == 0 ? 0.5 : 0.2)), lineWidth: 1)
        }
        if let marked {
            var line = Path()
            line.move(to: CGPoint(x: x(marked), y: 0))
            line.addLine(to: CGPoint(x: x(marked), y: size.height))
            ctx.stroke(line, with: .color(PT.muted), lineWidth: 1)
        }
        for g in groups {
            var path = Path()
            var last: Date?
            for s in samples {
                guard let v = value(s, g) else { last = nil; continue }
                let p = CGPoint(x: x(s.time), y: y(v))
                if let last, s.time.timeIntervalSince(last) < AIMonitor.gap { path.addLine(to: p) } else { path.move(to: p) }
                last = s.time
            }
            ctx.stroke(path, with: .color(g.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - Øktene

private struct ProjectBlock: View {
    let project: MonitorProject
    let git: GitTimes?
    @Environment(Browser.self) private var b
    @ViewState private var hover = false

    var body: some View {
        Button {
            b.go(URL(fileURLWithPath: project.path))
            b.requestListFocus()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(project.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PT.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(project.sessions) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Image(systemName: s.agent.icon).foregroundStyle(Color(nsColor: s.agent.color)).frame(width: 14)
                            Text(s.agent.name).foregroundStyle(PT.text)
                            Spacer(minLength: 4)
                            Text(MonitorFormat.duration(since: s.started)).foregroundStyle(PT.muted)
                        }
                        Text("CPU " + MonitorFormat.cpu(s.load.cpu) + " · " + MonitorFormat.bytes(s.load.bytes))
                            .monospacedDigit()
                            .foregroundStyle(PT.muted)
                            .padding(.leading, 19)
                    }
                    .help(s.children > 0 ? Lp("monitor_children", s.children) : "")
                }
                if let git {
                    VStack(alignment: .leading, spacing: 1) {
                        row("arrow.up", "Push", git.push)
                        row("arrow.down", "Pull", git.pull)
                        row("checkmark.circle", "Commit", git.commit)
                        if let subject = git.subject {
                            Text(subject).foregroundStyle(PT.muted).lineLimit(1).truncationMode(.tail)
                                .padding(.leading, 19).help(subject)
                        }
                    }
                    .help(L("monitor_git_help"))
                }
            }
            .font(.system(size: PF.small))
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hover ? PT.link.opacity(0.1) : Color.clear)
            .pBorder(PT.border.opacity(0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(L("monitor_open_project", (project.path as NSString).abbreviatingWithTildeInPath))
    }

    private func row(_ icon: String, _ name: String, _ date: Date?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(PT.link).frame(width: 14)
            Text(name).foregroundStyle(PT.text)
            Spacer(minLength: 4)
            Text(date.map(MonitorFormat.ago) ?? "–").foregroundStyle(PT.muted)
                .help(date.map { $0.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Lang.locale)) } ?? L("monitor_git_help"))
        }
    }
}

@MainActor
private enum MonitorFormat {
    static func cpu(_ v: Double) -> String { "\(Int(v.rounded())) %" }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        return f
    }()
    static func bytes(_ v: UInt64) -> String { byteFormatter.string(fromByteCount: Int64(v)) }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Lang.locale
        f.unitsStyle = .short
        return f
    }()
    static func ago(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? L("monitor_just_now") : relative.localizedString(for: date, relativeTo: Date())
    }

    private static let durations: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        var cal = Calendar.current
        cal.locale = Lang.locale
        f.calendar = cal
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        f.allowedUnits = [.day, .hour, .minute]
        return f
    }()
    static func duration(since start: Date) -> String { durations.string(from: max(Date().timeIntervalSince(start), 60)) ?? "" }
}
