import SwiftUI
import Testing
import UIKit

/// iOS keeps one keyboard process for many fields, so what a keyboard leaves
/// behind adds up. The root view and SwiftUI's hosting view outlive the
/// controller, and used to keep every view of the keyboard with them.
@MainActor
@Suite(.serialized)
struct KeyboardSurfaceMemoryTests {
    private final class Openings {
        weak var keys: UIView?
        weak var state: DictationSurfaceState?
    }

    /// One keyboard shown and gone: keys, and the strip in a view above them.
    private func open(in window: UIWindow) -> Openings {
        let seen = Openings()
        autoreleasepool {
            let controller = UIViewController()
            let root = UIInputView(frame: CGRect(x: 0, y: 0, width: 393, height: 270), inputViewStyle: .keyboard)
            let keys = KeyGridView(metrics: KeyboardMetrics.resolved(for: UITraitCollection(verticalSizeClass: .regular)), palette: KeyboardPalette(isDark: false))
            keys.frame = CGRect(x: 0, y: 54, width: 393, height: 216)
            root.addSubview(keys)
            let state = DictationSurfaceState()
            let host = UIHostingController(rootView: DictationSurfaceRoot(state: state))
            controller.addChild(host)
            host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 44)
            root.addSubview(host.view)
            controller.view = root
            window.rootViewController = controller
            window.layoutIfNeeded()
            seen.keys = keys
            seen.state = state
            window.rootViewController = nil
            host.letGo(ofKeyboardIn: root)
        }
        return seen
    }

    @Test func aClosedKeyboardLeavesNothingBehind() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 270))
        window.isHidden = false
        defer { window.isHidden = true }

        // The first few fill caches that are filled once.
        for _ in 0..<5 {
            _ = open(in: window)
            try await Task.sleep(for: .milliseconds(20))
        }
        let before = WritingCheckMemoryTests.footprint()
        let count = 20
        var openings: [Openings] = []
        for _ in 0..<count {
            openings.append(open(in: window))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(300))
        let growth = (WritingCheckMemoryTests.footprint() - before) / Double(count)

        let keyboards = openings.filter { $0.keys != nil }.count
        let states = openings.filter { $0.state != nil }.count
        #expect(keyboards <= 1, "\(keyboards) of \(count) keyboards still in memory")
        #expect(states <= 1, "\(states) of \(count) strips still in memory")
        #expect(growth < 0.5, "\(growth) MB for each opening")
    }
}
