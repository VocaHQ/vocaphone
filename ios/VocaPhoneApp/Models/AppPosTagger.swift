import Foundation

extension PosTagger {
    /// The app's one tagger, read on first use and kept: reading it parses
    /// 1.9 MB, which every dictation that needed it paid again.
    ///
    /// Declared in the app target so that the keyboard extension cannot use
    /// it. The extension is short of memory and reads its own with
    /// ``bundled(_:)`` only when a check needs it.
    static let appShared: PosTagger? = bundled()
}
