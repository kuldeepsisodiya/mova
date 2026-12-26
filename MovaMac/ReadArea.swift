import SwiftUI

/// The part of the iPhone's screen to read, as fractions of it. Upright and sideways have their
/// own, because a box around a game's subtitles means nothing on the Home Screen.
nonisolated struct ReadAreas: Codable, Equatable, Sendable {
    var portrait: TextBox?
    var landscape: TextBox?

    subscript(isLandscape isLandscape: Bool) -> TextBox? {
        get { isLandscape ? landscape : portrait }
        set { if isLandscape { landscape = newValue } else { portrait = newValue } }
    }
}

/// Drag a box over the iPhone to read only that part.
struct AreaPicker: View {
    @Environment(MacSession.self) private var session
    let size: CGSize
    @State private var dragged: CGRect?
    /// Smaller than this is a click, not a box.
    private static let minimum: CGFloat = 24

    var body: some View {
        let shown = dragged ?? session.area.map { frame(of: $0) }
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                if let shown { path.addRect(shown) }
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
            if let shown { AreaOutline(rect: shown) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { dragged = box($0) }
                .onEnded { value in
                    let rect = box(value)
                    dragged = nil
                    guard rect.width >= Self.minimum, rect.height >= Self.minimum else { return }
                    session.setArea(TextBox(CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                                   width: rect.width / size.width, height: rect.height / size.height)))
                }
        )
        .overlay(alignment: .top) {
            Text("Drag a box around what to translate")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 14)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 8) {
                Button("Whole screen") { session.setArea(nil) }
                Button("Cancel") { session.choosingArea = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.bottom, 18)
        }
        .foregroundStyle(.white)
    }

    private func box(_ value: DragGesture.Value) -> CGRect {
        CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
               width: abs(value.translation.width), height: abs(value.translation.height))
            .intersection(CGRect(origin: .zero, size: size))
    }

    private func frame(of area: TextBox) -> CGRect {
        CGRect(x: area.x * size.width, y: area.y * size.height, width: area.width * size.width, height: area.height * size.height)
    }
}

/// Shows which part of the screen is being read.
struct AreaOutline: View {
    let rect: CGRect

    init(rect: CGRect) { self.rect = rect }

    init(area: TextBox, size: CGSize) {
        rect = CGRect(x: area.x * size.width, y: area.y * size.height, width: area.width * size.width, height: area.height * size.height)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(.white.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            .shadow(color: .black.opacity(0.7), radius: 1)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }
}
