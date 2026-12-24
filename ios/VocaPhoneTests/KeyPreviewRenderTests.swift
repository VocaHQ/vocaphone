#if DEBUG
import Testing
import UIKit

/// Not an assertion suite: it writes the pressed-key preview to a PNG so the
/// balloon, its taper and the neck over the key can be looked at without
/// installing the keyboard on a device. Set VOCA_RENDER_DIR to collect them.
@MainActor
struct KeyPreviewRenderTests {
    @Test func renderPressedKeyPreview() throws {
        guard let directory = ProcessInfo.processInfo.environment["VOCA_RENDER_DIR"] else { return }

        let metrics = KeyboardMetrics.resolved(for: UITraitCollection {
            $0.verticalSizeClass = .regular
        })
        for (name, isDark) in [("preview-light", false), ("preview-dark", true)] {
            let palette = KeyboardPalette(isDark: isDark)
            let grid = KeyGridView(metrics: metrics, palette: palette)
            let canvas = UIView(
                frame: CGRect(x: 0, y: 0, width: 393, height: metrics.gridHeight + 60)
            )
            canvas.backgroundColor = palette.background
            grid.frame = CGRect(
                x: 0,
                y: 60,
                width: 393,
                height: metrics.gridHeight
            )
            canvas.addSubview(grid)
            canvas.layoutIfNeeded()

            // Press one key in the middle of the row and one against the left
            // edge, where the balloon is clamped and the neck sits off-centre.
            for letter in ["g", "q"] {
                guard let key = grid.keyViews.first(where: { $0.spec.cap == KeyCap.character(letter) })
                else { continue }
                key.isHighlighted = true
                grid.previewKeyForRendering(key)
            }
            canvas.layoutIfNeeded()

            // `drawHierarchy` renders nothing for a view that was never in a
            // window, which is every view in a unit test.
            let image = UIGraphicsImageRenderer(bounds: canvas.bounds).image { context in
                canvas.layer.render(in: context.cgContext)
            }
            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
            try #require(image.pngData()).write(to: url)
        }
    }

    /// The accent row over keys at both edges and in the middle, with the room
    /// above the keys the keyboard really has. Pink is what is off the keyboard.
    @Test func renderAccentRows() throws {
        guard let directory = ProcessInfo.processInfo.environment["VOCA_RENDER_DIR"] else { return }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 900))
        window.isHidden = false
        let shapes: [(name: String, width: CGFloat, compact: Bool, hand: OneHandedKeyboard)] = [
            ("portrait", 375, false, .off),
            ("left", 375, false, .left),
            ("right", 375, false, .right),
            ("landscape", 667, true, .off),
        ]
        for shape in shapes {
            let metrics = KeyboardMetrics.resolved(for: UITraitCollection {
                $0.verticalSizeClass = shape.compact ? .compact : .regular
            })
            let room: CGFloat = shape.compact ? 50 : 44
            let shots: [(KeyPlane, String)] = [
                (.letters, "e"), (.letters, "o"), (.letters, "a"), (.letters, "l"), (.letters, "n"),
                (.numbers, "0"), (.numbers, "$"), (.numbers, "."),
            ]
            let cell = CGSize(width: shape.width, height: metrics.gridHeight + room)
            let sheet = CGSize(width: cell.width * 2 + 10, height: (cell.height + 10) * 4)
            let image = UIGraphicsImageRenderer(size: sheet).image { context in
                UIColor.systemPink.setFill()
                context.fill(CGRect(origin: .zero, size: sheet))
                for (index, shot) in shots.enumerated() {
                    let palette = KeyboardPalette(isDark: index % 4 == 3)
                    let canvas = UIView(frame: CGRect(origin: .zero, size: cell))
                    canvas.backgroundColor = palette.background
                    canvas.clipsToBounds = true
                    let grid = KeyGridView(metrics: metrics, palette: palette)
                    grid.oneHandedSide = shape.hand
                    grid.plane = shot.0
                    if shot.1 == "." { grid.keyboardType = .URL }
                    grid.frame = CGRect(x: 0, y: room, width: cell.width, height: metrics.gridHeight)
                    canvas.addSubview(grid)
                    window.addSubview(canvas)
                    canvas.layoutIfNeeded()
                    if let key = grid.keyViews.first(where: { $0.spec.cap == .character(shot.1) }) {
                        key.isHighlighted = true
                        grid.showAccentRowForRendering(key)
                        grid.accentRowForRendering?.layer.removeAllAnimations()
                        canvas.layoutIfNeeded()
                    }
                    context.cgContext.saveGState()
                    context.cgContext.translateBy(
                        x: CGFloat(index % 2) * (cell.width + 10),
                        y: CGFloat(index / 2) * (cell.height + 10)
                    )
                    canvas.layer.render(in: context.cgContext)
                    context.cgContext.restoreGState()
                    canvas.removeFromSuperview()
                }
            }
            let url = URL(fileURLWithPath: directory).appendingPathComponent("accents-\(shape.name).png")
            try #require(image.pngData()).write(to: url)
        }
    }
}
#endif
