import SwiftUI

/// The look: pure black, frosted-glass cards with a hairline white border, big white
/// headlines whose second half is grey, small letter-spaced labels and a white pill
/// as the main action. Every tappable thing is at least 44 pt; main buttons are 56.
enum Theme {
    static let bg = Color.black
    static let text = Color.white
    static let muted = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.35)
    static let glass = Color.white.opacity(0.05)
    static let glassRaised = Color.white.opacity(0.09)
    static let hairline = Color.white.opacity(0.10)
    static let stroke = Color.white.opacity(0.14)

    static let accent = Color.white
    static let green = Color(red: 0.0, green: 0.729, blue: 0.486)       // #00BA7C
    static let amber = Color(red: 0.969, green: 0.773, blue: 0.267)     // #F7C544
    static let live = amber                                             // status line: live
    static let busy = Color(red: 0.898, green: 0.329, blue: 0.318)      // #E55451 status line: updating / problem
    static let red = busy

    static let radius: CGFloat = 22
    static let smallRadius: CGFloat = 16
    static let pad: CGFloat = 16
    static let side: CGFloat = 20
}

// MARK: - Surfaces

struct GlassModifier: ViewModifier {
    var radius: CGFloat = Theme.radius
    var padding: CGFloat? = Theme.pad
    var highlighted = false
    func body(content: Content) -> some View {
        content
            .padding(padding ?? 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.glass, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(.ultraThinMaterial.opacity(0.25), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlighted ? Color.white.opacity(0.9) : Theme.hairline, lineWidth: highlighted ? 1.5 : 1))
    }
}

extension View {
    func glass(radius: CGFloat = Theme.radius, padding: CGFloat? = Theme.pad, highlighted: Bool = false) -> some View {
        modifier(GlassModifier(radius: radius, padding: padding, highlighted: highlighted))
    }
    /// Old name kept so smaller views read the same.
    func card(highlighted: Bool = false) -> some View { glass(highlighted: highlighted) }
}

// MARK: - Type

/// "2 WAITING · 2 OF 24 POSTED TODAY"
struct Eyebrow: View {
    var text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .medium))
            .tracking(2)
            .foregroundStyle(Color.white.opacity(0.6))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A big headline whose second part is grey: "Up next" "at 4:15 PM".
struct Headline: View {
    var lead: String
    var tail: String = ""
    var body: some View {
        (Text(lead).foregroundColor(Theme.text) + Text(tail.isEmpty ? "" : " " + tail).foregroundColor(Color.white.opacity(0.45)))
            .font(.system(size: 32, weight: .bold))
            .tracking(-0.6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SectionLabel: View {
    var text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .medium))
            .tracking(2)
            .foregroundStyle(Color.white.opacity(0.6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 6)
    }
}

// MARK: - Buttons

/// The white pill: the one main action on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.white.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A glass pill for the second choice next to the white one ("Skip").
struct SecondaryButtonStyle: ButtonStyle {
    var fill = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Theme.text.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 22)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 56)
            .background(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
    }
}

/// A 44 pt round glass button holding one symbol.
struct CircleIcon: View {
    var symbol: String
    var label: String
    var size: CGFloat = 44
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: size, height: size)
                .background(Theme.glass, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A 52 by 32 switch: white with a black knob when on, glass when off.
struct GlassToggle: View {
    @Binding var isOn: Bool
    var label: String
    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.25)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Color.white : Color.white.opacity(0.08))
                    .overlay(Capsule().strokeBorder(isOn ? Color.clear : Color.white.opacity(0.2)))
                Circle()
                    .fill(isOn ? Color.black : Color.white.opacity(0.6))
                    .frame(width: isOn ? 26 : 24, height: isOn ? 26 : 24)
                    .padding(3)
            }
            .frame(width: 52, height: 32)
            .frame(minWidth: 52, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

/// A row with a title, an optional subtitle and - / + buttons.
struct StepperRow: View {
    var title: String
    var subtitle: String?
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 8)
            roundButton("minus", "Less") { value = max(range.lowerBound, value - step) }
                .disabled(value <= range.lowerBound)
            roundButton("plus", "More") { value = min(range.upperBound, value + step) }
                .disabled(value >= range.upperBound)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(minHeight: 60)
        .accessibilityElement(children: .contain)
    }

    private func roundButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .overlay(Circle().strokeBorder(Theme.stroke))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text)
        .accessibilityLabel("\(label): \(title)")
    }
}

/// A row with a title and a switch, 56 pt high.
struct ToggleRow: View {
    var title: String
    var subtitle: String?
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 8)
            GlassToggle(isOn: $isOn, label: title)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.spring(duration: 0.25)) { isOn.toggle() } }
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.leading, 16) }
}

/// A text field in a glass box, 56 pt high.
struct GlassField: View {
    var placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var plain = false
    var axis: Axis = .horizontal
    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.faint), axis: axis)
            .font(.system(size: 17))
            .foregroundStyle(Theme.text)
            .keyboardType(keyboard)
            .textInputAutocapitalization(plain ? .never : .sentences)
            .autocorrectionDisabled(plain)
            .lineLimit(axis == .vertical ? 2...6 : 1...1)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(minHeight: 56)
            .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// A small rounded label: "Quote tweets", "3 of 5 today".
struct Chip: View {
    var text: String
    var color: Color = Theme.text
    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.glass, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.stroke))
    }
}

/// Old name used by a few rows.
struct Pill: View {
    var text: String
    var color: Color
    var body: some View { Chip(text: text, color: color) }
}

extension DraftStatus {
    var color: Color {
        switch self {
        case .posted: return Theme.green
        case .dryRun: return Theme.muted
        case .failed: return Theme.red
        case .pending, .approved, .posting: return Theme.amber
        case .skipped, .expired: return Theme.muted
        }
    }
}

struct Metric: View {
    var symbol: String
    var value: Int
    var body: some View {
        // Icon and number side by side on one line; never wraps.
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 13))
            Text(Fmt.compact(value)).font(.system(size: 14).monospacedDigit())
        }
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(Theme.muted)
    }
}
