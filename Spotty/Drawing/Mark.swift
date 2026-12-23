import CoreGraphics
import Foundation

/// One drawing in view points. Shapes use their first and last point; freehand tools and curved
/// arrows use all, a curved arrow to find which way to bend.
struct Mark: Equatable, Sendable {
    let tool: DrawingTool
    var points: [CGPoint]
    /// When each point arrived, in seconds; ink pens draw thinner where the pointer moved faster.
    var times: [TimeInterval]
    let style: ToolStyle
    /// Shift: straight freehand lines, 45° arrows, and squares.
    var isConstrained = false
    /// Line tool strokes only.
    private(set) var legs: LineLegs?

    init(tool: DrawingTool, at point: CGPoint, style: ToolStyle, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.tool = tool
        points = [point]
        times = [time]
        self.style = style
        if tool == .line { legs = LineLegs(start: point, angle: style.straightenAngle, tolerance: style.straightenTolerance ?? 0) }
    }

    var start: CGPoint { points[0] }
    var width: CGFloat { style.width }

    /// The drag end, adjusted for Shift.
    var end: CGPoint {
        let end = points[points.count - 1]
        guard isConstrained else { return end }
        switch tool {
        case .rectangle, .spotlight: return MarkGeometry.squared(from: start, to: end)
        case .arrow, .pen, .line, .highlighter: return MarkGeometry.snapped(from: start, to: end)
        }
    }

    /// Whether the mark keeps every dragged point.
    private var keepsPath: Bool {
        tool == .pen || tool == .highlighter || (tool == .arrow && style.arrow == .curved)
    }

    mutating func add(_ point: CGPoint, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        legs?.add(point)
        guard keepsPath else { points = [start, point]; times = [times[0], time]; return }
        // Skip sub-point jitter; it only adds path segments.
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 1 { return }
        points.append(point)
        times.append(time)
    }

    /// Too small to keep, like a click without a drag.
    var isEmpty: Bool {
        switch tool {
        case .pen, .highlighter: return points.count < 2
        case .line: return !(legs?.points ?? points).contains { hypot($0.x - start.x, $0.y - start.y) >= 4 }
        case .arrow: return hypot(end.x - start.x, end.y - start.y) < 8
        case .rectangle, .spotlight:
            let rect = MarkGeometry.rect(start, end)
            return rect.width < 4 && rect.height < 4
        }
    }

    /// The line a pen or highlighter stroke draws as: Shift's snapped line, a highlighter stroke
    /// that is nearly straight while the highlighter straightens strokes, or a two-point stroke.
    /// Nil draws freehand. Painting reads it during the drag too, so a stroke shows straight as
    /// it is drawn, and turns freehand once it wavers past the tolerance.
    private var line: (start: CGPoint, end: CGPoint)? {
        if isConstrained { return (start, end) }
        if tool == .highlighter, let tolerance = style.straightenTolerance,
           MarkGeometry.isNearlyStraight(points, tolerance: tolerance) {
            let end = points[points.count - 1]
            return style.straightenAngle == .axes ? MarkGeometry.leveled(from: start, to: end) : (start, end)
        }
        return points.count == 2 ? (start, end) : nil
    }

    /// Keeps only the ends of a straightened highlighter stroke.
    mutating func finish() {
        guard tool == .highlighter, !isConstrained, points.count > 2, let line else { return }
        points = [line.start, line.end]
        times = [times[0], times[times.count - 1]]
    }

    /// How to draw the mark in its color and width. Spotlights cut the dimming with `path` instead.
    var paint: Paint {
        let width = style.width
        switch tool {
        case .pen, .highlighter:
            let line = self.line
            let options = style.strokeOptions
            // Ink and calligraphy are filled outlines, so dashes never apply to them.
            if style.stroke == .ink || style.stroke == .calligraphy {
                let centerline = line.map { (points: [$0.start, $0.end], times: [times[0], times[times.count - 1]]) }
                    ?? MarkGeometry.resample(points, times: times, spacing: 2)
                let outline = style.stroke == .ink
                    ? MarkGeometry.inkOutline(centerline.points, times: centerline.times, width: width,
                                              thinning: options.thinning / 100, taper: options.taper)
                    : MarkGeometry.calligraphyOutline(centerline.points, width: width, nibAngle: options.nibAngle, nibEdge: options.nibEdge / 100)
                return Paint(path: outline, fill: 1, stroke: false)
            }
            let path: CGPath
            if let line {
                let linePath = CGMutablePath(); linePath.move(to: line.start); linePath.addLine(to: line.end)
                path = linePath
            } else {
                path = MarkGeometry.smoothPath(points)
            }
            if tool == .highlighter { return Paint(path: path, cap: style.hasFlatTips ? .butt : .round) }
            return Paint(path: path, dash: style.stroke == .dashed ? options.dashLengths(width: width) : [])
        case .line:
            let path = CGMutablePath()
            path.addLines(between: isConstrained ? [start, end] : legs?.points ?? points)
            return Paint(path: path)
        case .arrow:
            let bend = style.arrow == .curved ? MarkGeometry.bend(from: start, to: end, along: points) : nil
            return Paint(path: MarkGeometry.arrow(from: start, to: end, width: width, style: style.arrow, bend: bend,
                                                  cornerRadius: style.cornerRadius), fill: 1, stroke: false)
        case .rectangle:
            let rounded = style.cornerRadius > 0
            return Paint(path: MarkGeometry.roundedRect(MarkGeometry.rect(start, end), radius: style.cornerRadius),
                         fill: style.isTinted ? 0.2 : 0, dash: style.stroke == .dashed ? style.strokeOptions.dashLengths(width: width) : [],
                         cap: style.stroke == .solid ? .round : .butt, join: rounded ? .round : .miter)
        case .spotlight:
            return Paint(path: MarkGeometry.roundedRect(MarkGeometry.rect(start, end), radius: style.cornerRadius), fill: 1, stroke: false)
        }
    }
}

/// How a mark paints its path with its color and width.
struct Paint {
    var path: CGPath
    /// Fill opacity relative to the mark's color; zero leaves the inside clear.
    var fill = 0.0
    var stroke = true
    /// Dash and gap lengths; empty for a solid stroke.
    var dash: [CGFloat] = []
    var cap = CGLineCap.round
    var join = CGLineJoin.round
}

extension StrokeOptions {
    /// Dash and gap lengths for a stroke `width` wide. Round caps add half a width to each end of a
    /// dash, so zero-length dashes draw as dots, and the gap grows a little with the dash.
    func dashLengths(width: CGFloat) -> [CGFloat] {
        [dashLength * width, width * (2 + 0.25 * dashLength)]
    }
}

enum MarkGeometry {
    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// The end of a square drag: the longer side wins, keeping the drag's direction.
    static func squared(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let side = max(abs(end.x - start.x), abs(end.y - start.y))
        return CGPoint(x: start.x + (end.x >= start.x ? side : -side), y: start.y + (end.y >= start.y ? side : -side))
    }

    /// The end snapped to the nearest 45° direction, keeping the length.
    static func snapped(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
    }

    /// Whether every point lies within `tolerance` of the line from the first to the last point.
    static func isNearlyStraight(_ points: [CGPoint], tolerance: CGFloat) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        let dx = last.x - first.x, dy = last.y - first.y
        let length = hypot(dx, dy)
        // Short strokes are scribbles, not lines.
        guard length >= 24 else { return false }
        return points.allSatisfy { abs(($0.x - first.x) * dy - ($0.y - first.y) * dx) / length <= tolerance }
    }

    /// The horizontal or vertical line from `start` closest to the line from `start` to `end`,
    /// spanning the same columns or rows. It stays put while a drag drifts, only growing.
    static func leveled(from start: CGPoint, to end: CGPoint) -> (start: CGPoint, end: CGPoint) {
        abs(end.x - start.x) >= abs(end.y - start.y)
            ? (start, CGPoint(x: end.x, y: start.y))
            : (start, CGPoint(x: start.x, y: end.y))
    }

    /// Quadratic curves through the midpoints of consecutive points, which hides mouse sampling corners.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for index in 1..<(points.count - 1) {
            let point = points[index], next = points[index + 1]
            path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    /// Points about `spacing` apart along the curve `smoothPath` draws, each with the time the
    /// pointer passed it. Even spacing lets outlines vary their width smoothly.
    static func resample(_ points: [CGPoint], times: [TimeInterval], spacing: CGFloat) -> (points: [CGPoint], times: [TimeInterval]) {
        guard points.count > 2 else { return (points, times) }
        var out = [points[0]], outTimes = [times[0]]
        var from = points[0], fromTime = times[0]
        // Each curve ends at the midpoint of two points, halfway between their times; the last runs straight to the end.
        let curves = (1..<(points.count - 1)).map { index in
            let point = points[index], next = points[index + 1]
            return (control: point, to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), time: (times[index] + times[index + 1]) / 2)
        } + [(control: points[points.count - 1], to: points[points.count - 1], time: times[times.count - 1])]
        for curve in curves {
            let length = hypot(curve.control.x - from.x, curve.control.y - from.y) + hypot(curve.to.x - curve.control.x, curve.to.y - curve.control.y)
            let steps = max(1, Int((length / spacing).rounded(.up)))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                out.append(quadPoint(from, curve.control, curve.to, t))
                outTimes.append(fromTime + (curve.time - fromTime) * Double(t))
            }
            from = curve.to; fromTime = curve.time
        }
        return (out, outTimes)
    }

    /// The outline of an ink stroke: `width` at rest, thinned by up to `thinning` (0...1) where the
    /// pointer moved fast, and tapering over `taper` line widths at both ends. Points should be
    /// evenly spaced; speed is smoothed so one slow sample does not leave a blob.
    static func inkOutline(_ points: [CGPoint], times: [TimeInterval], width: CGFloat, thinning: CGFloat, taper: CGFloat) -> CGPath {
        let fullSpeed: CGFloat = 1800 // points per second
        var distances: [CGFloat] = [0]
        for index in 1..<max(points.count, 1) {
            distances.append(distances[index - 1] + hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y))
        }
        let length = distances[distances.count - 1], taperLength = taper * width + 2
        var speed: CGFloat = 0
        let radii = points.indices.map { index -> CGFloat in
            if index > 0 {
                let sampleSpeed = (distances[index] - distances[index - 1]) / max(CGFloat(times[index] - times[index - 1]), 0.0004)
                speed += 0.2 * (sampleSpeed - speed)
            }
            let thinned = width * (1 - thinning * min(1, speed / fullSpeed))
            let fromEnd = min(distances[index], length - distances[index])
            return max(0.25, thinned * (0.2 + 0.8 * min(1, fromEnd / taperLength))) / 2
        }
        return band(points, radii: radii)
    }

    /// The outline of a calligraphy stroke: a flat nib `width` long at `nibAngle` degrees sweeps
    /// along the points, so the stroke is widest across the nib and `nibEdge` (0...1) of the width
    /// along it.
    static func calligraphyOutline(_ points: [CGPoint], width: CGFloat, nibAngle: CGFloat, nibEdge: CGFloat) -> CGPath {
        let angle = -nibAngle * .pi / 180
        let nib = CGPoint(x: cos(angle) * width / 2, y: sin(angle) * width / 2)
        let path = band(points, radii: points.map { _ in max(0.3, width * nibEdge) / 2 })
        // Each run of segments swept to the same side of the nib is one ribbon, wound the same way as
        // the band, so a nonzero fill unions them.
        let sides = zip(points, points.dropFirst()).map { from, to in (to.x - from.x) * nib.y - (to.y - from.y) * nib.x > 0 }
        var start = 0
        for index in sides.indices where index == sides.count - 1 || sides[index + 1] != sides[index] {
            let offset = sides[index] ? nib : CGPoint(x: -nib.x, y: -nib.y)
            addRibbon(points[start...(index + 1)], offsets: Array(repeating: offset, count: index + 2 - start), to: path)
            start = index + 1
        }
        return path
    }

    /// A stroke `radii[i]` wide to each side of each point: one ribbon along each gentle stretch, and a
    /// round dot at both ends and every tight turn. Every subpath winds the same way, so a nonzero fill
    /// draws their union with no seams, even where the stroke doubles back on itself. The window server
    /// fills the whole path again on every pointer move, so a dot at every point makes long strokes lag.
    private static func band(_ points: [CGPoint], radii: [CGFloat]) -> CGMutablePath {
        let path = CGMutablePath()
        let segments = zip(points, points.dropFirst()).map { from, to in
            let length = hypot(to.x - from.x, to.y - from.y)
            // A repeated point has no direction, so its zero normal leaves it a dot.
            return (length: length, normal: length > 0 ? CGPoint(x: -(to.y - from.y) / length, y: (to.x - from.x) / length) : .zero)
        }
        // The normal across the ribbon at each point, nil where a dot ends it.
        let joints = points.indices.map { index -> CGPoint? in
            guard index > 0, index < segments.count else { return nil }
            let (before, after) = (segments[index - 1], segments[index])
            let turn = abs(before.normal.x * after.normal.y - before.normal.y * after.normal.x)
            let isAhead = before.normal.x * after.normal.x + before.normal.y * after.normal.y > 0
            // Past half a segment, the ribbon's inner side would fold over itself.
            guard isAhead, turn < 0.3, turn * radii[index] < 0.5 * min(before.length, after.length),
                  // Where the width changes quickly, as in a short taper, a dot rounds the step.
                  abs(radii[index] - radii[index - 1]) <= 0.1 * before.length,
                  abs(radii[index + 1] - radii[index]) <= 0.1 * after.length else { return nil }
            let sum = CGPoint(x: before.normal.x + after.normal.x, y: before.normal.y + after.normal.y), size = hypot(sum.x, sum.y)
            return CGPoint(x: sum.x / size, y: sum.y / size)
        }
        var start = 0
        for index in points.indices where joints[index] == nil {
            let point = points[index], radius = radii[index]
            path.addLines(between: circle.map { CGPoint(x: point.x + radius * $0.x, y: point.y + radius * $0.y) })
            path.closeSubpath()
            // The ribbon from the previous dot to this one.
            if index > 0, segments[start].length > 0 {
                let offsets = (start...index).map { at -> CGPoint in
                    let normal = joints[at] ?? segments[at == start ? at : at - 1].normal
                    return CGPoint(x: normal.x * radii[at], y: normal.y * radii[at])
                }
                addRibbon(points[start...index], offsets: offsets, to: path)
            }
            start = index
        }
        return path
    }

    /// Adds the area between `points` moved back by their offsets and `points` moved ahead by them.
    private static func addRibbon(_ points: ArraySlice<CGPoint>, offsets: [CGPoint], to path: CGMutablePath) {
        let sides = zip(points, offsets)
        path.addLines(between: sides.map { CGPoint(x: $0.x - $1.x, y: $0.y - $1.y) } + sides.map { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }.reversed())
        path.closeSubpath()
    }

    private static let circle = (0..<16).map { CGPoint(x: cos(CGFloat($0) * .pi / 8), y: sin(CGFloat($0) * .pi / 8)) }

    /// The control point of a curved arrow. The curve peaks as far from the straight line as the
    /// drag went, on the same side. A nearly straight drag bends by a tenth of the length, toward
    /// the left of the drag direction, as in Shotty.
    static func bend(from start: CGPoint, to end: CGPoint, along path: [CGPoint]) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y, length = hypot(dx, dy)
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        guard length > 0 else { return middle }
        // Points sit at `start + normal * offset` along the line.
        let normal = CGPoint(x: dy / length, y: -dx / length)
        let offset = { (p: CGPoint) in ((p.x - start.x) * dy - (p.y - start.y) * dx) / length }
        let farthest = path.map(offset).max { abs($0) < abs($1) } ?? 0
        // A quadratic peaks halfway between the chord's middle and its control point.
        let control = abs(farthest) < max(8, length * 0.06) ? -length * 0.2 : min(max(farthest * 2, -length), length)
        return CGPoint(x: middle.x + normal.x * control, y: middle.y + normal.y * control)
    }

    /// A filled arrow outline with Shotty's proportions: a head 3.5 widths long and 3 wide.
    /// `cornerRadius` rounds the head's corners, and any radius gives the tail a round end.
    /// `bend` is the control point of a curved shaft.
    static func arrow(from start: CGPoint, to end: CGPoint, width: CGFloat, style: ArrowStyle = .standard,
                      bend: CGPoint? = nil, cornerRadius: CGFloat = 0) -> CGPath {
        let headLength = max(9, width * 3.5), halfWidth = max(4, width * 1.5)
        let cap: CGLineCap = cornerRadius > 0 ? .round : .butt
        let length = hypot(end.x - start.x, end.y - start.y)
        // Shafts end inside the head, so their ends never show beside it.
        let tuck = headLength / 2

        if style == .open {
            let angle = atan2(end.y - start.y, end.x - start.x)
            let wings = headPoints(at: end, angle: angle, length: headLength, halfWidth: halfWidth)
            let lines = CGMutablePath()
            lines.move(to: start); lines.addLine(to: end)
            lines.move(to: wings[1]); lines.addLine(to: end); lines.addLine(to: wings[2])
            return lines.copy(strokingWithWidth: width, lineCap: cap, lineJoin: cornerRadius > 0 ? .round : .miter, miterLimit: 10)
        }

        if let bend {
            let angle = atan2(end.y - bend.y, end.x - bend.x)
            let head = roundedPolygon(headPoints(at: end, angle: angle, length: headLength, halfWidth: halfWidth), radius: cornerRadius)
            guard length > headLength else { return head }
            // The part of the curve from the start to `tuck` short of the tip.
            let t = quadParameter(start, bend, end, distanceFromEnd: tuck)
            let control = CGPoint(x: start.x + (bend.x - start.x) * t, y: start.y + (bend.y - start.y) * t)
            let shaftEnd = quadPoint(start, bend, end, t)
            let shaft = CGMutablePath()
            shaft.move(to: start); shaft.addQuadCurve(to: shaftEnd, control: control)
            return shaft.copy(strokingWithWidth: width, lineCap: cap, lineJoin: .round, miterLimit: 10).union(head)
        }

        let angle = atan2(end.y - start.y, end.x - start.x)
        let along = { (from: CGPoint, distance: CGFloat) in
            CGPoint(x: from.x + cos(angle) * distance, y: from.y + sin(angle) * distance)
        }
        var heads = roundedPolygon(headPoints(at: end, angle: angle, length: headLength, halfWidth: halfWidth), radius: cornerRadius)
        var shaftStart = start
        if style == .double {
            let tail = roundedPolygon(headPoints(at: start, angle: angle + .pi, length: headLength, halfWidth: halfWidth), radius: cornerRadius)
            heads = heads.union(tail)
            shaftStart = along(start, tuck)
            guard length > headLength * 2 else { return heads }
        }
        guard length > headLength else { return heads }
        let shaft = CGMutablePath()
        shaft.move(to: shaftStart); shaft.addLine(to: along(end, -tuck))
        return shaft.copy(strokingWithWidth: width, lineCap: style == .double ? .butt : cap, lineJoin: .round, miterLimit: 10).union(heads)
    }

    /// The tip and the two base corners of a head pointing along `angle`.
    private static func headPoints(at tip: CGPoint, angle: CGFloat, length: CGFloat, halfWidth: CGFloat) -> [CGPoint] {
        let base = CGPoint(x: tip.x - cos(angle) * length, y: tip.y - sin(angle) * length)
        return [tip, CGPoint(x: base.x - sin(angle) * halfWidth, y: base.y + cos(angle) * halfWidth),
                CGPoint(x: base.x + sin(angle) * halfWidth, y: base.y - cos(angle) * halfWidth)]
    }

    /// A triangle with corners rounded by `radius`, keeping its outer size: the triangle shrinks
    /// toward its incenter, then a round stroke grows it back.
    private static func roundedPolygon(_ points: [CGPoint], radius: CGFloat) -> CGPath {
        let polygon = { (points: [CGPoint]) -> CGPath in
            let path = CGMutablePath(); path.addLines(between: points); path.closeSubpath(); return path
        }
        let (a, b, c) = (points[0], points[1], points[2])
        let sideA = hypot(b.x - c.x, b.y - c.y), sideB = hypot(a.x - c.x, a.y - c.y), sideC = hypot(a.x - b.x, a.y - b.y)
        let perimeter = sideA + sideB + sideC
        let area = abs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        let inradius = 2 * area / perimeter
        let radius = min(radius, inradius * 0.8)
        guard radius > 0 else { return polygon(points) }
        let center = CGPoint(x: (sideA * a.x + sideB * b.x + sideC * c.x) / perimeter,
                             y: (sideA * a.y + sideB * b.y + sideC * c.y) / perimeter)
        let scale = (inradius - radius) / inradius
        let inner = polygon(points.map { CGPoint(x: center.x + ($0.x - center.x) * scale, y: center.y + ($0.y - center.y) * scale) })
        return inner.copy(strokingWithWidth: radius * 2, lineCap: .round, lineJoin: .round, miterLimit: 10).union(inner)
    }

    private static func quadPoint(_ a: CGPoint, _ control: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * control.x + t * t * b.x, y: u * u * a.y + 2 * u * t * control.y + t * t * b.y)
    }

    /// The curve parameter whose point lies `distance` from the end, by bisection.
    private static func quadParameter(_ a: CGPoint, _ control: CGPoint, _ b: CGPoint, distanceFromEnd distance: CGFloat) -> CGFloat {
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<20 {
            let t = (low + high) / 2, p = quadPoint(a, control, b, t)
            if hypot(b.x - p.x, b.y - p.y) > distance { low = t } else { high = t }
        }
        return low
    }

    /// The radius shrinks to fit small rects; zero gives hard corners.
    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// The dimmed area: everything in `bounds` outside the spotlight.
    static func dimming(_ bounds: CGRect, spotlight: CGPath) -> CGPath {
        CGPath(rect: bounds, transform: nil).subtracting(spotlight)
    }
}
