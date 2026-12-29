import AppKit
import SwiftUI

enum RunnerTheme {
    static let paper = adaptive(light: 0xFAF8F3, dark: 0x23211E)
    static let sidebar = adaptive(light: 0xF0ECE4, dark: 0x2B2824)
    static let surface = adaptive(light: 0xFFFDFA, dark: 0x2B2824)
    static let selection = adaptive(light: 0xE8E0D3, dark: 0x3C352E)
    static let line = adaptive(light: 0xE0D9CE, dark: 0x4A423A)
    static let ink = adaptive(light: 0x29251F, dark: 0xF1ECE3)
    static let muted = adaptive(light: 0x6B6258, dark: 0xB8ADA1)
    static let accent = adaptive(light: 0xA24A34, dark: 0xE89A7D)
    static let accentWash = adaptive(light: 0xF2E1D6, dark: 0x442D26)
    static let accentButton = Color(red: 0.61, green: 0.25, blue: 0.17)
    static let good = adaptive(light: 0x4D694C, dark: 0xAEC29D)
    static let busy = adaptive(light: 0x4B6283, dark: 0xAAC4E6)
    static let warning = adaptive(light: 0x8C5A20, dark: 0xE5B875)

    static func heading(_ size: CGFloat) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }

    static func panel(_ color: Color = surface, radius: CGFloat = 12) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(color)
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(line, lineWidth: 1) }
    }

    static func rule() -> some View {
        Rectangle().fill(line).frame(height: 1).accessibilityHidden(true)
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: Double((value >> 16) & 255) / 255,
                green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255,
                alpha: 1
            )
        })
    }
}

struct RunnerButtonStyle: ButtonStyle {
    enum Kind: Equatable {
        case primary, secondary, quiet, destructive
        case sidebarRow(selected: Bool)
    }

    let kind: Kind
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(label: configuration.label, pressed: configuration.isPressed, kind: kind, compact: compact)
    }

    private struct StyledButton<Label: View>: View {
        @Environment(\.isEnabled) private var enabled
        @StateObject private var pointer = ButtonPointer()

        let label: Label
        let pressed: Bool
        let kind: Kind
        let compact: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: compact ? 7 : 9)
            label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 9 : 13)
                .padding(.vertical, compact ? 6 : 8)
                .background { shape.fill(fill) }
                .overlay {
                    if kind == .secondary {
                        shape.strokeBorder(RunnerTheme.line, lineWidth: 1)
                    } else if kind == .sidebarRow(selected: true) {
                        shape.strokeBorder(RunnerTheme.accent.opacity(0.38), lineWidth: 1)
                    }
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.48)
                .onHover { pointer.inside = $0 }
        }

        private var foreground: Color {
            switch kind {
            case .primary: .white
            case .destructive: RunnerTheme.accent
            case .secondary, .quiet, .sidebarRow: RunnerTheme.ink
            }
        }

        private var fill: Color {
            let interacting = enabled && (pressed || pointer.inside)
            return switch kind {
            case .primary: RunnerTheme.accentButton.opacity(interacting ? 0.88 : 1)
            case .secondary: interacting ? RunnerTheme.sidebar : RunnerTheme.surface
            case .quiet: interacting ? RunnerTheme.selection.opacity(pressed ? 1 : 0.7) : .clear
            case .destructive: interacting ? RunnerTheme.accentWash : .clear
            case .sidebarRow(let selected):
                selected ? RunnerTheme.accentWash : interacting ? RunnerTheme.selection.opacity(0.60) : .clear
            }
        }
    }
}

@MainActor
private final class ButtonPointer: ObservableObject {
    @Published var inside = false
}
