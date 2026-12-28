import AppKit
import SwiftUI

/// Bounded pointer coordinates kept for compatibility with existing checks.
struct SurfacePointer: Equatable {
    var x: Double = 0
    var y: Double = 0

    static func normalized(location: CGPoint, size: CGSize) -> SurfacePointer {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              location.x.isFinite, location.y.isFinite else { return SurfacePointer() }
        return SurfacePointer(x: min(1, max(-1, Double(location.x / size.width * 2 - 1))),
                              y: min(1, max(-1, Double(location.y / size.height * 2 - 1))))
    }

    func offset(hovered: Bool, reducedMotion: Bool, active: Bool, editing: Bool) -> CGSize {
        guard hovered, !reducedMotion, active, !editing else { return .zero }
        return CGSize(width: x * 1.4, height: -2.2 + y * 0.7)
    }
}

/// Shared spring motion curves for crisp, fluid macOS interactions.
enum MBMotion {
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.86)
    static let smooth = Animation.spring(response: 0.34, dampingFraction: 0.88)
    static let gentle = Animation.easeOut(duration: 0.18)
}

/// Three-tier calm light surface hierarchy:
/// sidebar (#EDEDEF) → canvas (#F7F7F9) → crisp white card (#FFFFFF).
enum SurfacePalette {
    static let windowNSColor = NSColor(srgbRed: 247/255, green: 247/255, blue: 249/255, alpha: 1)
    static let window = Color(nsColor: windowNSColor)
    static let sidebar = Color(red: 237/255, green: 237/255, blue: 239/255)
    static let subSidebar = Color(red: 246/255, green: 246/255, blue: 248/255)
    static let card = Color(red: 255/255, green: 255/255, blue: 255/255)
    static let input = Color(red: 255/255, green: 255/255, blue: 255/255)
    static let subtleFill = Color.black.opacity(0.036)
    static let hoverFill = Color.black.opacity(0.05)
    static let activeSidebarFill = Color.black.opacity(0.085)
}

/// Shared color & typography tokens across every page and sheet.
enum Paint {
    static let background = SurfacePalette.window
    static let card = SurfacePalette.card
    static let input = SurfacePalette.input
    /// Primary ink (kept as `white` for source compatibility with earlier views).
    static let white = Color(red: 26/255, green: 26/255, blue: 28/255)
    static let ink = white
    static let secondary = Color(red: 112/255, green: 115/255, blue: 122/255)
    static let tertiary = Color(red: 152/255, green: 156/255, blue: 164/255)
    static let placeholder = Color(red: 158/255, green: 162/255, blue: 170/255)
    static let blue = Color(red: 10/255, green: 122/255, blue: 255/255)
    static let green = Color(red: 40/255, green: 167/255, blue: 96/255)
    static let amber = Color(red: 217/255, green: 130/255, blue: 24/255)
    static let red = Color(red: 217/255, green: 48/255, blue: 37/255)
    static let line = Color.black.opacity(0.07)
    static let strongLine = Color.black.opacity(0.11)
}

struct WindowBackdrop: View {
    var body: some View { SurfacePalette.window.allowsHitTesting(false) }
}

/// Crisp white surface card with subtle hover polish and concentric radius.
private struct FloatingSurface: ViewModifier {
    var editing = false
    var interactive = false
    var radius: CGFloat = 12
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let lifted = interactive && hovered
        content
            .background(SurfacePalette.card, in: shape)
            .overlay {
                shape.strokeBorder(
                    editing
                        ? Paint.blue.opacity(0.45)
                        : Color.black.opacity(contrast == .increased ? 0.35 : (lifted ? 0.13 : 0.07)),
                    lineWidth: editing ? 1.2 : 0.75
                )
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(lifted ? 0.055 : 0.022), radius: lifted ? 8 : 3, x: 0, y: lifted ? 3 : 1)
            .offset(y: lifted && !reduceMotion ? -1 : 0)
            .animation(reduceMotion ? nil : MBMotion.gentle, value: lifted)
            .onHover { isOver in
                if interactive && hovered != isOver { hovered = isOver }
            }
    }
}

extension View {
    func floatingSurface(editing: Bool = false) -> some View {
        modifier(FloatingSurface(editing: editing, interactive: false, radius: 12))
    }

    func cardSurface(radius: CGFloat = 12, editing: Bool = false, interactive: Bool = false) -> some View {
        modifier(FloatingSurface(editing: editing, interactive: interactive, radius: radius))
    }
}

// MARK: - Photorealistic iPod Series Renders & App Brand Icon

enum IPodVisualModel: String, CaseIterable, Identifiable {
    case classic = "Classic"
    case video = "Video"
    case nano = "nano"

    var id: String { rawValue }

    var resourceName: String {
        switch self {
        case .classic: return "ipod-classic"
        case .video: return "ipod-video"
        case .nano: return "ipod-nano"
        }
    }

    var caption: String {
        switch self {
        case .classic: return "iPod classic"
        case .video: return "iPod Video"
        case .nano: return "iPod nano"
        }
    }

    static func matching(profileID: String?) -> IPodVisualModel {
        guard let id = profileID?.lowercased() else { return .classic }
        if id.contains("video") { return .video }
        if id.contains("nano") { return .nano }
        return .classic
    }
}

enum MBResourceImages {
    private static var cache: [String: NSImage] = [:]

    static func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            cache[name] = img
            return img
        }
        return nil
    }
}

struct IPodRenderView: View {
    let model: IPodVisualModel
    var height: CGFloat = 104

    var body: some View {
        Group {
            if let nsImage = MBResourceImages.image(named: model.resourceName) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(height: height)
                    .blendMode(.multiply)
            } else {
                Image(systemName: "ipod")
                    .font(.system(size: height * 0.45, weight: .light))
                    .foregroundStyle(Paint.secondary)
                    .frame(width: height * 0.65, height: height)
            }
        }
        .accessibilityLabel(model.caption)
    }
}

struct AppBrandBadge: View {
    var size: CGFloat = 24

    var body: some View {
        Group {
            if let nsImage = MBResourceImages.image(named: "MusicBridgeIcon") {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            } else {
                Image(systemName: "hifispeaker.2")
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .frame(width: size, height: size)
            }
        }
    }
}

/// Section heading with a quiet linear SF Symbol and 14.5pt semibold title.
struct MBSectionHeading: View {
    let icon: String
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Paint.secondary)
                .frame(width: 17, alignment: .center)
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Paint.ink)
            if let detail, !detail.isEmpty {
                Spacer(minLength: 8)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Subtle hairline divider inset to match grouped form cards.
struct MBHairline: View {
    var inset: CGFloat = 18
    var body: some View {
        Rectangle()
            .fill(Paint.line)
            .frame(height: 0.75)
            .padding(.horizontal, inset)
    }
}

/// Two-column form row: left title + optional concise subtitle, right control.
struct MBFormRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    var destructive: Bool = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(destructive ? Paint.red : Paint.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Paint.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }
}

/// Compact key-value row for read-only metadata.
struct MBKeyValueRow: View {
    let label: String
    let value: String
    var valueColor: Color = Paint.secondary
    var monospaced: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Paint.ink)
            Spacer(minLength: 12)
            Text(value)
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }
}

/// Semantic status badge pill with dot + concise label.
struct MBStatusPill: View {
    enum Tone { case neutral, success, active, warning, danger }
    let text: String
    let tone: Tone

    private var color: Color {
        switch tone {
        case .neutral: return Paint.secondary
        case .success: return Paint.green
        case .active: return Paint.blue
        case .warning: return Paint.amber
        case .danger: return Paint.red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tone == .neutral ? Paint.secondary : color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.10), in: Capsule())
    }
}

/// Primary accent button: crisp macOS blue, concentric 8pt radius, tactile 0.96 press.
struct MBPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 34
    var horizontalPadding: CGFloat = 16
    var cornerRadius: CGFloat = 8
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(enabled ? Color.white : Paint.tertiary)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(enabled ? Paint.blue.opacity(configuration.isPressed ? 0.84 : 1) : Color.black.opacity(0.06))
            )
            .scaleEffect(enabled && configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : MBMotion.snappy, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Secondary hairline button matching crisp white bordered controls.
struct MBSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    var horizontalPadding: CGFloat = 12
    var destructive: Bool = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(enabled ? (destructive ? Paint.red : Paint.ink) : Paint.tertiary)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? Color.black.opacity(0.045) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        destructive && enabled ? Paint.red.opacity(0.32) : Color.black.opacity(enabled ? 0.13 : 0.07),
                        lineWidth: 0.75
                    )
            )
            .scaleEffect(enabled && configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : MBMotion.snappy, value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
