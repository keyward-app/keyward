import KeywardDesk
import KeywardKit
import KeywardPlugins
import SwiftUI

extension PluginDesk {
    /// Words on a map: ours from the catalogue, a plugin's from its dictionary.
    func say(_ text: MapText) -> String {
        let language = Language.current
        return text.said(locale: language.locale) { key, n in
            let words = language.bundle.localizedString(forKey: key, value: nil, table: nil)
            return n.map { String(format: words, locale: language.locale, $0) } ?? words
        } plugin: { hub.say($1, of: $0) }
    }

    /// Everything the maps are made of, as it stands now.
    func graph(_ model: AppModel, _ desk: Desk, members: [VaultParts.Person] = []) -> MapGraph? {
        guard let snapshot = model.snapshot else { return nil }
        var graph = MapGraph(VaultParts(snapshot, desk.safety.health), members: members)
        for (plugin, places) in hub.places.sorted(by: { $0.key < $1.key }) { graph.add(plugin, places) }
        return graph
    }
}

/// A map: the lines on a canvas, the points as buttons over it. Two fingers move it, a pinch or ⌘ with the wheel brings it nearer.
struct MapCanvas: View {
    let map: MapModel
    /// Only for the points that have something to open.
    let opens: (MapPoint) -> (() -> Void)?
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var camera = MapCamera()
    @State private var room = CGSize.zero
    @State private var chosen: String?
    @State private var over: String?
    @State private var touched = false
    @State private var dragged = CGSize.zero
    @FocusState private var focused: Bool

    var body: some View {
        // Of the words and the room only: a move of the camera lays nothing out anew.
        let scene = try? MapScene(map, widths: Dictionary(map.points.map { ($0.id, width($0)) }) { a, _ in a }, captions: map.lanes.map { MapInk.width(plugins.say($0), MapInk.small) }, room: room)
        VStack(spacing: 0) {
            GeometryReader { space in
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(.rect).onTapGesture { choose(nil) }.gesture(drag(scene))
                    if let scene { drawing(scene) } else { Unknown().padding(30) }
                }
                .frame(width: space.size.width, height: space.size.height, alignment: .topLeading).clipped()
                .background { Trackpad { move in turn(move, scene) } }
                .onAppear { room = space.size }
                .onChange(of: space.size) { _, now in room = now }
                .onChange(of: scene?.size) { fit(scene) }
                .onChange(of: map.title) { (chosen, touched) = (nil, false); fit(scene) }
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onMoveCommand { way in if let scene { step(way, scene) } }
            .onKeyPress(.return) { chosen.flatMap(point).flatMap(opens).map { $0(); return .handled } ?? .ignored }
            .onKeyPress(.escape) { if chosen == nil { return .ignored }; choose(nil); return .handled }
            .accessibilityElement(children: .contain).accessibilityLabel(Text(verbatim: plugins.say(map.title)))
            Line()
            // Over the map the buttons would hide the name of its last column.
            HStack(alignment: .top, spacing: 14) { foot(scene).frame(maxWidth: .infinity, alignment: .topLeading); zooms(scene).fixedSize() }
                .padding(14).frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        }
        .onAppear { focused = true; if chosen == nil { chosen = map.points.first(where: \.isAnchor)?.id } }
    }

    private func point(_ id: String) -> MapPoint? { map.points.first { $0.id == id } }

    // MARK: The drawing

    private func drawing(_ scene: MapScene) -> some View {
        let focus = (over ?? chosen).map { MapLayout.paths(through: $0, scene.edges) }
        let chips = MapLayout.chips(scene.edges, focus: focus, hover: over ?? chosen)
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for (at, curve) in scene.curves.enumerated() {
                    let edge = scene.edges[at].edge, dimmed = focus.map { !$0.edges.contains(at) } ?? false
                    var path = Path()
                    path.move(to: curve.from)
                    path.addCurve(to: curve.to, control1: curve.control1, control2: curve.control2)
                    context.stroke(path, with: .color(MapInk.line(edge.level).opacity(dimmed ? 0.18 : 1)), style: MapInk.stroke(edge.kind, edge.level))
                }
            }
            .frame(width: scene.size.width, height: scene.size.height).accessibilityHidden(true)
            ForEach(Array(scene.captions.enumerated()), id: \.offset) { _, one in
                Text(verbatim: plugins.say(one.text)).font(.kwSmall).foregroundStyle(Theme.dim).fixedSize().position(one.middle).accessibilityHidden(true)
            }
            ForEach(chips, id: \.self) { at in
                Text(verbatim: plugins.say(scene.edges[at].edge.words)).font(.kwTiny).foregroundStyle(scene.edges[at].edge.level == .critical ? Theme.rose : Theme.text).lineLimit(1)
                    .padding(.horizontal, 8).frame(height: 19).background { Capsule().fill(Theme.cell).panelShadow() }.fixedSize().position(scene.curves[at].middle).allowsHitTesting(false).accessibilityHidden(true)
            }
            ForEach(scene.boxes) { box in pill(box, scene, dimmed: focus.map { !$0.points.contains(box.id) } ?? false).frame(width: box.frame.width, height: box.frame.height).position(x: box.frame.midX, y: box.frame.midY) }
        }
        .frame(width: scene.size.width, height: scene.size.height, alignment: .topLeading)
        .scaleEffect(camera.scale, anchor: .topLeading).offset(camera.offset)
    }

    private func pill(_ box: MapScene.Box, _ scene: MapScene, dimmed: Bool) -> some View {
        let point = box.point, on = chosen == point.id, mark = point.marks.first
        let words = ([plugins.say(point.label), plugins.say(point.sub)] + point.marks.map { plugins.say($0.text) }).filter { !$0.isEmpty }.joined(separator: ", ")
        return Button { choose(point.id) } label: {
            HStack(spacing: 9) {
                Group {
                    if let initials = point.initials { Text(verbatim: initials).font(.kwTiny.weight(.bold)) } else { Image(decorative: MapInk.icon(point.shape)) }
                }
                .foregroundStyle(on ? Theme.mainOn : Theme.accent).frame(width: 28, height: 28).background(on ? Theme.mainInner : Theme.fill, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: plugins.say(point.label)).font(point.mono ? .kwSmall.monospaced() : .kwSecond.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        if let mark { Image(decorative: mark.level.sign).foregroundStyle(mark.level == .critical ? (on ? Theme.mainRose : Theme.rose) : on ? Theme.mainOn : Theme.text) }
                        Text(verbatim: mark.map { plugins.say($0.text) } ?? plugins.say(point.sub)).lineLimit(1)
                    }
                    .font(.kwTiny).foregroundStyle(mark?.level == .critical ? (on ? Theme.mainRose : Theme.rose) : on ? Theme.mainDim : Theme.dim)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? Theme.mainOn : Theme.text).padding(.leading, 8).padding(.trailing, 14).frame(maxHeight: .infinity)
            .background { Capsule().fill(on ? Theme.main : Theme.cell).panelShadow() }.contentShape(.capsule).opacity(dimmed ? 0.35 : 1)
        }
        .buttonStyle(Press()).focusable(false).onHover { over = $0 ? point.id : over == point.id ? nil : over }
        .accessibilityLabel(Text(verbatim: words))
        .accessibilityValue(Text(verbatim: scene.ties(of: point.id).map { "\(plugins.say($0.words)): \(plugins.say($0.other.label))" }.formatted(.list(type: .and).locale(Language.current.locale))))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityActions { if let open = opens(point) { Button("Open", action: open) } }
    }

    private func width(_ point: MapPoint) -> Double {
        let label = MapInk.width(plugins.say(point.label), point.mono ? MapInk.mono : MapInk.label)
        let second = point.marks.first.map { MapInk.width(plugins.say($0.text), MapInk.small) + 18 } ?? MapInk.width(plugins.say(point.sub), MapInk.small)
        return min(280, max(label, second) + 72)
    }

    // MARK: Under it

    @ViewBuilder private func foot(_ scene: MapScene?) -> some View {
        if let one = chosen.flatMap(point) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: plugins.say(one.label)).font(.kwHeading).lineLimit(1).truncationMode(.middle)
                    ForEach(Array(one.marks.enumerated()), id: \.offset) { _, mark in LevelMark(level: mark.level, text: plugins.say(mark.text)) }
                    let ties = scene?.ties(of: one.id) ?? []
                    ForEach(Array(ties.prefix(3).enumerated()), id: \.offset) { _, tie in
                        Text(verbatim: "\(plugins.say(tie.words)): \(plugins.say(tie.other.label))").font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                    }
                    if ties.count > 3 { Text("Lines besides these: \(ties.count - 3)").font(.kwSmall).foregroundStyle(Theme.dim) }
                }
                Spacer(minLength: 0)
                if let open = opens(one) { Button("Open", action: open).glassButton(prominent: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(map.findings.prefix(3).enumerated()), id: \.offset) { _, found in
                    Button { choose(found.focus) } label: { LevelMark(level: found.level, text: plugins.say(found.text)) }.buttonStyle(Press())
                }
                Flow(spacing: 14) {
                    ForEach(Array(map.legend.enumerated()), id: \.offset) { _, one in
                        HStack(spacing: 6) {
                            Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 24, y: 4)) }.stroke(MapInk.line(one.level), style: MapInk.stroke(one.kind, one.level)).frame(width: 24, height: 8)
                            Text(verbatim: plugins.say(one.text)).font(.kwSmall).foregroundStyle(Theme.dim)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func zooms(_ scene: MapScene?) -> some View {
        HStack(spacing: 6) {
            Button { zoom(1 / 1.25, scene) } label: { Text(verbatim: "−").font(.kwSub).frame(width: 16, height: 16) }.accessibilityLabel(Text("Farther"))
            Button { zoom(1.25, scene) } label: { Image("plus").frame(width: 16, height: 16) }.accessibilityLabel(Text("Nearer"))
            Button { touched = false; fit(scene) } label: { Text("Whole map").frame(height: 16) }
        }
        .glassButton().focusable(false)
    }

    // MARK: Moving

    private func choose(_ id: String?) { withAnimation(still ? nil : .easeOut(duration: 0.15)) { chosen = id } }

    private func fit(_ scene: MapScene?) {
        guard let scene, room.width > 0 else { return }
        if touched { camera.hold(map: scene.size, in: room) } else { camera = .fitting(scene.size, in: room) }
    }

    private func zoom(_ by: Double, _ scene: MapScene?) {
        withAnimation(still ? nil : .snappy(duration: 0.2)) { turn(.zoom(by, CGPoint(x: room.width / 2, y: room.height / 2)), scene) }
    }

    private func turn(_ move: Trackpad.Move, _ scene: MapScene?) {
        guard let scene else { return }
        touched = true
        switch move {
        case .pan(let by): camera.pan(by: by)
        case .zoom(let by, let at): camera.zoom(by: by, at: at)
        }
        camera.hold(map: scene.size, in: room)
    }

    private func drag(_ scene: MapScene?) -> some Gesture {
        DragGesture(minimumDistance: 3).onChanged { now in
            turn(.pan(CGSize(width: now.translation.width - dragged.width, height: now.translation.height - dragged.height)), scene)
            dragged = now.translation
        }
        .onEnded { _ in dragged = .zero }
    }

    private func step(_ way: MoveCommandDirection, _ scene: MapScene) {
        let ways: [MoveCommandDirection: MapWalk.Way] = [.up: .up, .down: .down, .left: .left, .right: .right]
        guard let way = ways[way], let next = MapWalk.step(way, from: chosen ?? "", scene.stands, scene.ties), let box = scene.boxes.first(where: { $0.id == next }) else { return }
        choose(next)
        // The chosen one is kept in sight.
        let seen = CGRect(x: box.frame.minX * camera.scale + camera.offset.width, y: box.frame.minY * camera.scale + camera.offset.height, width: box.frame.width * camera.scale, height: box.frame.height * camera.scale)
        func shift(_ low: Double, _ high: Double, _ room: Double) -> Double { low < 20 ? 20 - low : high > room - 20 ? room - 20 - high : 0 }
        let by = CGSize(width: shift(seen.minX, seen.maxX, room.width), height: shift(seen.minY, seen.maxY, room.height))
        if by != .zero { withAnimation(still ? nil : .snappy(duration: 0.2)) { turn(.pan(by), scene) } }
    }
}

/// Shapes, lines and measures of a map.
@MainActor private enum MapInk {
    static let label = NSFont.systemFont(ofSize: 12.5, weight: .medium), small = NSFont.systemFont(ofSize: 11), mono = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)

    static func width(_ text: String, _ font: NSFont) -> Double { (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }

    static func line(_ level: PlaceLevel?) -> Color { level == .critical ? Theme.rose : level == .warning || level == .action ? Theme.text : Theme.faint }

    /// The kind is told by the line itself, the danger also by its colour and weight.
    static func stroke(_ kind: EdgeKind, _ level: PlaceLevel?) -> StrokeStyle {
        let dash: [CGFloat] = switch kind {
        case .svc, .read: [6, 4]
        case .token, .hidden: [1.5, 4]
        case .refused, .invite: [10, 5]
        default: []
        }
        return StrokeStyle(lineWidth: level == nil ? 1.4 : 2, lineCap: .round, dash: dash)
    }

    static func icon(_ shape: MapShape?) -> String {
        switch shape {
        case .login: "key"
        case .card: "creditcard"
        case .note: "doc.text"
        case .identity: "person.text.rectangle"
        case .ssh: "terminal"
        case .host: "server.rack"
        case .cluster: "nodes"
        case .coll: "square.stack"
        case .folder: "folder"
        case nil: "person"
        }
    }
}

/// Two fingers and a pinch over the view, wherever in it they fall: SwiftUI tells of neither the scroll nor the place of a pinch.
private struct Trackpad: NSViewRepresentable {
    enum Move { case pan(CGSize), zoom(Double, CGPoint) }
    let act: (Move) -> Void

    func makeNSView(context _: Context) -> Pad { Pad() }
    func updateNSView(_ view: Pad, context _: Context) { view.act = act }
    static func dismantleNSView(_ view: Pad, coordinator _: ()) { view.stop() }

    final class Pad: NSView {
        var act: (Move) -> Void = { _ in }
        private var monitor: Any?
        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self, event.window === window, window?.attachedSheet == nil else { return event }
                let at = convert(event.locationInWindow, from: nil)
                guard bounds.contains(at) else { return event }
                if event.type == .magnify { act(.zoom(1 + event.magnification, at)) }
                else if event.modifierFlags.contains(.command) { act(.zoom(exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), at)) }
                else {
                    let step = event.hasPreciseScrollingDeltas ? 1.0 : 12
                    act(.pan(CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step)))
                }
                return nil
            }
        }

        func stop() {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
        }
    }
}
