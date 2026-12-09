import AppKit
import SwiftUI

enum GoogleTone {
    case neutral
    case primary
    case connected
    case warning
    case error
}

enum GoogleTheme {
    static func canvas(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x131314 : 0xF8F9FA)
    }

    static func rail(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x1B1C1E : 0xF0F4F9)
    }

    static func surface(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x202124 : 0xFFFFFF)
    }

    static func surfaceTonal(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x282A2C : 0xE9EEF6)
    }

    static func surfaceHighest(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x333537 : 0xDDE3EA)
    }

    static func primary(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xA8C7FA : 0x0B57D0)
    }

    static func onPrimary(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x062E6F : 0xFFFFFF)
    }

    static func primaryContainer(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x004A77 : 0xD3E3FD)
    }

    static func onPrimaryContainer(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xC2E7FF : 0x041E49)
    }

    static func secondaryContainer(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x25374E : 0xE8F0FE)
    }

    static func onSecondaryContainer(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xA8C7FA : 0x0B57D0)
    }

    static func onSurface(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xE3E3E3 : 0x1F1F1F)
    }

    static func onSurfaceVariant(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xC4C7C5 : 0x444746)
    }

    static func outlineVariant(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0x444746 : 0xC4C7C5).opacity(scheme == .dark ? 0.72 : 0.6)
    }

    static func foreground(_ tone: GoogleTone, for scheme: ColorScheme) -> Color {
        switch tone {
        case .neutral: return onSurfaceVariant(for: scheme)
        case .primary: return onPrimaryContainer(for: scheme)
        case .connected: return hex(scheme == .dark ? 0x6DD58C : 0x146C2E)
        case .warning: return hex(scheme == .dark ? 0xFDD663 : 0xB06000)
        case .error: return hex(scheme == .dark ? 0xF2B8B5 : 0xB3261E)
        }
    }

    static func container(_ tone: GoogleTone, for scheme: ColorScheme) -> Color {
        switch tone {
        case .neutral: return surfaceTonal(for: scheme)
        case .primary: return primaryContainer(for: scheme)
        case .connected: return hex(scheme == .dark ? 0x0F5223 : 0xC4EED0)
        case .warning: return hex(scheme == .dark ? 0x563000 : 0xFEEFC3)
        case .error: return hex(scheme == .dark ? 0x8C1D18 : 0xF9DEDC)
        }
    }

    static func errorFill(for scheme: ColorScheme) -> Color {
        hex(scheme == .dark ? 0xB3261E : 0xB3261E)
    }

    static func avatarColor(for seed: String, scheme: ColorScheme) -> (bg: Color, fg: Color) {
        let lightPalette: [(UInt32, UInt32)] = [
            (0xD3E3FD, 0x041E49),
            (0xC4EED0, 0x072711),
            (0xFEEFC3, 0x3F2200),
            (0xF9DEDC, 0x410E0B),
            (0xE8DDF8, 0x2A1052),
            (0xC2E7FF, 0x001D35)
        ]
        let darkPalette: [(UInt32, UInt32)] = [
            (0x004A77, 0xC2E7FF),
            (0x0F5223, 0xC4EED0),
            (0x563000, 0xFEEFC3),
            (0x8C1D18, 0xF9DEDC),
            (0x4F378B, 0xEADDFF),
            (0x004D40, 0xB2DFDB)
        ]
        let hash = seed.unicodeScalars.reduce(5381) { (($0 << 5) &+ $0) &+ Int($1.value) }
        let palette = scheme == .dark ? darkPalette : lightPalette
        let pair = palette[abs(hash) % palette.count]
        return (hex(pair.0), hex(pair.1))
    }

    static func hex(_ value: UInt32) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

enum GoogleButtonRole {
    case filled
    case tonal
    case outlined
    case destructiveFilled
    case destructiveTonal
}

struct GooglePillButtonStyle: ButtonStyle {
    var role: GoogleButtonRole = .filled
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 13 : 13.5, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 13 : 18)
            .padding(.vertical, compact ? 7 : 9)
            .background(Capsule().fill(backgroundColor(pressed: configuration.isPressed)))
            .overlay {
                if role == .outlined {
                    Capsule().strokeBorder(GoogleTheme.outlineVariant(for: colorScheme), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: configuration.isPressed)
    }

    private var foregroundColor: Color {
        guard isEnabled else {
            return GoogleTheme.onSurfaceVariant(for: colorScheme).opacity(0.55)
        }
        switch role {
        case .filled:
            return GoogleTheme.onPrimary(for: colorScheme)
        case .tonal:
            return GoogleTheme.onPrimaryContainer(for: colorScheme)
        case .outlined:
            return GoogleTheme.primary(for: colorScheme)
        case .destructiveFilled:
            return .white
        case .destructiveTonal:
            return GoogleTheme.foreground(.error, for: colorScheme)
        }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        guard isEnabled else {
            return role == .outlined ? .clear : GoogleTheme.surfaceHighest(for: colorScheme).opacity(0.55)
        }
        let base: Color
        switch role {
        case .filled:
            base = GoogleTheme.primary(for: colorScheme)
        case .tonal:
            base = GoogleTheme.primaryContainer(for: colorScheme)
        case .outlined:
            base = pressed ? GoogleTheme.primary(for: colorScheme).opacity(0.08) : .clear
            return base
        case .destructiveFilled:
            base = GoogleTheme.errorFill(for: colorScheme)
        case .destructiveTonal:
            base = GoogleTheme.container(.error, for: colorScheme)
        }
        return base.opacity(pressed ? 0.82 : 1)
    }
}

struct GoogleCardModifier: ViewModifier {
    var tonal = false
    var prominent = false
    var cornerRadius: CGFloat = 20
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fill = tonal ? GoogleTheme.surfaceTonal(for: colorScheme) : GoogleTheme.surface(for: colorScheme)
        let border = prominent
            ? GoogleTheme.primary(for: colorScheme).opacity(0.45)
            : GoogleTheme.outlineVariant(for: colorScheme).opacity(tonal ? 0.35 : 0.7)
        content
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(border, lineWidth: prominent ? 1.5 : 1)
            }
            .shadow(
                color: colorScheme == .dark ? .clear : Color.black.opacity(prominent ? 0.06 : 0.03),
                radius: prominent ? 14 : 8,
                y: prominent ? 4 : 2
            )
    }
}

extension View {
    func googleCard(tonal: Bool = false, prominent: Bool = false, cornerRadius: CGFloat = 20) -> some View {
        modifier(GoogleCardModifier(tonal: tonal, prominent: prominent, cornerRadius: cornerRadius))
    }
}

struct GoogleStatusPill: View {
    let text: String
    var icon: String? = nil
    var showDot = true
    var tone: GoogleTone = .neutral
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fg = GoogleTheme.foreground(tone, for: colorScheme)
        let bg = GoogleTheme.container(tone, for: colorScheme)
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            } else if showDot {
                Circle()
                    .fill(fg)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(bg, in: Capsule())
    }
}

struct GoogleFilterChip: View {
    let title: String
    let selected: Bool
    var icon: String? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .accessibilityHidden(true)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected
                             ? GoogleTheme.onPrimaryContainer(for: colorScheme)
                             : GoogleTheme.onSurfaceVariant(for: colorScheme))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                selected ? GoogleTheme.primaryContainer(for: colorScheme) : GoogleTheme.surface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? Color.clear : GoogleTheme.outlineVariant(for: colorScheme),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct GoogleMonogramAvatar: View {
    let name: String
    var size: CGFloat = 38
    @Environment(\.colorScheme) private var colorScheme

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        if first.isLetter { return String(first).uppercased() }
        return "#"
    }

    var body: some View {
        let colors = GoogleTheme.avatarColor(for: name, scheme: colorScheme)
        ZStack {
            Circle().fill(colors.bg)
            if initial == "#" {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(colors.fg)
            } else {
                Text(initial)
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(colors.fg)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct GoogleIconBadge: View {
    let systemImage: String
    var tone: GoogleTone = .primary
    var size: CGFloat = 40
    var iconSize: CGFloat = 18
    var circular = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fg = GoogleTheme.foreground(tone, for: colorScheme)
        let bg = GoogleTheme.container(tone, for: colorScheme)
        Group {
            if circular {
                Circle().fill(bg)
            } else {
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(bg)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(fg)
        }
        .accessibilityHidden(true)
    }
}
