import SwiftUI
import Testing
import UIKit

/// Every button on the keyboard's strip and panels, laid out for real at the
/// widths and in the states it ships in, and measured: none is squeezed, all
/// answer to a thumb, and none moves when the state changes.
@MainActor
struct SurfaceButtonLayoutTests {
    nonisolated private static let widths: [CGFloat] = [320, 375, 393, 430]
    private static let longWords = ["internationalisation", "correspondingly", "misunderstandings"]
        .map { TypingCandidate(text: $0, kind: .completion) }

    private final class Frames { var all: [String: CGRect] = [:] }

    /// The surface in a window, as the keyboard hosts it, and where each
    /// control's touch area landed.
    private func frames(
        width: CGFloat,
        landscape: Bool = false,
        height: CGFloat? = nil,
        _ configure: (DictationSurfaceState) -> Void
    ) throws -> [String: CGRect] {
        let state = DictationSurfaceState()
        state.usesCompactControls = true
        configure(state)
        let traits = UITraitCollection { $0.verticalSizeClass = landscape ? .compact : .regular }
        let bar = DictationBarMetrics.resolved(for: traits)
        let found = Frames()
        let surface = DictationSurfaceView(state: state)
            .environment(\.verticalSizeClass, landscape ? .compact : .regular)
            .environment(\.stripProbe) { found.all[$0] = $1 }
        let host = UIHostingController(rootView: surface)
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height ?? bar.stripHeight))
        window.rootViewController = host
        window.isHidden = false
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))   // past the springs
        host.view.layoutIfNeeded()
        try #require(!found.all.isEmpty)
        return found.all
    }

    private func control(_ name: String, in all: [String: CGRect]) throws -> CGRect {
        try #require(all[name], "no \(name) in \(all.keys.sorted())")
    }

    private func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    private func isThumbSized(_ frame: CGRect, height: CGFloat) -> Bool {
        frame.width >= 43.9 && frame.height >= height - 0.1
    }

    @Test(arguments: widths) func stripButtonsAreNeverSqueezed(width: CGFloat) throws {
        for landscape in [false, true] {
            let strip = SurfaceStripMetrics(isCompactHeight: landscape)
            for candidates in [[], Self.longWords, [TypingCandidate(text: "Paste", kind: .paste)]] {
                let all = try frames(width: width, landscape: landscape) {
                    $0.hasTypedThisSession = true
                    $0.showsWritingButton = true
                    $0.favouriteLanguageLabel = "EN"
                    $0.primaryLabel = "Dictate"
                    $0.candidates = candidates
                }
                for label in ["More", "Writing check", "Favourite language", "Action"] {
                    let frame = try control(label, in: all)
                    #expect(isThumbSized(frame, height: strip.height), "\(label) \(frame) at \(width)")
                    #expect(frame.minX >= 0 && frame.maxX <= width, "\(label) \(frame) at \(width)")
                }
                // Nothing overlaps its neighbour.
                let row = all.values.sorted { $0.minX < $1.minX }
                for (left, right) in zip(row, row.dropFirst()) {
                    #expect(left.maxX <= right.minX + 0.5, "\(all) at \(width)")
                }
            }
        }
    }

    /// The microphone does not move or shrink as suggestions, a notice or an
    /// error come and go, and Finish stands where it stood.
    @Test(arguments: widths) func theVoiceButtonStandsStill(width: CGFloat) throws {
        let typing = try control("Action", in: frames(width: width) {
            $0.hasTypedThisSession = true
            $0.primaryLabel = "Dictate"
        })
        let suggesting = try control("Action", in: frames(width: width) {
            $0.hasTypedThisSession = true
            $0.primaryLabel = "Dictate"
            $0.candidates = Self.longWords
        })
        let notice = try control("Action", in: frames(width: width) {
            $0.hasTypedThisSession = true
            $0.primaryLabel = "Dictate"
            $0.showNotice("Starting with Quick Dictation, which takes a moment the first time", action: .init(title: "Undo") {})
        })
        #expect(isSame(suggesting, typing), "\(suggesting) \(typing)")
        #expect(isSame(notice, typing), "\(notice) \(typing)")
        for state in [SessionState.recording, .transcribing, .serverUnavailable] {
            let session = try frames(width: width, height: 249) {
                $0.state = state
                $0.primaryLabel = "Finish"
                $0.primarySymbol = "arrow.clockwise"
                if state == .serverUnavailable { $0.centerMessage = String(repeating: "The gateway did not answer. ", count: 6) }
            }
            let finish = try control("Action", in: session)
            let cancel = try control("Cancel", in: session)
            #expect(isThumbSized(finish, height: 44) && isThumbSized(cancel, height: 44))
            #expect(abs(finish.midX - typing.midX) < 0.5)
        }
    }

    @Test(arguments: widths) func theMenusButtonsAreThumbSized(width: CGFloat) throws {
        let strip = SurfaceStripMetrics(isCompactHeight: false)
        let all = try frames(width: width, height: 249) { $0.present(.dashboard) }
        for label in ["More", "Language", "Style", "Settings"] {
            let frame = try control(label, in: all)
            #expect(isThumbSized(frame, height: strip.height), "\(label) \(frame) at \(width)")
            #expect(frame.minX >= 0 && frame.maxX <= width, "\(label) \(frame) at \(width)")
        }
    }
}

/// Paste is the system's control and still one shape with our own.
@MainActor
struct SystemPasteControlTests {
    /// Too large a label for the height is a blank box on the phone.
    @Test func theLabelFitsTheHeightItIsGiven() {
        #expect(PasteControlHost.labelSize(forHeight: 44) == .large)
        #expect(PasteControlHost.labelSize(forHeight: 39) == .medium)
        #expect(PasteControlHost.labelSize(forHeight: 37) == .small)
        #expect(PasteControlHost.labelSize(forHeight: 36) == .extraSmall)
        for compact in [false, true] {
            #expect(SurfaceStripMetrics(isCompactHeight: compact).controlHeight - 1 >= 36)
        }
    }

    @Test func itFillsItsFrameAndTakesItsColours() throws {
        for isDark in [false, true] {
            let palette = KeyboardPalette(isDark: isDark)
            let host = PasteControlHost()
            host.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            host.show(.iconOnly, foreground: palette.keyForeground, background: palette.opaqueKey, height: 44)
            host.layoutIfNeeded()
            let control = try #require(host.control)
            #expect(control.frame == host.bounds)
            #expect(control.target === host)
            #expect(control.configuration.cornerStyle == .capsule)
            #expect(control.configuration.baseBackgroundColor == palette.opaqueKey)
            #expect(palette.opaqueKey.cgColor.alpha == 1)
            // Same colours, same control: a redraw must not swap it mid-tap.
            host.show(.iconOnly, foreground: palette.keyForeground, background: palette.opaqueKey, height: 44)
            #expect(host.control === control)
        }
    }
}
