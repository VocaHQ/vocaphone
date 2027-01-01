import Foundation

/// The skin tone the suggestion strip gives an emoji that has one. The system
/// emoji keyboard keeps its own choice and shares it with nobody, so this
/// keyboard asks once, in Settings › Keyboard.
enum EmojiSkinTone: String, CaseIterable, Sendable {
    case none, light, mediumLight, medium, mediumDark, dark

    private var modifier: Unicode.Scalar? {
        switch self {
        case .none: nil
        case .light: "\u{1F3FB}"
        case .mediumLight: "\u{1F3FC}"
        case .medium: "\u{1F3FD}"
        case .mediumDark: "\u{1F3FE}"
        case .dark: "\u{1F3FF}"
        }
    }

    var title: String {
        switch self {
        case .none: "Default 👍"
        case .light: "Light 👍🏻"
        case .mediumLight: "Medium light 👍🏼"
        case .medium: "Medium 👍🏽"
        case .mediumDark: "Medium dark 👍🏾"
        case .dark: "Dark 👍🏿"
        }
    }

    /// Family, dancers and wrestlers. Unicode 17 lets them take a tone, so a
    /// new iOS says they do, but older phones draw a coloured square beside them.
    private static let groups: Set<Unicode.Scalar> = ["\u{1F46A}", "\u{1F46F}", "\u{1F93C}"]

    /// `emoji` in this tone, or unchanged when it takes none. An emoji of two
    /// people is left alone: it would need a tone for each.
    func applied(to emoji: String) -> String {
        guard let modifier else { return emoji }
        let scalars = Array(emoji.unicodeScalars)
        guard scalars.filter(\.properties.isEmojiModifierBase).count == 1,
              !scalars.contains(where: Self.groups.contains),
              !scalars.contains(where: \.properties.isEmojiModifier)
        else { return emoji }
        var toned = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            toned.append(scalars[index])
            if scalars[index].properties.isEmojiModifierBase {
                toned.append(modifier)
                // The tone takes the variation selector's place: ☝️ → ☝🏽.
                if index + 1 < scalars.count, scalars[index + 1] == "\u{FE0F}" { index += 1 }
            }
            index += 1
        }
        return String(toned)
    }

    /// The emoji with its tone and variation selectors gone, for comparing.
    static func untoned(_ emoji: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in emoji.unicodeScalars where scalar != "\u{FE0F}" && !scalar.properties.isEmojiModifier {
            scalars.append(scalar)
        }
        return String(scalars)
    }
}
