import AppKit
import CoreText
import SwiftUI

/// TeamsWatcher's look, shared with the Stories app: indigo-to-violet accent, Plus Jakarta Sans,
/// soft panels with a hairline border, pill buttons. Light first; every colour has a dark twin.
enum Theme {
    // MARK: Colours (light, dark)
    static let bg = dynamic(0xF5F6FA, 0x0F1420)
    static let panel = dynamic(0xFFFFFF, 0x1B2234)
    static let panel2 = dynamic(0xEEF1F6, 0x232C42)
    static let line = dynamic(0xDDE2EC, 0x2C3650)
    static let text = dynamic(0x141A29, 0xE8ECF5)
    static let muted = dynamic(0x505A71, 0x9AA5BD)
    static let dim = dynamic(0x78819A, 0x6B7690)
    static let accent = dynamic(0x5B5BD6, 0x6366F1)
    static let accent2 = dynamic(0x7C4DDB, 0x8B5CF6)
    /// Accent for text and icons on a light or soft background (more contrast than `accent`).
    static let accentText = dynamic(0x4338CA, 0xA5B4FC)
    static let accentSoft = dynamic(0x5B5BD6, 0x6366F1, lightAlpha: 0.12, darkAlpha: 0.16)
    static let green = Color(hex: 0x22C55E)
    static let amber = Color(hex: 0xF59E0B)
    static let red = Color(hex: 0xEF4444)
    static let goodText = dynamic(0x15803D, 0x86EFAC)
    static let warnText = dynamic(0xB45309, 0xFCD34D)
    static let badText = dynamic(0xB91C1C, 0xFCA5A5)

    // MARK: Text size (⌘+ / ⌘− / ⌘0, saved between launches)

    static let scaleKey = "textScale"
    static let scaleSteps: [CGFloat] = [0.85, 0.92, 1, 1.1, 1.2, 1.32, 1.45, 1.6]

    static var scale: CGFloat {
        let value = UserDefaults.standard.double(forKey: scaleKey)
        return value > 0 ? CGFloat(value) : 1
    }

    /// One step bigger (+1), smaller (−1), or back to normal (0).
    static func stepScale(_ direction: Int) {
        let now = scale
        let next: CGFloat
        if direction == 0 {
            next = 1
        } else if direction > 0 {
            next = scaleSteps.first { $0 > now + 0.001 } ?? scaleSteps.last!
        } else {
            next = scaleSteps.last { $0 < now - 0.001 } ?? scaleSteps.first!
        }
        UserDefaults.standard.set(Double(next), forKey: scaleKey)
    }

    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)
    static let radius: CGFloat = 14

    private static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1,
                                darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    // MARK: Type

    static let fontFamily = "Plus Jakarta Sans"

    /// Registers the bundled Plus Jakarta Sans (SIL OFL) for this process. Without it, text falls
    /// back to the system font: nothing breaks.
    static func registerFonts() {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Fonts/PlusJakartaSans.ttf"),
              FileManager.default.fileExists(atPath: url.path) else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}

extension Font {
    /// The app's type scale. Titles are in Plus Jakarta Sans, as in Stories; everything you read
    /// (body, labels, captions) stays in the system font, which is easier on the eyes at small sizes.
    /// All of it follows the text size (⌘+ / ⌘− / ⌘0).
    static func ui(_ style: Font.TextStyle) -> Font {
        let k = Theme.scale
        switch style {
        case .largeTitle: return Font.custom(Theme.fontFamily, size: 28 * k).weight(.heavy)
        case .title: return Font.custom(Theme.fontFamily, size: 23 * k).weight(.bold)
        case .title2: return Font.custom(Theme.fontFamily, size: 18 * k).weight(.bold)
        case .title3: return Font.custom(Theme.fontFamily, size: 15.5 * k).weight(.semibold)
        default:
            if k == 1 { return Font.system(style) }
            // macOS's sizes for the text styles, scaled.
            switch style {
            case .headline: return .system(size: 13 * k, weight: .bold)
            case .callout: return .system(size: 12 * k)
            case .subheadline: return .system(size: 11 * k)
            case .footnote, .caption, .caption2: return .system(size: 10 * k)
            default: return .system(size: 13 * k)
            }
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: - Building blocks

extension View {
    /// The app's font and accent for a window's content; redrawn when the text size changes.
    func themed() -> some View {
        ThemedRoot(content: self)
    }

    /// A white (dark: slate) panel with a hairline border and rounded corners.
    func panel(padding: CGFloat = 14, radius: CGFloat = Theme.radius) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line))
            .shadow(color: Color.black.opacity(0.04), radius: 1, y: 1)
    }

    /// The tinted hero card (the "Continue listening" card in Stories): a soft accent wash from the
    /// top-left corner over a panel, with a coloured glow underneath.
    func heroCard(tint: Color = Theme.accent) -> some View {
        self.padding(24)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.panel)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(RadialGradient(colors: [tint.opacity(0.22), tint.opacity(0.07), .clear],
                                             center: .topLeading, startRadius: 0, endRadius: 700))
                })
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.line))
            .shadow(color: tint.opacity(0.18), radius: 24, y: 14)
    }

    /// A small rounded label: "Tela", "from email", "3".
    func pill(_ tint: Color? = nil) -> some View {
        self.font(.ui(.caption).weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundColor(tint.map { $0 } ?? Theme.muted)
            .background(Capsule().fill(tint.map { $0.opacity(0.12) } ?? Theme.panel2))
    }
}

/// A window's content with the app's font and accent. Changing the text size rebuilds it, so every
/// font is worked out again at the new size.
struct ThemedRoot<Content: View>: View {
    let content: Content
    @AppStorage(Theme.scaleKey) private var scale = 1.0

    var body: some View {
        content
            .font(.ui(.body))
            .tint(Theme.accent)
            .accentColor(Theme.accent)
            .id(scale)
    }
}

/// Section heading in the Stories style: bold, tight, with a count and a chevron when it opens more.
struct SectionHeader: View {
    let title: String
    var count: Int? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.custom(Theme.fontFamily, size: 18 * Theme.scale).weight(.heavy)).tracking(-0.3)
            if let count { Text("\(count)").font(.ui(.callout)).foregroundColor(Theme.dim) }
            if let action {
                Button(action: action) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                        .foregroundColor(Theme.dim)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A pill button: the gradient one for the main action, a soft one for the rest.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, ghost, quiet }
    var kind: Kind = .ghost
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(large ? .body : .callout).weight(.bold))
            .padding(.horizontal, large ? 22 : 14)
            .frame(minHeight: large ? 40 : 28)
            .foregroundColor(kind == .primary ? .white : (kind == .quiet ? Theme.accentText : Theme.text))
            .background(background)
            .overlay(Capsule().strokeBorder(kind == .ghost ? Theme.line : .clear))
            .shadow(color: kind == .primary ? Theme.accent.opacity(0.45) : .clear, radius: 10, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .contentShape(Capsule())
    }

    @ViewBuilder private var background: some View {
        switch kind {
        case .primary: Capsule().fill(Theme.gradient)
        case .ghost: Capsule().fill(Theme.panel)
        case .quiet: Capsule().fill(Theme.accentSoft)
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static var pillPrimary: PillButtonStyle { PillButtonStyle(kind: .primary) }
    static var pillQuiet: PillButtonStyle { PillButtonStyle(kind: .quiet) }
}

// MARK: - Dates

/// Due dates as people say them. They're stored as "2026-12-28"; anything else ("next week", as it was
/// said on the call) is shown as it is.
enum DueText {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(format)
        return f
    }
    private static let weekday = formatter("EEEE")
    private static let monthDay = formatter("MMMd")
    private static let monthDayYear = formatter("yMMMd")

    /// "Today", "Tomorrow", "Yesterday", "Monday" (within the week), else "Dec 28".
    static func short(_ value: String, now: Date = Date()) -> String {
        guard let date = DigestModel.parseDay(value) else { return value }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...6: return weekday.string(from: date)
        default: return day(value, now: now)
        }
    }

    /// "Due today", "Due Monday", "Due Dec 28", "Due next week".
    static func label(_ value: String, now: Date = Date()) -> String {
        let text = short(value, now: now)
        return "Due " + (["Today", "Tomorrow", "Yesterday"].contains(text) ? text.lowercased() : text)
    }

    /// "Dec 28", with the year when it's far off: for text that's read on another day.
    static func day(_ value: String, now: Date = Date()) -> String {
        guard let date = DigestModel.parseDay(value) else { return value }
        return (abs(date.timeIntervalSince(now)) < 270 * 86400 ? monthDay : monthDayYear).string(from: date)
    }
}
