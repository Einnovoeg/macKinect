import SwiftUI
import AppKit

enum AppTheme {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.22, green: 0.78, blue: 0.92, alpha: 1)
            : NSColor(srgbRed: 0.00, green: 0.47, blue: 0.66, alpha: 1)
    })

    static let capture = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 1.00, green: 0.60, blue: 0.24, alpha: 1)
            : NSColor(srgbRed: 0.80, green: 0.38, blue: 0.04, alpha: 1)
    })

    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let field = Color(nsColor: .textBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let text = Color(nsColor: .labelColor)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)
    static let viewport = Color(red: 0.052, green: 0.066, blue: 0.082)
    static let viewportText = Color.white.opacity(0.92)
    static let viewportMuted = Color.white.opacity(0.58)
}

struct StatusItem: View {
    let symbol: String
    let text: String
    var color: Color = .secondary
    var showText: Bool = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            if showText {
                Text(text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InspectorDivider: View {
    var body: some View {
        Rectangle()
            .fill(AppTheme.separator.opacity(0.7))
            .frame(height: 1)
    }
}

struct FieldLabel: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.callout)
                .foregroundStyle(AppTheme.secondaryText)
            Spacer(minLength: 8)
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(AppTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// Status pill drawn over a dark camera viewfinder or 3D viewport.
/// Uses fixed light text and a dark translucent backing so it stays legible
/// over both bright live frames and the dark scanner canvas.
struct ViewportStatusPill: View {
    let symbol: String
    let text: String
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(color)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

/// Non-interactive framing guides for live camera viewfinders.
/// Draws optional rule-of-thirds lines and four corner brackets. The view
/// ignores hit testing so orbiting and viewport gestures keep working below.
struct ViewfinderGuides: View {
    var showsGrid: Bool = true

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let inset: CGFloat = 22
            let arm: CGFloat = 26

            ZStack {
                if showsGrid {
                    Path { path in
                        path.move(to: CGPoint(x: width / 3, y: 0))
                        path.addLine(to: CGPoint(x: width / 3, y: height))
                        path.move(to: CGPoint(x: width * 2 / 3, y: 0))
                        path.addLine(to: CGPoint(x: width * 2 / 3, y: height))
                        path.move(to: CGPoint(x: 0, y: height / 3))
                        path.addLine(to: CGPoint(x: width, y: height / 3))
                        path.move(to: CGPoint(x: 0, y: height * 2 / 3))
                        path.addLine(to: CGPoint(x: width, y: height * 2 / 3))
                    }
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
                }

                Path { path in
                    // Top-left corner.
                    path.move(to: CGPoint(x: inset, y: inset + arm))
                    path.addLine(to: CGPoint(x: inset, y: inset))
                    path.addLine(to: CGPoint(x: inset + arm, y: inset))
                    // Top-right corner.
                    path.move(to: CGPoint(x: width - inset - arm, y: inset))
                    path.addLine(to: CGPoint(x: width - inset, y: inset))
                    path.addLine(to: CGPoint(x: width - inset, y: inset + arm))
                    // Bottom-right corner.
                    path.move(to: CGPoint(x: width - inset, y: height - inset - arm))
                    path.addLine(to: CGPoint(x: width - inset, y: height - inset))
                    path.addLine(to: CGPoint(x: width - inset - arm, y: height - inset))
                    // Bottom-left corner.
                    path.move(to: CGPoint(x: inset + arm, y: height - inset))
                    path.addLine(to: CGPoint(x: inset, y: height - inset))
                    path.addLine(to: CGPoint(x: inset, y: height - inset - arm))
                }
                .stroke(Color.white.opacity(0.62), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws a sensor frame with aspect-fit letterboxing and places optional
/// composition guides over the actual image rectangle instead of the whole
/// viewport. This keeps capture framing accurate at any window size.
struct FittedSensorImage: View {
    let image: CGImage
    var showsGuides: Bool = false

    var body: some View {
        GeometryReader { proxy in
            let container = proxy.size
            let guideSize = fittedSize(in: container)
            ZStack {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                if showsGuides {
                    ViewfinderGuides()
                        .frame(width: guideSize.width, height: guideSize.height)
                }
            }
            .frame(width: container.width, height: container.height)
        }
        .accessibilityHidden(true)
    }

    private func fittedSize(in container: CGSize) -> CGSize {
        let imageAspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
        let containerAspect = container.width / max(container.height, 1)
        if imageAspect > containerAspect {
            return CGSize(width: container.width, height: container.width / imageAspect)
        }
        return CGSize(width: container.height * imageAspect, height: container.height)
    }
}

struct EmptyStatePanel: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.largeTitle.weight(.light))
                .foregroundStyle(AppTheme.secondaryText)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.text)
            Text(message)
                .font(.callout)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
