import SwiftUI

/// Mova's design tokens. Monochrome first: system label colors carry the hierarchy,
/// green only means "live", red only means "destructive or failed".
enum Theme {
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 40
    }

    static let live = Color.green
    static let danger = Color.red

    /// Hit targets never go below Apple's 44 pt minimum.
    static let minTarget: CGFloat = 44
}

extension Font {
    /// The current translation. The largest type on any screen.
    static let movaTranslation = Font.system(.largeTitle, design: .default, weight: .semibold)
    /// Latency, addresses, codes.
    static let movaTechnical = Font.system(.footnote, design: .monospaced).monospacedDigit()
}

/// Lowercase wordmark with the seam cutting through the x-height.
struct Wordmark: View {
    var size: CGFloat = 28
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("mova")
            .font(.system(size: size, weight: .bold))
            .kerning(-size * 0.045)
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color(uiColor: .systemBackground))
                        .frame(height: max(1, size * 0.06))
                        .offset(y: proxy.size.height * 0.58)
                }
                .allowsHitTesting(false)
            }
            .accessibilityLabel("Mova")
    }
}

/// The seam: the line where one language becomes another.
struct Seam: View {
    var width: CGFloat = 56
    var animateKey: AnyHashable? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: CGFloat = 1

    var body: some View {
        Rectangle()
            .fill(.primary)
            .frame(width: width, height: 1)
            .scaleEffect(x: drawn, anchor: .leading)
            .accessibilityHidden(true)
            .onChange(of: animateKey) {
                guard !reduceMotion else { return }
                drawn = 0
                withAnimation(.smooth(duration: 0.36)) { drawn = 1 }
            }
    }
}

/// A small green dot that means capture is active.
struct LiveDot: View {
    var active: Bool
    var body: some View {
        Circle()
            .fill(active ? Theme.live : Color.secondary.opacity(0.5))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Applies native Liquid Glass to a floating control, honouring Reduce Transparency.
    func movaGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        modifier(MovaGlass(shape: shape, interactive: interactive))
    }
}

private struct MovaGlass<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(uiColor: .secondarySystemBackground), in: shape)
        } else {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}

/// Simple bar waveform driven by real audio levels.
struct Waveform: View {
    var levels: [Float]
    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(.primary.opacity(0.75))
                    .frame(width: 2.5, height: max(2, CGFloat(level) * 22))
            }
        }
        .frame(height: 22)
        .animation(.smooth(duration: 0.12), value: levels)
        .accessibilityHidden(true)
    }
}

extension Locale.Language {
    var layoutDirection: LayoutDirection { isRightToLeft ? .rightToLeft : .leftToRight }
}

extension LayoutDirection {
    /// Layout direction for text in a given language code.
    static func direction(for code: String) -> LayoutDirection {
        Locale.Language(identifier: code).layoutDirection
    }
}
