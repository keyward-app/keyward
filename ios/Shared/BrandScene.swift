import SwiftUI

/// The scenes of the brand, in the colours of the palette; the drawings are docs/assets/brand/scenes.mjs.
struct BrandScene: View {
    enum Name { case locked, phrase, done, empty, nothing }

    let name: Name
    var width: CGFloat = 176
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // The largest text needs the room: the button would go under the keyboard.
        if !type.isAccessibilitySize { drawing }
    }

    private var drawing: some View {
        Canvas { context, space in
            context.scaleBy(x: space.width / 192, y: space.width / 192)
            context.translateBy(x: -24, y: -12)
            draw(in: &context)
        }
        .frame(width: width, height: width * 140 / 192).accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.color(scheme == .dark ? Theme.text : Theme.main), secret = GraphicsContext.Shading.color(Theme.secret), quiet = GraphicsContext.Shading.color(Theme.faint)
        func cap(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ width: CGFloat, _ colour: GraphicsContext.Shading) {
            var line = Path()
            line.move(to: CGPoint(x: x1, y: y1))
            line.addLine(to: CGPoint(x: x2, y: y2))
            context.stroke(line, with: colour, style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        func ring(_ x: CGFloat, _ y: CGFloat, _ outer: CGFloat, _ inner: CGFloat, _ colour: GraphicsContext.Shading) {
            let middle = (outer + inner) / 2
            context.stroke(Path(ellipseIn: CGRect(x: x - middle, y: y - middle, width: middle * 2, height: middle * 2)), with: colour, lineWidth: outer - inner)
        }
        switch name {
        case .locked:
            cap(52, 145, 188, 145, 7, quiet)
            for i in 0..<6 {
                let middle = 180 + 30 * (Double(i) + 0.5), half = 0.13 * 180 / .pi
                var stone = Path()
                stone.addArc(center: CGPoint(x: 120, y: 76), radius: 57, startAngle: .degrees(middle - half), endAngle: .degrees(middle + half), clockwise: false)
                context.stroke(stone, with: ink, style: StrokeStyle(lineWidth: 13, lineCap: .round))
            }
            for x in [63.0, 177] {
                cap(x, 89, x, 100, 13, ink)
                cap(x, 120, x, 131, 13, ink)
            }
            context.drawLayer { door in
                var leaf = Path()
                leaf.move(to: CGPoint(x: 78, y: 137.5))
                leaf.addLine(to: CGPoint(x: 78, y: 76))
                leaf.addArc(center: CGPoint(x: 120, y: 76), radius: 42, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                leaf.addLine(to: CGPoint(x: 162, y: 137.5))
                leaf.closeSubpath()
                door.fill(leaf, with: ink)
                door.blendMode = .destinationOut
                door.fill(Path(CGRect(x: 118.5, y: 20, width: 3, height: 130)), with: .color(.black))
                door.fill(Path(ellipseIn: CGRect(x: 103, y: 71, width: 34, height: 34)), with: .color(.black))
            }
            ring(120, 88, 14, 6, secret)
        case .phrase:
            for i in 0..<24 {
                let x = CGFloat(52 + i % 4 * 41), y = CGFloat(32 + i / 4 * 19)
                cap(x, y, x + 13, y, 13, i == 15 ? secret : ink)
            }
        case .done:
            cap(46, 145, 194, 145, 7, quiet)
            ring(120, 52, 17, 7.4, secret)
            cap(84, 86, 106, 108, 22, ink)
            cap(129.5, 101, 176, 54.5, 22, ink)
        case .empty:
            cap(32, 145, 208, 145, 7, quiet)
            ring(125.5, 122.5, 17, 7.4, secret)
            cap(62, 127, 98, 127, 25, ink)
            cap(148, 88, 180, 120, 25, ink)
            cap(76, 98, 76, 98.01, 25, ink)
        case .nothing:
            cap(102, 70, 118, 70, 7, quiet)
            ring(110, 70, 42, 26, ink)
            cap(153, 113, 169, 129, 17, ink)
        }
    }
}

/// A place with nothing in it.
struct Empty: View {
    let title: Text
    var scene = BrandScene.Name.empty
    var detail: Text?

    init(_ title: LocalizedStringKey, scene: BrandScene.Name = .empty, detail: Text? = nil) {
        (self.title, self.scene, self.detail) = (Text(title), scene, detail)
    }

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 20) {
                BrandScene(name: scene)
                title.font(.title2.weight(.bold))
            }
        } description: { detail }
    }
}

/// A screen that says one thing: a large scene and the words in the middle, what to do is under the thumb.
struct Gate<Words: View, Actions: View>: View {
    let scene: BrandScene.Name
    let title: LocalizedStringKey
    @ViewBuilder let words: Words
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            BrandScene(name: scene, width: 248)
            Text(title).font(.kwTitle).fixedSize(horizontal: false, vertical: true).padding(.top, 32).accessibilityAddTraits(.isHeader)
            words.padding(.top, 10)
            Spacer(minLength: 24)
            VStack(spacing: 8) { actions }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.bottom, 8)
        .frame(maxWidth: 480).fitted().page()
    }
}
