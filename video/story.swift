// Draws the story as a video, one frame at a time, with only what ships with macOS and Xcode.
// Every map comes from `blood run -- timeline`. See make.sh.
import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let W: CGFloat = 1920, H: CGFloat = 1080, FPS = 30

// MARK: Look

func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let ink = rgb(0x1B2A3A), soft = rgb(0x52606D), paper = rgb(0xFBF8EE), land = rgb(0xF0DDAE), landLine = rgb(0xCDB37A)
let deep = rgb(0xEAF4F7), mid = rgb(0xD3E9F0), shallow = rgb(0xB9DCE8), sounding = rgb(0x86AEBD)
let magenta = rgb(0xB5136F), down = rgb(0x7B8791), dotOn = rgb(0x0B5C94), dotOff = rgb(0xD5DEE1)

let bold = "AvenirNext-DemiBold", regular = "AvenirNext-Medium", italic = "AvenirNext-MediumItalic", digits = "DINAlternate-Bold"

enum Align { case left, center, right }

func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
func ease(_ x: Double) -> Double { let c = clamp(x); return c * c * (3 - 2 * c) }
func mix(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * CGFloat(t) }
func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: mix(a.x, b.x, t), y: mix(a.y, b.y, t)) }
/// Fades in after start and out before end.
func window(_ t: Double, _ start: Double, _ end: Double, _ fade: Double = 0.35) -> Double {
    ease((t - start) / fade) * ease((end - t) / fade)
}

extension CGContext {
    func line(_ s: String, _ font: String, _ size: CGFloat, _ color: CGColor) -> CTLine {
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let a = [kCTFontAttributeName: f, kCTForegroundColorAttributeName: color] as CFDictionary
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, a)!)
    }
    func width(_ s: String, _ font: String, _ size: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(s, font, size, ink), nil, nil, nil))
    }
    func text(_ s: String, _ font: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, _ color: CGColor = ink, _ align: Align = .left) {
        let l = line(s, font, size, color)
        let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        textPosition = CGPoint(x: align == .left ? x : align == .center ? x - w / 2 : x - w, y: y)
        CTLineDraw(l, self)
    }
    func faded(_ alpha: Double, _ draw: () -> Void) {
        if alpha <= 0.001 { return }
        saveGState(); setAlpha(CGFloat(min(1, alpha))); beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        endTransparencyLayer(); restoreGState()
    }
    func fill(_ r: CGRect, _ c: CGColor, _ radius: CGFloat = 0) {
        setFillColor(c); addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); fillPath()
    }
    func outline(_ r: CGRect, _ c: CGColor, _ w: CGFloat, _ radius: CGFloat = 0) {
        setStrokeColor(c); setLineWidth(w); addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); strokePath()
    }
    func stroke(_ pts: [CGPoint], _ c: CGColor, _ w: CGFloat, dash: [CGFloat] = [], closed: Bool = false) {
        saveGState(); setStrokeColor(c); setLineWidth(w); setLineCap(.round); setLineJoin(.round); setLineDash(phase: 0, lengths: dash)
        beginPath(); addLines(between: pts); if closed { closePath() }; strokePath(); restoreGState()
    }
    func polygon(_ pts: [CGPoint], _ c: CGColor) { setFillColor(c); beginPath(); addLines(between: pts); closePath(); fillPath() }
    func cross(_ p: CGPoint, _ r: CGFloat, _ c: CGColor, _ w: CGFloat) {
        stroke([CGPoint(x: p.x - r, y: p.y - r), CGPoint(x: p.x + r, y: p.y + r)], c, w)
        stroke([CGPoint(x: p.x - r, y: p.y + r), CGPoint(x: p.x + r, y: p.y - r)], c, w)
    }
}

func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

// MARK: What the program did

struct Boat: Equatable { let name, label, heading, note: String }
struct Moment { let second, sent, left: Int; let maps: [[Boat]] }

func fail(_ why: String) -> Never { FileHandle.standardError.write((why + "\n").data(using: .utf8)!); exit(1) }

func readTimeline(_ path: String) -> [Moment] {
    guard let all = try? String(contentsOfFile: path, encoding: .utf8) else { fail("can't read \(path)") }
    let moments: [Moment] = all.split(separator: "\n").filter { $0.hasPrefix("@|") }.map { row in
        let p = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let maps = p[4...6].map { map in
            map.split(separator: ";").map { boat -> Boat in
                let b = boat.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                return Boat(name: b[0], label: b[1], heading: b[2], note: b[3])
            }
        }
        return Moment(second: Int(p[1])!, sent: Int(p[2])!, left: Int(p[3])!, maps: Array(maps))
    }
    if moments.isEmpty { fail("no timeline in \(path)") }
    return moments
}

let args = CommandLine.arguments
if args.count < 4 { fail("usage: story TIMELINE PIECES OUTPUT.mp4 [--stills SECOND,SECOND]") }
let moments = readTimeline(args[1])
func at(_ second: Int) -> [Moment] { moments.filter { $0.second == second } }
let lastAt: [Moment] = (0...moments.last!.second).map { at($0).last! }

/// When each node's map changes in the video, and what it changes to. Order: tower, vehicle, command.
let changes: [[(Double, [Boat])]] = [
    [(0, at(0)[0].maps[0]), (11.6, lastAt[120].maps[0]), (59.4, lastAt[720].maps[0])],
    [(0, at(0)[0].maps[1]), (3.0, at(0)[1].maps[1]), (28.5, lastAt[300].maps[1]), (42.4, at(600)[0].maps[1]), (50.2, lastAt[600].maps[1])],
    [(0, at(0)[0].maps[2]), (5.2, lastAt[0].maps[2]), (16.6, lastAt[120].maps[2]), (28.5, lastAt[300].maps[2]), (48.2, lastAt[600].maps[2])],
]
// The video must show every map the program had, in the same order, and nothing else.
for node in 0..<3 {
    var real: [[Boat]] = []
    for m in moments where real.last != m.maps[node] { real.append(m.maps[node]) }
    if real != changes[node].map({ $0.1 }) { fail("the video's maps for node \(node) differ from the program's") }
}
if Set(lastAt[720].maps.map { "\($0)" }).count != 1 || lastAt[720].left != 0 { fail("the program didn't end in agreement") }

// MARK: The slow link, with the same arithmetic as slow_link.blood

/// Boats with a current heading on the command post's map, for each second.
func slowLink(longestFirst: Bool) -> [[Bool]] {
    let good = (0..<1000).map { 5 + $0 * 296 / 1000 }
    // -1 is the hostile label and -2 the delete marker.
    let queue = longestFirst ? [-1, -2] + (0..<1000).sorted { (good[$1], $0) < (good[$0], $1) } : [-1] + Array(0..<1000) + [-2]
    var arrived = [Bool](repeating: false, count: 1000), next = 0, bytes = 0, removed = false
    return (0...150).map { second in
        if second < 60 {
            bytes += 300
            while bytes >= 40 && next < queue.count {
                let item = queue[next]; next += 1
                if item == -2 { removed = true; bytes -= 40 } else if item == -1 { bytes -= 40 } else if good[item] > second { arrived[item] = true; bytes -= 40 }
            }
        }
        return (0..<1000).map { arrived[$0] && good[$0] > second && !($0 == 7 && removed) }
    }
}
let slow = [slowLink(longestFirst: false), slowLink(longestFirst: true)]
func count(_ side: Int, _ second: Int) -> Int { slow[side][second].filter { $0 }.count }
/// What the program printed when it still used the first order.
if [60, 90, 120, 150].map({ count(0, $0) }) != [259, 158, 57, 0] { fail("the first order doesn't match what the program printed") }
do {
    guard let pieces = try? String(contentsOfFile: args[2], encoding: .utf8) else { fail("can't read \(args[2])") }
    for s in [60, 90, 120, 150] where !pieces.contains("  \(s)s: \(count(1, s)) boats have a heading") { fail("the slow link doesn't match the program at \(s)s") }
}

// MARK: Drawing the pieces

/// Standard map symbols: a circle for friendly, a diamond for hostile, a clover for unknown.
func symbol(_ c: CGContext, _ label: String, _ p: CGPoint, _ r: CGFloat, stale: Bool) {
    let path = CGMutablePath()
    var color = rgb(0xFFF17A)
    switch label {
    case "friendly": path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); color = rgb(0x86D3F5)
    case "hostile": path.addLines(between: [P(p.x, p.y - r * 1.2), P(p.x + r * 1.2, p.y), P(p.x, p.y + r * 1.2), P(p.x - r * 1.2, p.y)]); path.closeSubpath(); color = rgb(0xFF8F88)
    default:
        let q = r * 0.62
        path.move(to: P(p.x - q, p.y - q))
        path.addArc(center: P(p.x, p.y - q), radius: q, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addArc(center: P(p.x + q, p.y), radius: q, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        path.addArc(center: P(p.x, p.y + q), radius: q, startAngle: 0, endAngle: .pi, clockwise: false)
        path.addArc(center: P(p.x - q, p.y), radius: q, startAngle: .pi / 2, endAngle: .pi * 1.5, clockwise: false)
        path.closeSubpath()
    }
    c.saveGState()
    c.addPath(path); c.setFillColor(stale ? paper : color); c.fillPath()
    c.addPath(path); c.setStrokeColor(ink); c.setLineWidth(4); c.setLineJoin(.round)
    if stale { c.setLineDash(phase: 0, lengths: [9, 8]) }
    c.strokePath(); c.restoreGState()
}

func direction(_ heading: String) -> CGPoint {
    ["north": P(0, -1), "south": P(0, 1), "east": P(1, 0), "west": P(-1, 0)][heading] ?? .zero
}

func arrow(_ c: CGContext, _ from: CGPoint, _ d: CGPoint, _ length: CGFloat, _ color: CGColor, _ w: CGFloat) {
    let tip = P(from.x + d.x * length, from.y + d.y * length), side = P(-d.y, d.x)
    c.stroke([from, P(tip.x - d.x * 14, tip.y - d.y * 14)], color, w)
    c.polygon([tip, P(tip.x - d.x * 22 + side.x * 12, tip.y - d.y * 22 + side.y * 12), P(tip.x - d.x * 22 - side.x * 12, tip.y - d.y * 22 - side.y * 12)], color)
}

let labelColor = ["friendly": rgb(0x0B5C94), "hostile": rgb(0xA8231D), "unknown": rgb(0x6B5200)]
let nodeNames = ["Tower", "Vehicle", "Command post"]

func boats(_ c: CGContext, _ map: [Boat], _ x: CGFloat, _ y: CGFloat) {
    if map.isEmpty { c.text("nothing yet", italic, 28, x + 300, y + 220, soft, .center) }
    for b in map {
        let cx = x + (b.name == "boat 7" ? 160 : 430), cy = y + 124, stale = b.heading.isEmpty
        if !stale { arrow(c, P(cx, cy), direction(b.heading), 86, ink, 5) }
        symbol(c, b.label, P(cx, cy), 32, stale: stale)
        c.text(b.name.capitalized, bold, 30, cx, y + 244, ink, .center)
        c.text(b.label, bold, 27, cx, y + 277, labelColor[b.label] ?? ink, .center)
        c.text(stale ? "heading too old" : "heading \(b.heading)", regular, 27, cx, y + 310, ink, .center)
        if !b.note.isEmpty { c.text("(\(b.note))", regular, 25, cx, y + 344, labelColor["hostile"]!, .center) }
    }
}

let panelY: CGFloat = 664
func panelX(_ i: Int) -> CGFloat { 40 + CGFloat(i) * 620 }

func panel(_ c: CGContext, _ i: Int, _ t: Double) {
    let x = panelX(i), r = CGRect(x: x, y: panelY, width: 600, height: 380)
    c.fill(r, paper); c.fill(CGRect(x: x + 14, y: panelY + 58, width: 572, height: 308), mid)
    c.text("\(nodeNames[i])\u{2019}s map", bold, 30, x + 20, panelY + 42)
    let now = changes[i].lastIndex { $0.0 <= t } ?? 0
    let since = t - changes[i][now].0, a = now == 0 ? 1 : ease(since / 0.5)
    if a < 1 { c.faded(1 - a) { boats(c, changes[i][now - 1].1, x, panelY) } }
    c.faded(a) { boats(c, changes[i][now].1, x, panelY) }
    c.outline(r, ink, 3)
    if now > 0 && since < 1.6 { c.outline(r.insetBy(dx: -3, dy: -3), rgb(0xB5136F, CGFloat(1 - since / 1.6)), 9) }
}

let sea = CGRect(x: 40, y: 178, width: 1840, height: 462)

/// The coast, moved up by some distance, for the land and the depth bands.
func coast(_ up: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: P(sea.minX, sea.maxY)); p.addLine(to: P(sea.minX, 470 - up))
    p.addCurve(to: P(430, 432 - up), control1: P(130, 440 - up), control2: P(300, 388 - up))
    p.addCurve(to: P(900, 520 - up), control1: P(560, 476 - up), control2: P(700, 536 - up))
    p.addCurve(to: P(1430, 470 - up), control1: P(1090, 506 - up), control2: P(1290, 530 - up))
    p.addCurve(to: P(sea.maxX, 442 - up), control1: P(1560, 420 - up), control2: P(1700, 408 - up))
    p.addLine(to: P(sea.maxX, sea.maxY)); p.closeSubpath()
    return p
}

func newContext(_ data: UnsafeMutableRawPointer? = nil, _ rowBytes: Int = 0) -> CGContext {
    let c = CGContext(data: data, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1)
    return c
}

func chart(_ c: CGContext) {
    c.saveGState(); c.clip(to: sea)
    c.fill(sea, deep)
    for (up, color) in [(CGFloat(112), mid), (52, shallow), (0, land)] {
        c.addPath(coast(up)); c.setFillColor(color); c.fillPath()
    }
    c.addPath(coast(0)); c.setStrokeColor(ink); c.setLineWidth(3); c.strokePath()
    for (n, r) in [CGFloat(150), 100, 52].enumerated() {
        c.setStrokeColor(landLine); c.setLineWidth(2)
        c.strokeEllipse(in: CGRect(x: 1800 - r, y: 606 - r * 0.42 - CGFloat(n) * 5, width: r * 2, height: r * 0.84))
    }
    for (n, x, y) in [("31", 500, 372), ("34", 690, 372), ("42", 905, 232), ("38", 860, 372), ("44", 1290, 250), ("29", 1330, 372), ("22", 150, 330), ("18", 1500, 330)] as [(String, CGFloat, CGFloat)] {
        c.text(n, italic, 22, x, y, sounding, .center)
    }
    c.restoreGState()
    // The black and white scale around the edge, as on a sea chart.
    var x = sea.minX, dark = true
    while x < sea.maxX {
        let w = min(46, sea.maxX - x)
        for y in [sea.minY, sea.maxY - 9] { c.fill(CGRect(x: x, y: y, width: w, height: 9), dark ? ink : paper) }
        x += w; dark.toggle()
    }
    c.outline(sea, ink, 3)
    // North, so that headings make sense.
    let n = P(1790, 282)
    c.stroke([P(n.x, n.y + 34), P(n.x, n.y - 30)], magenta, 3); c.stroke([P(n.x - 32, n.y), P(n.x + 32, n.y)], magenta, 3)
    c.polygon([P(n.x, n.y - 44), P(n.x - 9, n.y - 22), P(n.x + 9, n.y - 22)], magenta)
    for (s, x, y) in [("N", n.x, n.y - 52), ("E", n.x + 46, n.y + 8), ("S", n.x, n.y + 60), ("W", n.x - 46, n.y + 8)] as [(String, CGFloat, CGFloat)] { c.text(s, bold, 22, x, y, magenta, .center) }
}
let chartImage: CGImage = { let c = newContext(); chart(c); return c.makeImage()! }()
func drawChart(_ c: CGContext) { c.saveGState(); c.translateBy(x: 0, y: H); c.scaleBy(x: 1, y: -1); c.draw(chartImage, in: CGRect(x: 0, y: 0, width: W, height: H)); c.restoreGState() }

/// A boat seen from above. The bow points along its heading.
func hull(_ c: CGContext, _ p: CGPoint, _ angle: CGFloat, _ name: String, _ turned: Double = 0) {
    c.saveGState(); c.translateBy(x: p.x, y: p.y); c.rotate(by: angle)
    c.stroke([P(-46, -9), P(-27, -5)], sounding, 3); c.stroke([P(-46, 9), P(-27, 5)], sounding, 3)
    let path = CGMutablePath(); path.move(to: P(32, 0)); path.addQuadCurve(to: P(-22, -11), control: P(12, -13)); path.addLine(to: P(-22, 11)); path.addQuadCurve(to: P(32, 0), control: P(12, 13))
    c.addPath(path); c.setFillColor(ink); c.fillPath(); c.fill(CGRect(x: -14, y: -5, width: 15, height: 10), paper, 2)
    c.restoreGState()
    c.text(name, italic, 26, mix(p.x, p.x + 70, turned), mix(p.y - 30, p.y + 6, turned), ink, .center)
}

func towerIcon(_ c: CGContext, _ p: CGPoint) {
    c.stroke([P(p.x - 22, p.y), P(p.x - 4, p.y - 74), P(p.x + 4, p.y - 74), P(p.x + 22, p.y)], ink, 5)
    c.stroke([P(p.x - 18, p.y - 17), P(p.x + 12, p.y - 41), P(p.x - 12, p.y - 41), P(p.x + 18, p.y - 17), P(p.x - 18, p.y - 17)], ink, 3.5)
    c.stroke([P(p.x, p.y - 74), P(p.x, p.y - 90)], ink, 5)
}
func vehicleIcon(_ c: CGContext, _ p: CGPoint) {
    c.fill(CGRect(x: p.x - 42, y: p.y - 40, width: 54, height: 28), ink, 4)
    c.polygon([P(p.x + 15, p.y - 32), P(p.x + 33, p.y - 32), P(p.x + 44, p.y - 20), P(p.x + 44, p.y - 12), P(p.x + 15, p.y - 12)], ink)
    c.stroke([P(p.x - 30, p.y - 40), P(p.x - 30, p.y - 72)], ink, 5)
    for x in [p.x - 26, p.x + 28] { c.setFillColor(ink); c.fillEllipse(in: CGRect(x: x - 11, y: p.y - 18, width: 22, height: 22)); c.setFillColor(land); c.fillEllipse(in: CGRect(x: x - 4, y: p.y - 11, width: 8, height: 8)) }
}
func commandIcon(_ c: CGContext, _ p: CGPoint) {
    c.polygon([P(p.x - 48, p.y), P(p.x - 48, p.y - 30), P(p.x, p.y - 58), P(p.x + 48, p.y - 30), P(p.x + 48, p.y)], ink)
    c.fill(CGRect(x: p.x - 10, y: p.y - 26, width: 20, height: 26), land, 2)
    c.stroke([P(p.x + 34, p.y - 36), P(p.x + 34, p.y - 88)], ink, 5)
}

enum Link { case up, down }
func link(_ c: CGContext, _ a: CGPoint, _ b: CGPoint, _ state: Link) {
    if state == .up { c.stroke([a, b], magenta, 5) } else {
        c.stroke([a, b], down, 4, dash: [3, 15]); c.cross(mix(a, b, 0.5), 13, magenta, 6)
    }
}
func pill(_ c: CGContext, _ p: CGPoint, _ s: String) {
    let w = max(48, c.width(s, bold, 26) + 34), r = CGRect(x: p.x - w / 2, y: p.y - 23, width: w, height: 46)
    c.fill(r, magenta, 23); c.text(s, bold, 26, p.x, p.y + 9, paper, .center)
}
/// The three messages of a sync, one after another.
func sync(_ c: CGContext, _ t: Double, _ start: Double, _ each: Double, _ a: CGPoint, _ b: CGPoint, _ says: [String]) {
    for i in 0..<3 {
        let u = (t - start - Double(i) * each) / each
        if u >= 0 && u < 1 { let e = ease(u / 0.9); pill(c, i % 2 == 0 ? mix(a, b, 0.1 + 0.8 * e) : mix(b, a, 0.1 + 0.8 * e), "\(i + 1)")
            if !says.isEmpty { c.faded(window(u, 0, 1, 0.12)) { c.text("\(i + 1). \(says[i])", bold, 28, 1248, 582, magenta, .center) } }
        }
    }
}

struct Caption { let start, end: Double; let head, sub: String }
func captions(_ c: CGContext, _ t: Double, _ all: [Caption], x: CGFloat) {
    for k in all where t > k.start && t < k.end {
        c.faded(window(t, k.start, k.end, 0.3)) {
            c.text(k.head, bold, 50, x, k.sub.isEmpty ? 112 : 84); c.text(k.sub, regular, 34, x, 136, soft)
        }
    }
}

// MARK: Scenes. Each draws one moment, t seconds after it starts.

func title(_ c: CGContext, _ t: Double) {
    c.fill(CGRect(x: 0, y: 0, width: W, height: H), paper)
    c.saveGState(); c.translateBy(x: 0, y: 330); drawChart(c); c.restoreGState()
    hull(c, P(760 - CGFloat(t) * 9, 610), .pi, ""); hull(c, P(1100 + CGFloat(t) * 9, 590), 0, "")
    towerIcon(c, P(300, 850)); vehicleIcon(c, P(930, 905)); commandIcon(c, P(1620, 860))
    c.text("Mini Corrosion for DDIL", bold, 112, 90, 210)
    c.text("Keeping one shared map when the network keeps failing", regular, 50, 94, 300, soft)
}

func ddil(_ c: CGContext, _ t: Double) {
    c.fill(CGRect(x: 0, y: 0, width: W, height: H), paper)
    c.text("Some networks can\u{2019}t be relied on.", bold, 72, 90, 170)
    c.text("The military calls them DDIL.", regular, 44, 92, 246, soft)
    let words = [("Denied", "There is no link."), ("Degraded", "Messages get lost."), ("Intermittent", "The link comes and goes."), ("Limited", "Very little fits.")]
    for (i, w) in words.enumerated() {
        let x: CGFloat = 90 + CGFloat(i) * 440, appear = 0.8 + Double(i) * 1.5
        c.faded(ease((t - appear) / 0.4)) {
            let a = P(x + 34, 500), b = P(x + 356, 500), u = t - appear
            let on = i != 0 && !(i == 2 && u.truncatingRemainder(dividingBy: 2.2) > 1.2)
            c.stroke([a, b], on ? magenta : down, i == 3 ? 3 : 6, dash: on ? [] : [3, 15])
            if i == 0 { c.cross(P(x + 195, 500), 20, magenta, 8) }
            if on && i > 0 {
                let gap = i == 3 ? 2.6 : 0.8, speed = i == 3 ? 3.6 : 1.4
                for k in 0..<12 {
                    let v = (u - Double(k) * gap) / speed
                    if v <= 0 || v >= 1 { continue }
                    let lost = i == 1 && k % 2 == 0
                    if lost && v > 0.5 { if v < 0.75 { c.cross(P(x + 195, 500), 13, magenta, 6) } } else {
                        let p = mix(a, b, v); c.setFillColor(magenta); c.fillEllipse(in: CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24))
                    }
                }
            }
            for p in [a, b] { c.setFillColor(ink); c.fillEllipse(in: CGRect(x: p.x - 30, y: p.y - 30, width: 60, height: 60)) }
            c.text(w.0, bold, 52, x, 650); c.text(w.1, regular, 34, x, 704, soft)
        }
    }
    c.faded(ease((t - 7.5) / 0.5)) { c.text("Each node has to keep working alone, then agree with the others later.", bold, 48, 90, 900) }
}

let story: [Caption] = [
    Caption(start: 0.2, end: 7.4, head: "Three nodes share one map of two boats.", sub: "Each keeps its own full copy, so it can work alone."),
    Caption(start: 7.5, end: 10.6, head: "Then every link goes down.", sub: ""),
    Caption(start: 10.7, end: 15.6, head: "The tower keeps watching.", sub: "It sees boat 12 turn south, and guesses that it is hostile."),
    Caption(start: 15.7, end: 20.4, head: "The operator keeps working too.", sub: "They mark boat 12 as friendly, and remove boat 7."),
    Caption(start: 20.5, end: 23.9, head: "Now the maps disagree, and neither side knows.", sub: ""),
    Caption(start: 24, end: 28.2, head: "The tower keeps retrying. Nothing gets through.", sub: "It waits longer between tries, so it doesn\u{2019}t flood the link."),
    Caption(start: 28.3, end: 32.9, head: "Old headings expire instead of looking current.", sub: "Each report says how many seconds it is good for."),
    Caption(start: 33, end: 37.9, head: "The vehicle drives to where it can reach both.", sub: ""),
    Caption(start: 38, end: 43, head: "It syncs with the tower.", sub: "They compare versions, then swap only what differs."),
    Caption(start: 43.1, end: 50.8, head: "Then it syncs with the command post.", sub: "Each report has its own version and one writer, so nothing is overwritten."),
    Caption(start: 50.9, end: 55.4, head: "Both labels are kept. The operator\u{2019}s is shown first.", sub: "The map still says that the tower disagrees."),
    Caption(start: 55.5, end: 61, head: "The vehicle tells the tower what the command post has.", sub: "So the tower can stop, though it never got an answer itself."),
    Caption(start: 61.1, end: 66.5, head: "All three maps match.", sub: "Boat 7 stays removed, even though the tower kept reporting it."),
]
let STORY = 66.5

/// The story's own clock, in seconds after 12:00.
func storySecond(_ t: Double) -> Double {
    let keys: [(Double, Double)] = [(0, 0), (7.4, 0), (7.9, 60), (10.4, 60), (11, 120), (24, 120), (33, 480), (38, 600), (55.4, 600), (56.6, 720), (99, 720)]
    for (a, b) in zip(keys, keys.dropFirst()) where t <= b.0 { return a.1 + (b.1 - a.1) * clamp((t - a.0) / (b.0 - a.0)) }
    return 720
}

func storyScene(_ c: CGContext, _ t: Double) {
    let s = storySecond(t), minute = Int(s) / 60
    c.fill(CGRect(x: 0, y: 0, width: W, height: H), paper)
    c.text(String(format: "12:%02d", minute), digits, 112, 40, 130)
    captions(c, t, story, x: 350)
    drawChart(c)

    // The boats, as they really are.
    let turn = ease((t - 10.9) / 0.9)
    hull(c, P(770 - CGFloat(s) * 0.27, 292), .pi, "Boat 7")
    hull(c, P(1010 + CGFloat(min(s, 120)) * 0.8, 292 + CGFloat(max(0, s - 120)) * 0.17), .pi / 2 * CGFloat(turn), "Boat 12", turn)

    let away = ease((s - 60) / 200) * (1 - ease((s - 480) / 115))
    let tower = P(300, 520), vehicle = P(mix(930, 640, away), 590), command = P(1620, 520)
    let ta = P(tower.x, tower.y - 90), va = P(vehicle.x - 30, vehicle.y - 72), ca = P(command.x + 34, command.y - 88)
    let broken = t > 7.8, met = t > 38
    link(c, ta, ca, broken ? .down : .up)
    if !broken || met { link(c, ta, va, .up); link(c, va, ca, .up) } else { c.faded(1 - ease((t - 8.6) / 0.6)) { link(c, ta, va, .down); link(c, va, ca, .down) } }

    if broken && t < 59.4 {
        // The real number of messages is in the counter. These only show that each one is lost.
        for k in 0..<60 {
            let u = (t - 8.4 - Double(k) * 1.1) / 0.9
            if u > 0 && u < 1 && !(t > 43 && t < 55) { let p = mix(ta, ca, 0.03 + 0.4 * u); c.faded(1 - ease((u - 0.7) / 0.3)) { c.setFillColor(magenta); c.fillEllipse(in: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)) } }
        }
    }
    let says = ["What I have", "What you\u{2019}re missing, what I need", "What you asked for"]
    sync(c, t, 1.2, 0.6, ta, va, []); sync(c, t, 3.2, 0.66, va, ca, [])
    sync(c, t, 39, 1.13, ta, va, [])
    sync(c, t, 43.6, 2.2, ca, va, says)
    sync(c, t, 56.8, 0.86, va, ta, [])

    towerIcon(c, tower); vehicleIcon(c, vehicle); commandIcon(c, command)
    c.text("Tower", bold, 28, tower.x, tower.y + 34, ink, .center)
    c.text("Vehicle", bold, 28, vehicle.x - 56, vehicle.y - 4, ink, .right)
    c.text("Command post", bold, 28, command.x, command.y + 34, ink, .center)

    c.faded(ease((t - 24) / 0.4)) {
        let m = lastAt[min(720, Int(s))], left = t < 59.4 ? lastAt[719].left : m.left
        let r = CGRect(x: 62, y: 206, width: 404, height: 124)
        c.fill(r, paper); c.outline(r, ink, 2.5)
        c.text("Tower to command post", bold, 27, 80, 242)
        c.text("sent \(m.sent), arrived 0", regular, 27, 80, 276)
        c.text("reports left to send: \(left)", regular, 27, 80, 310)
    }
    for i in 0..<3 { panel(c, i, t) }
    if t > 61.1 { for i in 0..<3 { c.outline(CGRect(x: panelX(i) - 3, y: panelY - 3, width: 606, height: 386), rgb(0x0B5C94, CGFloat(ease((t - 61.1) / 0.5))), 9) } }
}

func slowScene(_ c: CGContext, _ t: Double) {
    c.fill(CGRect(x: 0, y: 0, width: W, height: H), paper)
    let s = t < 4.5 ? 0 : t < 10.5 ? (t - 4.5) / 6 * 60 : t < 15 ? 60 + (t - 10.5) / 4.5 * 90 : 150
    captions(c, t, [
        Caption(start: 0.2, end: 15.1, head: "What if the link is too slow for everything?", sub: "1,000 new headings, each good for 5 to 300 seconds. The link fits 7 or 8 a second, for one minute."),
        Caption(start: 15.2, end: 99, head: "Send what stays true longest.", sub: "Nobody knows when a link will drop, so make each message count as if it were the last."),
    ], x: 90)
    for side in 0..<2 {
        let x: CGFloat = side == 0 ? 90 : 1000, on = slow[side][Int(s)], started = t > 4.5
        c.text(side == 0 ? "Soonest to expire first" : "Longest lasting first", bold, 44, x, 250)
        c.text(side == 0 ? "One approach" : "The better approach", regular, 32, x, 296, soft)
        for n in 0..<1000 {
            let r = CGRect(x: x + CGFloat(n % 50) * 16.6, y: 330 + CGFloat(n / 50) * 16.6, width: 12.6, height: 12.6)
            c.setFillColor(started && on[n] ? dotOn : dotOff); c.fillEllipse(in: r)
        }
        c.text(started ? "\(on.filter { $0 }.count)" : "0", digits, 128, x, 800, dotOn)
        c.text("boats with a current heading", regular, 34, x + 230, 796, soft)
    }
    let a: CGFloat = 90, b: CGFloat = 1824, y: CGFloat = 930, drop = a + (b - a) * 60 / 150, now = a + (b - a) * CGFloat(s / 150)
    c.stroke([P(a, y), P(drop, y)], magenta, 10); c.stroke([P(drop + 14, y), P(b, y)], down, 5, dash: [3, 15])
    c.setFillColor(ink); c.fillEllipse(in: CGRect(x: now - 17, y: y - 17, width: 34, height: 34))
    c.text("link up for 60 seconds", bold, 30, a, y + 58, magenta); c.text("link down", bold, 30, drop + 14, y + 58, soft)
    c.text("\(Int(s)) s", digits, 44, min(max(now, a + 20), b - 40), y - 34, ink, .center)
}

let scenes: [(Double, (CGContext, Double) -> Void)] = [(4.5, title), (11.5, ddil), (STORY, storyScene), (21.5, slowScene)]
let total = scenes.reduce(0) { $0 + $1.0 }

func frame(_ c: CGContext, _ time: Double) {
    var start = 0.0
    for (i, scene) in scenes.enumerated() {
        if time < start + scene.0 || i == scenes.count - 1 {
            let t = time - start
            scene.1(c, t)
            let shade = max(i == 0 ? 0 : 1 - ease(t / 0.35), i == scenes.count - 1 ? 0 : 1 - ease((scene.0 - t) / 0.35))
            if shade > 0 { c.setFillColor(paper.copy(alpha: CGFloat(shade))!); c.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
            return
        }
        start += scene.0
    }
}

// MARK: The voice

/// What the narrator says in each scene, and by when it has to be finished.
struct Line { let scene: Int; let at, end: Double; let words: String }
let lines: [Line] = [
    Line(scene: 0, at: 0.5, end: 4.4, words: "Mini Corrosion keeps one shared map when the network keeps failing."),
    Line(scene: 1, at: 0.4, end: 7.3, words: "The military calls networks like this DDIL. Denied, degraded, intermittent, limited."),
    Line(scene: 1, at: 7.5, end: 11.4, words: "Each node has to work alone, then agree with the others later."),
    Line(scene: 2, at: 0.4, end: 7.4, words: "A tower, a vehicle and a command post share one map of two boats. Each keeps its own full copy."),
    Line(scene: 2, at: 7.6, end: 10.6, words: "Then every link goes down."),
    Line(scene: 2, at: 10.8, end: 15.6, words: "The tower sees boat twelve turn south, and guesses that it's hostile."),
    Line(scene: 2, at: 15.8, end: 20.4, words: "The operator marks it as friendly, and removes boat seven."),
    Line(scene: 2, at: 20.6, end: 23.9, words: "Now the maps disagree, and neither side knows."),
    Line(scene: 2, at: 24.1, end: 28.2, words: "The tower keeps retrying, but nothing gets through."),
    Line(scene: 2, at: 28.4, end: 32.9, words: "Old headings expire, so nobody mistakes them for current ones."),
    Line(scene: 2, at: 33.1, end: 37.9, words: "Then the vehicle drives to where it can reach both sides."),
    Line(scene: 2, at: 38.1, end: 43, words: "It syncs with the tower first. They swap only what differs."),
    Line(scene: 2, at: 43.2, end: 50.8, words: "Then it syncs with the command post. Every report has its own version and only one writer, so nothing gets overwritten."),
    Line(scene: 2, at: 51, end: 55.4, words: "Both labels are kept. The operator's is shown first."),
    Line(scene: 2, at: 55.6, end: 61, words: "The vehicle tells the tower what the command post has, so the tower can stop."),
    Line(scene: 2, at: 61.2, end: 66.2, words: "All three maps match, and boat seven stays removed."),
    Line(scene: 3, at: 0.3, end: 8.2, words: "What if the link is too slow for everything? Say a thousand headings change, and the link is up for one minute."),
    Line(scene: 3, at: 8.5, end: 15.1, words: "One approach is to send the soonest to expire first. But once the link drops, those headings all go stale."),
    Line(scene: 3, at: 15.3, end: 20.4, words: "The better approach is to send the longest lasting first, since the link could drop at any time."),
]
let RATE = 44100

/// Puts the recording of every line where it belongs in the video. The clips are 01.m4a, 02.m4a and so on.
func narration(_ folder: String) -> [Float] {
    var track = [Float](repeating: 0, count: Int(total * Double(RATE)))
    for (i, line) in lines.enumerated() {
        let path = folder + String(format: "/%02d.m4a", i + 1)
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), f.length > 0, Int(f.processingFormat.sampleRate) == RATE,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { fail("can't read \(path)") }
        let extra = line.at + Double(b.frameLength) / Double(RATE) - line.end
        if extra > 0 { fail(String(format: "%.1f seconds too long: %@", extra, line.words)) }
        let start = Int((scenes[..<line.scene].reduce(0) { $0 + $1.0 } + line.at) * Double(RATE))
        for k in 0..<Int(b.frameLength) { track[start + k] = b.floatChannelData![0][k] }
    }
    return track
}

/// Part of the sound, in the form the video file wants.
func soundBuffer(_ part: ArraySlice<Float>, _ format: CMAudioFormatDescription) -> CMSampleBuffer {
    let bytes = part.count * 4
    var block: CMBlockBuffer?, sample: CMSampleBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    part.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format, sampleCount: part.count,
        presentationTimeStamp: CMTime(value: CMTimeValue(part.startIndex), timescale: CMTimeScale(RATE)), packetDescriptions: nil, sampleBufferOut: &sample)
    return sample!
}

// MARK: Output

if let i = args.firstIndex(of: "--stills"), args.count > i + 1 {
    for s in args[i + 1].split(separator: ",") {
        let c = newContext(); frame(c, Double(s)!)
        let url = URL(fileURLWithPath: args[3]).deletingLastPathComponent().appendingPathComponent("still-\(s).png")
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}

guard let v = args.firstIndex(of: "--voice"), args.count > v + 1 else { fail("missing --voice FOLDER") }
let sound = narration(args[v + 1])
let out = URL(fileURLWithPath: args[3]); try? FileManager.default.removeItem(at: out)
let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(W), AVVideoHeightKey: Int(H),
    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 550_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoMaxKeyFrameIntervalKey: FPS * 12],
])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(W), kCVPixelBufferHeightKey as String: Int(H)])
let voiceInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: RATE, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000])
writer.add(input); writer.add(voiceInput); writer.shouldOptimizeForNetworkUse = true
if !writer.startWriting() { fail("can't write: \(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)
// The sound goes in at the same time as the pictures, because the file mixes the two.
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(RATE), channels: 1, interleaved: true)!.formatDescription
let voiceDone = DispatchSemaphore(value: 0)
nonisolated(unsafe) var said = 0
voiceInput.requestMediaDataWhenReady(on: DispatchQueue(label: "voice")) {
    while voiceInput.isReadyForMoreMediaData {
        if said == sound.count { voiceInput.markAsFinished(); voiceDone.signal(); return }
        let end = min(said + RATE / 2, sound.count)
        if !voiceInput.append(soundBuffer(sound[said..<end], format)) { fail("sound at \(said / RATE) seconds: \(String(describing: writer.error))") }
        said = end
    }
}
let frames = Int(total * Double(FPS)), batch = 8
var first = 0
while first < frames {
    let n = min(batch, frames - first)
    var buffers = [CVPixelBuffer?](repeating: nil, count: n)
    for i in 0..<n { CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffers[i]) }
    let ready = buffers.map { $0! }, base = first
    DispatchQueue.concurrentPerform(iterations: n) { i in
        let b = ready[i]; CVPixelBufferLockBaseAddress(b, [])
        autoreleasepool { frame(newContext(CVPixelBufferGetBaseAddress(b), CVPixelBufferGetBytesPerRow(b)), Double(base + i) / Double(FPS)) }
        CVPixelBufferUnlockBaseAddress(b, [])
    }
    for i in 0..<n {
        while !input.isReadyForMoreMediaData { usleep(2000) }
        if !adaptor.append(ready[i], withPresentationTime: CMTime(value: CMTimeValue(first + i), timescale: CMTimeScale(FPS))) { fail("frame \(first + i): \(String(describing: writer.error))") }
    }
    first += n
}
input.markAsFinished(); voiceDone.wait()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
if writer.status != .completed { fail("not finished: \(String(describing: writer.error))") }
print("\(out.lastPathComponent): \(Int(total.rounded())) seconds, \(frames) frames")
