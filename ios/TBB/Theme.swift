import SwiftUI

/// Dark, rounded look taken from the reference screenshot: near-black canvas,
/// slightly lighter cards with a thin grey outline and large corner radii.
enum Theme {
    static let bg = Color(red: 0.102, green: 0.102, blue: 0.102)        // #1A1A1A
    static let card = Color(red: 0.133, green: 0.133, blue: 0.133)      // #222222
    static let cardRaised = Color(red: 0.165, green: 0.165, blue: 0.165) // #2A2A2A
    static let stroke = Color(red: 0.255, green: 0.255, blue: 0.255)    // #414141
    static let text = Color(red: 0.949, green: 0.949, blue: 0.949)      // #F2F2F2
    static let muted = Color(red: 0.62, green: 0.62, blue: 0.62)        // #9E9E9E
    static let accent = Color(red: 0.114, green: 0.608, blue: 0.941)    // #1D9BF0
    static let green = Color(red: 0.0, green: 0.729, blue: 0.486)       // #00BA7C
    static let amber = Color(red: 0.961, green: 0.651, blue: 0.137)     // #F5A623
    static let live = Color(red: 0.969, green: 0.773, blue: 0.267)     // #F7C544 status line: live
    static let busy = Color(red: 0.898, green: 0.329, blue: 0.318)     // #E55451 status line: updating / problem
    static let red = Color(red: 0.957, green: 0.129, blue: 0.180)       // #F4212E

    static let radius: CGFloat = 26
    static let smallRadius: CGFloat = 16
    static let pad: CGFloat = 16
}

struct CardModifier: ViewModifier {
    var highlighted = false
    func body(content: Content) -> some View {
        content
            .padding(Theme.pad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(highlighted ? Theme.accent : Theme.stroke, lineWidth: highlighted ? 1.5 : 1))
    }
}

extension View {
    func card(highlighted: Bool = false) -> some View { modifier(CardModifier(highlighted: highlighted)) }
}

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(color.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Theme.cardRaised.opacity(configuration.isPressed ? 0.6 : 1), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.stroke))
    }
}

struct Pill: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

extension DraftStatus {
    var color: Color {
        switch self {
        case .posted: return Theme.green
        case .dryRun: return Theme.accent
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
        Label(Fmt.compact(value), systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Theme.muted)
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.title3.weight(.bold))
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
    }
}
