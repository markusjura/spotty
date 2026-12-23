import XCTest
@testable import Spotty

final class MarkTests: XCTestCase {
    /// A mark dragged through `points`, one every `interval` seconds.
    private func mark(_ tool: DrawingTool, _ points: [CGPoint], shift: Bool = false,
                      style: ToolStyle = ToolStyle(color: .annotationRed, width: 4), interval: TimeInterval = 0.01) -> Mark {
        var mark = Mark(tool: tool, at: points[0], style: style, time: 0)
        for (index, point) in points.enumerated().dropFirst() { mark.add(point, at: Double(index) * interval) }
        mark.isConstrained = shift
        mark.finish()
        return mark
    }

    func testDashLengthZeroDrawsDots() {
        var dashed = ToolStyle(color: .annotationRed, width: 4, stroke: .dashed)
        XCTAssertEqual(mark(.pen, [.zero, CGPoint(x: 100, y: 0)], style: dashed).paint.dash, [8, 10], "The dash at the default length")
        dashed.strokeOptions.dashLength = 0
        XCTAssertEqual(mark(.pen, [.zero, CGPoint(x: 100, y: 0)], style: dashed).paint.dash, [0, 8], "Round caps turn zero-length dashes into dots")
        XCTAssertEqual(mark(.rectangle, [.zero, CGPoint(x: 100, y: 50)], style: dashed).paint.dash, [0, 8])
        XCTAssertEqual(mark(.pen, [.zero, CGPoint(x: 100, y: 0)]).paint.dash, [], "Solid strokes have no dashes")
    }

    func testInkThinsFastStrokesAndTapersTheEnds() {
        var ink = ToolStyle(color: .annotationRed, width: 10, stroke: .ink)
        ink.strokeOptions.thinning = 80
        ink.strokeOptions.taper = 0
        let line = (0...100).map { CGPoint(x: Double($0) * 4, y: 0) }
        let slow = mark(.pen, line, style: ink, interval: 0.02).paint
        let fast = mark(.pen, line, style: ink, interval: 0.001).paint
        XCTAssertFalse(slow.stroke); XCTAssertEqual(slow.fill, 1, "Ink is a filled outline")
        XCTAssertTrue(slow.path.contains(CGPoint(x: 200, y: 4.5)), "A slow stroke keeps nearly its full width")
        XCTAssertFalse(fast.path.contains(CGPoint(x: 200, y: 3)), "A fast stroke thins to about a fifth")
        XCTAssertTrue(fast.path.contains(CGPoint(x: 200, y: 0.5)))

        ink.strokeOptions.taper = 2
        let tapered = mark(.pen, line, style: ink, interval: 0.02).paint
        XCTAssertFalse(tapered.path.contains(CGPoint(x: 2, y: 3)), "The ends taper over two line widths")
        XCTAssertTrue(tapered.path.contains(CGPoint(x: 200, y: 4.5)))
    }

    func testCalligraphyIsWideAcrossTheNibAndThinAlongIt() {
        var calligraphy = ToolStyle(color: .annotationRed, width: 10, stroke: .calligraphy)
        calligraphy.strokeOptions.nibAngle = 90
        calligraphy.strokeOptions.nibEdge = 20
        let across = mark(.pen, (0...50).map { CGPoint(x: Double($0) * 4, y: 0) }, style: calligraphy).paint
        XCTAssertTrue(across.path.contains(CGPoint(x: 100, y: 4.5)), "A vertical nib moving sideways paints the full width")
        let along = mark(.pen, (0...50).map { CGPoint(x: 0, y: Double($0) * 4) }, style: calligraphy).paint
        XCTAssertTrue(along.path.contains(CGPoint(x: 0.9, y: 100)), "Moving along the nib leaves its edge")
        XCTAssertFalse(along.path.contains(CGPoint(x: 2, y: 100)))
    }

    func testInkAndCalligraphyLeaveNoGapsWhereAStrokeTurnsOrCrossesItself() {
        // Two loops, a run across them, then sharply back over it.
        let loops = (0...80).map { CGPoint(x: 100 + 30 * cos(Double($0) / 6), y: 100 + 30 * sin(Double($0) / 6)) }
        let across = (1...20).map { CGPoint(x: 120 - Double($0) * 5, y: 120 - Double($0) * 2) }
        let points = loops + across + across.reversed().map { CGPoint(x: $0.x, y: $0.y + 1) }
        for stroke in [StrokeStyle.ink, .calligraphy] {
            var style = ToolStyle(color: .annotationRed, width: 10, stroke: stroke)
            style.strokeOptions.thinning = 0
            style.strokeOptions.taper = 0
            style.strokeOptions.nibEdge = 50
            let mark = mark(.pen, points, style: style), path = mark.paint.path
            // The round part of either pen: ink's full width, or half of it along the nib. Nearly all
            // of the radius, as dots have flat sides.
            let radius = (stroke == .ink ? 5 : 2.5) * 0.95
            // Ink ends start at a fifth of the width.
            for point in MarkGeometry.resample(mark.points, times: mark.times, spacing: 2).points.dropFirst(3).dropLast(3) {
                for angle in stride(from: 0, to: 2 * Double.pi, by: .pi / 8) {
                    let edge = CGPoint(x: point.x + radius * cos(angle), y: point.y + radius * sin(angle))
                    XCTAssertTrue(path.contains(edge), "\(stroke) leaves a gap at \(edge)")
                }
            }
        }
    }

    func testHighlighterStrokesStraightenOnlyWhenEnabled() {
        let straightening = ToolStyle(color: .highlighterYellow, width: 16, straightenTolerance: 6)
        let wobbly = (0...20).map { CGPoint(x: Double($0) * 10, y: 100 + ($0.isMultiple(of: 2) ? 2 : -2)) }
        XCTAssertEqual(mark(.highlighter, wobbly, style: straightening).points, [wobbly.first!, wobbly.last!])
        XCTAssertEqual(mark(.highlighter, wobbly).points.count, wobbly.count, "Off by default")

        let wavy = (0...20).map { CGPoint(x: Double($0) * 10, y: 100 + ($0.isMultiple(of: 2) ? 8 : -8)) }
        XCTAssertEqual(mark(.highlighter, wavy, style: straightening).points.count, wavy.count, "Beyond the tolerance stays freehand")
        XCTAssertEqual(mark(.pen, wobbly, style: straightening).points.count, wobbly.count, "Only the highlighter straightens")
    }

    func testStraightenedHighlighterStrokesTurnHorizontalOrVerticalUnlessAnyAngleIsAllowed() {
        var straightening = ToolStyle(color: .highlighterYellow, width: 16, straightenTolerance: 6)
        let drifting = (0...20).map { CGPoint(x: Double($0) * 10, y: 100 + Double($0) * 0.6) }
        XCTAssertEqual(mark(.highlighter, drifting, style: straightening).points, [CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100)],
                       "A drifting stroke levels out where it started")
        let falling = drifting.map { CGPoint(x: $0.y, y: $0.x) }
        XCTAssertEqual(mark(.highlighter, falling, style: straightening).points, [CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 200)])

        straightening.straightenAngle = .any
        XCTAssertEqual(mark(.highlighter, drifting, style: straightening).points, [drifting.first!, drifting.last!])
    }

    func testHighlighterStrokesShowStraightWhileDrawn() {
        let straightening = ToolStyle(color: .highlighterYellow, width: 16, straightenTolerance: 6)
        var live = Mark(tool: .highlighter, at: .zero, style: straightening, time: 0)
        for x in stride(from: 10.0, through: 200, by: 10) { live.add(CGPoint(x: x, y: x * 0.02), at: x / 100) }
        XCTAssertEqual(live.paint.path.boundingBox, CGRect(x: 0, y: 0, width: 200, height: 0), "The drag already paints the level line")
        var finished = live
        finished.finish()
        XCTAssertEqual(finished.paint.path, live.paint.path, "Letting go changes nothing on screen")

        live.add(CGPoint(x: 210, y: 30), at: 2.1)
        XCTAssertEqual(live.points.count, 22, "Wavering past the tolerance turns the stroke freehand")
        XCTAssertGreaterThan(live.paint.path.boundingBox.height, 20)
    }

    /// A line tool mark dragged through `points`, checking after each one that finished legs stay put.
    private func line(_ points: [CGPoint], angle: StraightenAngle = .axes) -> Mark {
        var mark = Mark(tool: .line, at: points[0], style: ToolStyle(color: .annotationRed, width: 4, straightenTolerance: 12, straightenAngle: angle))
        var finished: [CGPoint] = []
        for point in points.dropFirst() {
            mark.add(point)
            let corners = mark.legs?.corners ?? []
            XCTAssertEqual(Array(corners.prefix(finished.count)), finished, "A finished leg never moves")
            finished = corners
        }
        return mark
    }

    func testLineStrokesTurnLevelCornersAsTheyAreDrawn() {
        // Across with a wobble, round a corner, then down.
        let across: [CGPoint] = (0...50).map { index in
            let x = Double(index)
            return CGPoint(x: 100 + x * 4, y: 100 + sin(x / 3) * 4)
        }
        let down: [CGPoint] = (1...40).map { index in
            let y = Double(index)
            return CGPoint(x: 306 + sin(y / 3) * 3, y: 110 + y * 4)
        }
        let mark = line(across + [CGPoint(x: 302, y: 104), CGPoint(x: 305, y: 110)] + down)
        XCTAssertEqual(mark.legs?.points, [CGPoint(x: 100, y: 100), CGPoint(x: 302, y: 100), CGPoint(x: 302, y: 270)],
                       "The corner is where the first leg was last drawn, as the stroke turned")

        let unsteady = [CGPoint.zero, CGPoint(x: 3, y: 1), CGPoint(x: 6, y: 2)] + (1...20).map { CGPoint(x: 6, y: Double($0) * 10) }
        XCTAssertEqual(line(unsteady).legs?.points, [.zero, CGPoint(x: 0, y: 200)], "A sideways start turns into the leg without a stub")
        let wavering = [CGPoint.zero, CGPoint(x: 13, y: 0), CGPoint(x: 0, y: 6), CGPoint(x: 0, y: 30)]
        XCTAssertEqual(line(wavering).legs?.points, [.zero, CGPoint(x: 0, y: 30)], "A sample back near the start doesn't turn a corner")
        let flick = [CGPoint(x: 0, y: 40), .zero, CGPoint(x: 150, y: 0), CGPoint(x: 150, y: 60)]
        XCTAssertEqual(line(flick).legs?.points, flick, "A fast flick round corners, with few points, still turns each one")
    }

    func testAnyAngleLinesKeepTheirAngleUntilTheStrokeTurns() {
        let up = (0...20).map { CGPoint(x: Double($0) * 5, y: Double($0) * 5) }
        let back = (1...20).map { CGPoint(x: 100 + Double($0) * 5, y: 100 - Double($0) * 5) }
        let points = line(up + back, angle: .any).legs?.points ?? []
        XCTAssertEqual(points.count, 3)
        XCTAssertEqual(points[1].x, 105, accuracy: 0.001, "The first leg ends where it was last drawn, just past the turn")
        XCTAssertEqual(points[1].y, 95, accuracy: 0.001)
        XCTAssertEqual(points[2], CGPoint(x: 200, y: 0))
    }

    func testCurvedArrowsBendTowardTheDrag() {
        let curved = ToolStyle(color: .annotationRed, width: 4, arrow: .curved)
        let start = CGPoint.zero, end = CGPoint(x: 100, y: 0)
        let above = mark(.arrow, [start, CGPoint(x: 50, y: 40), end], style: curved).paint.path
        XCTAssertTrue(above.contains(CGPoint(x: 50, y: 40)), "The curve peaks where the drag went")
        XCTAssertFalse(above.contains(CGPoint(x: 50, y: 0)))

        let below = mark(.arrow, [start, CGPoint(x: 50, y: -30), end], style: curved).paint.path
        XCTAssertTrue(below.contains(CGPoint(x: 50, y: -30)))

        let straight = mark(.arrow, [start, CGPoint(x: 50, y: 2), end], style: curved).paint.path
        XCTAssertTrue(straight.contains(CGPoint(x: 50, y: 10)), "A nearly straight drag still bends, left of its direction")
    }

    func testArrowCornerRadiusRoundsTheHeadAndTail() {
        func arrow(radius: CGFloat) -> CGPath {
            mark(.arrow, [.zero, CGPoint(x: 100, y: 0)], style: ToolStyle(color: .annotationRed, width: 10, cornerRadius: radius)).paint.path
        }
        XCTAssertTrue(arrow(radius: 0).contains(CGPoint(x: 98, y: 0)), "Sharp tip")
        XCTAssertFalse(arrow(radius: 0).contains(CGPoint(x: -2, y: 0)), "Square tail")
        XCTAssertFalse(arrow(radius: 6).contains(CGPoint(x: 98, y: 0)), "Rounded tip")
        XCTAssertTrue(arrow(radius: 6).contains(CGPoint(x: -2, y: 0)), "Round tail")
    }

    func testShiftSnapsArrowsTo45DegreesAndShapesToSquares() {
        let arrow = mark(.arrow, [.zero, CGPoint(x: 100, y: 10)], shift: true)
        XCTAssertEqual(arrow.end.y, 0, accuracy: 0.001)
        XCTAssertEqual(arrow.end.x, hypot(100, 10), accuracy: 0.001)

        let square = mark(.rectangle, [CGPoint(x: 50, y: 50), CGPoint(x: 10, y: 80)], shift: true)
        XCTAssertEqual(square.end, CGPoint(x: 10, y: 90))
    }

    func testClicksWithoutADragLeaveNothing() {
        XCTAssertTrue(mark(.rectangle, [.zero, CGPoint(x: 2, y: 2)]).isEmpty)
        XCTAssertTrue(mark(.arrow, [.zero, CGPoint(x: 3, y: 0)]).isEmpty)
        XCTAssertTrue(mark(.pen, [.zero, CGPoint(x: 0.5, y: 0)]).isEmpty)
        XCTAssertFalse(mark(.rectangle, [.zero, CGPoint(x: 40, y: 1)]).isEmpty)
    }

    func testCornerRadiusRoundsRectanglesAndSpotlights() {
        func shape(_ tool: DrawingTool, to end: CGPoint, radius: CGFloat) -> CGPath {
            var mark = Mark(tool: tool, at: .zero, style: ToolStyle(color: .annotationRed, width: 4, cornerRadius: radius))
            mark.add(end)
            return mark.paint.path
        }
        let corner = CGPoint(x: 1, y: 1), end = CGPoint(x: 100, y: 100)
        for tool in [DrawingTool.rectangle, .spotlight] {
            XCTAssertTrue(shape(tool, to: end, radius: 0).contains(corner), "\(tool) corners are hard at zero")
            XCTAssertFalse(shape(tool, to: end, radius: 16).contains(corner), "\(tool) corners follow the radius")
        }
        XCTAssertTrue(shape(.rectangle, to: CGPoint(x: 10, y: 30), radius: 24).contains(CGPoint(x: 5, y: 15)),
                      "The radius shrinks to fit small rects")
    }

    func testSpotlightsCutAHoleInTheDimming() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let dimming = MarkGeometry.dimming(bounds, spotlight: MarkGeometry.roundedRect(CGRect(x: 20, y: 20, width: 60, height: 60), radius: 12))
        XCTAssertFalse(dimming.contains(CGPoint(x: 50, y: 50)))
        XCTAssertTrue(dimming.contains(CGPoint(x: 150, y: 150)))
    }
}
