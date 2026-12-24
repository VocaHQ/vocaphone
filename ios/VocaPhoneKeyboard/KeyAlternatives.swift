import UIKit

/// The accented characters a letter key offers on a long press.
///
/// Deliberately a small static map rather than a layout engine. A real
/// multilingual keyboard means per-language layouts, dead keys, transliteration
/// and input-method state; this is the ergonomic slice of that — typing "café"
/// or "Zoë" without leaving the letters plane — and it stops there.
enum KeyAlternatives {
    /// Lowercase forms, ordered by how often they are reached for in the
    /// languages that use the Latin script.
    private static let table: [Character: [String]] = [
        "a": ["á", "à", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["é", "è", "ê", "ë", "ē", "ė", "ę"],
        "i": ["í", "ì", "î", "ï", "ī"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ó", "ò", "ô", "ö", "õ", "ø", "œ", "ō"],
        "s": ["ß", "ś", "š"],
        "u": ["ú", "ù", "û", "ü", "ū"],
        "y": ["ý", "ÿ"],
        "z": ["ź", "ż", "ž"],
        // Cyrillic. Thirty-three letters against thirty-one keys, and these are
        // the two that iOS leaves off the grid: ё behind е, ъ behind ь. Both
        // are real letters rather than accents, so unlike the Latin rows above
        // this is not an ergonomic extra — it is the only way to type them.
        "е": ["ё"],
        "ь": ["ъ"],
        // Ukrainian. є and ї are letters and have their own keys; ґ is rare
        // enough that iOS puts it behind г, and so does this.
        "г": ["ґ"],
    ]

    /// Alternates on the numbers and symbols planes.
    ///
    /// The system keyboard offers these, and they are the ones people actually
    /// hunt for: a currency symbol, a proper dash, an inverted question mark.
    /// Without them the only way to type "€" is to leave vocaphone.
    private static let symbolTable: [Character: [String]] = [
        "-": ["–", "—", "•"],
        "/": ["\\"],
        "$": ["€", "£", "¥", "₹", "¢", "₽", "₩"],
        "&": ["§"],
        "\"": ["\u{201C}", "\u{201D}", "\u{201E}", "«", "»"],
        "'": ["\u{2018}", "\u{2019}", "\u{201A}"],
        "?": ["¿"],
        "!": ["¡"],
        "%": ["‰"],
        "=": ["≠", "≈"],
        "+": ["±"],
        ".": ["…"],
        "0": ["°"],
        "1": ["¹", "½", "¼"],
        "2": ["²"],
        "3": ["³", "¾"],
        "(": ["[", "{", "<"],
        ")": ["]", "}", ">"],
        "•": ["·", "◦"],
    ]

    /// The domains a full stop offers in a URL or email field.
    ///
    /// A small feature that gets used every day, and one of the few places a
    /// keyboard can save a person five taps by knowing what kind of field they
    /// are in.
    static let topLevelDomains = [".com", ".org", ".net", ".co.uk", ".io", ".dev"]

    /// Every option the popover should show for a key, the base character
    /// first.
    ///
    /// The base leads the list and is the initially highlighted option, so
    /// lifting a finger that never moved types exactly what the key says —
    /// the same contract an ordinary tap has.
    ///
    /// Returns an empty array when there is nothing to offer, which is how the
    /// grid decides whether to arm the long press at all.
    static func options(
        for base: String,
        shift: ShiftState,
        keyboardType: UIKeyboardType = .default
    ) -> [String] {
        guard base.count == 1, let key = base.lowercased().first else { return [] }

        // A full stop in a URL or email field means a domain is coming.
        if key == ".", isDomainField(keyboardType) {
            return [base] + topLevelDomains
        }
        if let symbols = symbolTable[key], table[key] == nil {
            // Symbols have no case, so shift changes nothing about them.
            return [base] + symbols
        }
        guard let accents = table[key] else { return [] }
        guard shift.isUppercase else { return [base] + accents }
        // "ß".uppercased() is "SS" — two characters, which is not something a
        // key can commit. Anything without a single-scalar uppercase form is
        // dropped for the shifted plane rather than typed as a digraph.
        let uppercased = accents
            .map { $0.uppercased() }
            .filter { $0.count == 1 }
        return [base.uppercased()] + uppercased
    }

    static func hasOptions(for base: String, keyboardType: UIKeyboardType = .default) -> Bool {
        guard base.count == 1, let key = base.lowercased().first else { return false }
        if key == ".", isDomainField(keyboardType) { return true }
        return table[key] != nil || symbolTable[key] != nil
    }

    static func isDomainField(_ keyboardType: UIKeyboardType) -> Bool {
        switch keyboardType {
        case .URL, .emailAddress, .webSearch: true
        default: false
        }
    }
}

/// Where a held key's alternatives stand.
///
/// The key's own character is always over the key, under the finger that is
/// holding it, and the rest run out from it to the side with room: right from
/// the left of the keyboard, left from the right. Centred on the key instead,
/// the row put its middle accent under the finger, and the smallest movement
/// of a hold meant for "a" typed "ä".
struct AccentRowLayout: Equatable {
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 5
    /// Wide enough for a fingertip, where there is room for it.
    static let preferredCellWidth: CGFloat = 40
    /// What cells give way to before the row starts using the other side of
    /// the key too: nine options on a 375 pt phone need about 34.
    static let minimumCellWidth: CGFloat = 30
    /// The same two for a row of domains, which are words rather than letters.
    static let preferredWordWidth: CGFloat = 56
    static let minimumWordWidth: CGFloat = 46
    private static let edgeMargin: CGFloat = 2

    /// In the grid's coordinates.
    let frame: CGRect
    let cellSize: CGSize
    /// The column each option stands in, left to right from zero.
    let columns: [Int]

    /// Options left to right from the first, at full size.
    static func natural(count: Int, cellHeight: CGFloat) -> AccentRowLayout {
        AccentRowLayout(
            frame: CGRect(
                origin: .zero,
                size: size(count: count, cell: CGSize(width: preferredCellWidth, height: cellHeight), inset: padding)
            ),
            cellSize: CGSize(width: preferredCellWidth, height: cellHeight),
            columns: Array(0..<max(count, 0))
        )
    }

    /// - Parameters:
    ///   - key: the held key, in the grid's coordinates.
    ///   - width: how wide the grid is.
    ///   - roomAbove: from the top of the key to the top of the keyboard.
    ///     Nothing can be drawn past that edge, so the row gives up height
    ///     rather than have its top cut off over the top row of keys.
    static func resolve(
        options: [String],
        key: CGRect,
        width: CGFloat,
        keyHeight: CGFloat,
        roomAbove: CGFloat
    ) -> AccentRowLayout {
        let others = max(options.count - 1, 0)
        let isWords = options.contains { $0.count > 1 }
        let preferred = isWords ? preferredWordWidth : preferredCellWidth
        let minimum = isWords ? minimumWordWidth : minimumCellWidth
        let left = edgeMargin + padding
        let right = max(width - edgeMargin - padding, left)

        /// How many cells of width `cell` fit past the base on each side.
        func room(_ cell: CGFloat) -> (base: CGFloat, left: Int, right: Int) {
            let base = min(max(key.midX, left + cell / 2), max(right - cell / 2, left + cell / 2))
            let step = cell + spacing
            // A hair of slack, so a row that fits exactly is not turned away
            // by the last bit of a division.
            return (
                base,
                max(Int(((base - cell / 2 - left) / step + 0.001).rounded(.down)), 0),
                max(Int(((right - base - cell / 2) / step + 0.001).rounded(.down)), 0)
            )
        }

        var cell = preferred
        var fit = room(cell)
        // To the right when it all fits there at full size, else to whichever
        // side has more room.
        let opensRight = fit.right >= others || (fit.left < others && right - key.midX >= key.midX - left)
        while cell > 16 {
            let main = opensRight ? fit.right : fit.left
            if main >= others || (cell <= minimum && fit.left + fit.right >= others) { break }
            cell -= 0.5
            fit = room(cell)
        }

        let main = min(opensRight ? fit.right : fit.left, others)
        // Whatever the open side cannot take stands on the other side of the
        // base, nearest first.
        let spill = others - main
        let baseColumn = opensRight ? spill : main
        let direction = opensRight ? 1 : -1
        let columns = options.indices.map { index in
            index <= main
                ? baseColumn + direction * index
                : baseColumn - direction * (index - main)
        }

        let full = keyHeight + 2 * padding
        let isRoomy = roomAbove - 1 >= full + 6
        let gap: CGFloat = isRoomy ? 6 : 2
        let height = isRoomy ? full : min(full, max(roomAbove - 1 - gap, 30))
        let inset: CGFloat = isRoomy ? padding : 3
        let cellSize = CGSize(width: cell, height: height - 2 * inset)
        let x = fit.base - cell / 2 - CGFloat(baseColumn) * (cell + spacing) - padding
        return AccentRowLayout(
            frame: CGRect(
                origin: CGPoint(x: x, y: max(key.minY - gap - height, key.minY - roomAbove + 1)),
                size: size(count: options.count, cell: cellSize, inset: inset)
            ),
            cellSize: cellSize,
            columns: columns
        )
    }

    private static func size(count: Int, cell: CGSize, inset: CGFloat) -> CGSize {
        let count = CGFloat(max(count, 1))
        return CGSize(
            width: count * cell.width + (count - 1) * spacing + 2 * padding,
            height: cell.height + 2 * inset
        )
    }

    /// Where an option is drawn, inside the row.
    func cellFrame(for option: Int) -> CGRect {
        CGRect(
            x: Self.padding + CGFloat(columns[option]) * (cellSize.width + Self.spacing),
            y: (frame.height - cellSize.height) / 2,
            width: cellSize.width,
            height: cellSize.height
        )
    }

    /// The option under `x`, inside the row. Past either end is the last one.
    func option(atX x: CGFloat) -> Int {
        let raw = Int(((x - Self.padding) / (cellSize.width + Self.spacing)).rounded(.down))
        return columns.firstIndex(of: min(max(raw, 0), columns.count - 1)) ?? 0
    }
}

/// The row of alternatives shown above a held letter key.
///
/// It draws itself in the key palette with the same continuous corners and the
/// same single restrained shadow as ``KeyPreviewView``, so a long press reads as
/// the preview growing rather than as a different piece of software arriving.
final class KeyAlternativesView: UIView {
    private(set) var options: [String] = []
    private(set) var highlightedIndex = 0

    private var labels: [UILabel] = []
    private var palette: KeyboardPalette
    private var metrics: KeyboardMetrics
    private var arrangement = AccentRowLayout.natural(count: 0, cellHeight: 0)

    /// How far the finger moves before the row follows it. A held finger is
    /// never quite still, and one resting near the edge of its key must not
    /// change the choice by breathing.
    static let movementSlop: CGFloat = 8
    /// Where the finger was when the row opened, until it moves past the slop.
    private var openX: CGFloat?

    init(palette: KeyboardPalette, metrics: KeyboardMetrics) {
        self.palette = palette
        self.metrics = metrics
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        // The row is announced by the key's custom actions, not by the popover:
        // VoiceOver never drives this gesture. See `KeyView.accessibility…`.
        isAccessibilityElement = false
        backgroundColor = palette.raisedKey
        layer.cornerRadius = metrics.cornerRadius + 5
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 3)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var optionHeight: CGFloat { metrics.keyHeight }

    func size(for options: [String]) -> CGSize {
        AccentRowLayout.natural(count: options.count, cellHeight: optionHeight).frame.size
    }

    /// Quick accents: the option selected when the row opens, kept until the
    /// finger moves into a different cell than the one it opened over.
    private var preselectedIndex: Int?
    private var openCell: Int?

    /// The index a held key opens on. The key's own character, unless Quick
    /// accents is on and the key is a letter with accents, then its main
    /// accent — the first after the base — so lifting where the finger landed
    /// types it. Symbols keep their own.
    static func initialIndex(for options: [String], quickAccents: Bool) -> Int {
        guard quickAccents, options.count > 1,
              options[0].count == 1, options[0].first?.isLetter == true,
              options[1].first?.isLetter == true
        else { return 0 }
        return 1
    }

    func show(
        _ options: [String],
        palette: KeyboardPalette,
        metrics: KeyboardMetrics,
        quickAccents: Bool = false,
        layout: AccentRowLayout? = nil
    ) {
        arrangement = layout ?? .natural(count: options.count, cellHeight: metrics.keyHeight)
        openX = nil
        self.palette = palette
        self.metrics = metrics
        self.options = options
        let initial = Self.initialIndex(for: options, quickAccents: quickAccents)
        highlightedIndex = initial
        preselectedIndex = initial == 0 ? nil : initial
        openCell = nil
        backgroundColor = palette.raisedKey
        layer.cornerRadius = metrics.cornerRadius + 5

        while labels.count < options.count {
            let label = UILabel()
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            label.layer.cornerRadius = metrics.cornerRadius
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            addSubview(label)
            labels.append(label)
        }
        for (index, label) in labels.enumerated() {
            label.isHidden = index >= options.count
            guard index < options.count else { continue }
            label.text = options[index]
            label.font = KeyFont.scaled(
                metrics.letterFontSize,
                maximum: metrics.letterFontSize + 4
            )
        }
        applyHighlight()
        setNeedsLayout()
    }

    /// Opens the row out of the key it was held on.
    ///
    /// Same reasoning as ``KeyPreviewView/appear(animated:)``: the system's
    /// accent row unfolds, and one that is simply *there* on the next frame
    /// reads as a menu rather than as the key opening up. Called after the
    /// frame has been set, so the growth is measured against the real size.
    func appear(animated: Bool) {
        layer.removeAllAnimations()
        isHidden = false
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            alpha = 1
            transform = .identity
            return
        }
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: bounds.height * 0.18)
            .scaledBy(x: 0.88, y: 0.64)
        UIView.animate(
            withDuration: 0.13,
            delay: 0,
            usingSpringWithDamping: 0.86,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.alpha = 1
            self.transform = .identity
        }
    }

    func disappear(animated: Bool) {
        layer.removeAllAnimations()
        let finish = {
            self.isHidden = true
            self.alpha = 1
            self.transform = .identity
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled, !isHidden else {
            finish()
            return
        }
        UIView.animate(
            withDuration: 0.1,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.alpha = 0
        } completion: { _ in
            finish()
        }
    }

    /// The finger is at `x` as the row opens. Nothing changes until it has
    /// moved ``movementSlop`` from there.
    func beginTracking(atX x: CGFloat) {
        openX = x
        if preselectedIndex != nil { openCell = arrangement.option(atX: x) }
    }

    /// Moves the selection to whichever option the finger is over, clamped to
    /// the ends so a finger dragged past the edge keeps the nearest option
    /// rather than losing the selection entirely.
    ///
    /// Returns whether the selection changed, so the caller can decide about
    /// feedback without re-reading state.
    @discardableResult
    func highlightOption(atX x: CGFloat) -> Bool {
        guard !options.isEmpty else { return false }
        if let openX {
            guard abs(x - openX) >= Self.movementSlop else { return false }
            self.openX = nil
        }
        let clamped = arrangement.option(atX: x)
        // A preselected accent stands while the finger stays in the cell it
        // opened over; moving into another cell picks that one as before.
        if preselectedIndex != nil {
            if openCell == nil { openCell = clamped }
            if clamped == openCell { return false }
            preselectedIndex = nil
        }
        guard clamped != highlightedIndex else { return false }
        highlightedIndex = clamped
        applyHighlight()
        return true
    }

    var highlightedOption: String? {
        guard options.indices.contains(highlightedIndex) else { return nil }
        return options[highlightedIndex]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, label) in labels.enumerated() where index < options.count {
            label.frame = arrangement.cellFrame(for: index)
        }
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: layer.cornerRadius
        ).cgPath
    }

    private func applyHighlight() {
        for (index, label) in labels.enumerated() where index < options.count {
            let isSelected = index == highlightedIndex
            label.backgroundColor = isSelected ? palette.accentKey : .clear
            label.textColor = isSelected
                ? ContrastMath.legibleLabel(on: palette.accentKey)
                : palette.keyForeground
        }
    }
}
