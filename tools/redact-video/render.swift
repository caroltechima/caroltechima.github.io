// Demo-video renderer: raw screen recordings -> edited 1920x1080 MP4.
// Swaps real names for made-up ones with Vision text recognition, then adds camera moves,
// highlights, caption pills, speed badges and side-by-side "compare" scenes.
// usage: render <edl.json> <out.mp4> [--stills t1,t2,...  (writes PNGs next to out, no video)]
import AVFoundation
import AppKit
import Vision

// MARK: - EDL

struct Rule: Codable {
  var find: String            // regex
  var replace: String         // replacement text
  var coverLeft: Double?      // also cover N line-heights to the left (logo marks)
  var caseInsensitive: Bool?
  var measureAs: String?
  var logo: Bool?
}
struct CamKey: Codable { var t: Double; var rect: [Double] }   // rect in source px: x, y, w (h = w*9/16)
struct Highlight: Codable { var from: Double; var to: Double; var rect: [Double]; var dim: Bool? }
struct Caption: Codable { var n: Int; var text: String }
struct Side: Codable { var src: String; var t: Double; var crop: [Double]; var title: String; var sub: String; var accent: Bool? }
struct Panel: Codable { var lines: [[String]] }   // [[style, text]] style: h, b, p, k (key: value), s (small), gap
struct Segment: Codable {
  var type: String            // clip | compare | panel
  var src: String?
  var `in`: Double?
  var out: Double?
  var speed: Double?
  var dur: Double?            // compare/panel duration
  var camera: [CamKey]?
  var highlights: [Highlight]?
  var caption: Caption?
  var badge: String?
  var left: Side?
  var right: Side?
  var panel: Panel?
  var panelBg: Side?          // background still for panel scenes
  var fade: Double?           // crossfade into this segment, seconds (default 0.25)
  var covers: [[Double]]?     // logos and marks to hide: [x, y, w, h] in source px, filled with the colour around them
  var letterbox: Bool?        // allow a camera wider than the recording's 16:9 (thin bars top and bottom)
}
struct EDL: Codable {
  var fps: Double
  var sources: [String: String]
  var rules: [Rule]
  var segments: [Segment]
  var font: String?
  var dupFrames: [Int]?
}

let args = CommandLine.arguments
let edl = try! JSONDecoder().decode(EDL.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let outPath = args[2]
var stillTimes: [Double]? = nil
if let i = args.firstIndex(of: "--stills"), i + 1 < args.count { stillTimes = args[i + 1].split(separator: ",").map { Double($0)! } }

let OW = 1920, OH = 1080
let fps = edl.fps
let uiFont = edl.font ?? "Inter"
let colorSpace = CGColorSpaceCreateDeviceRGB()

// MARK: - Sources

final class Source {
  let gen: AVAssetImageGenerator
  let size: CGSize
  var cache: [Int: CGImage] = [:]
  init(path: String) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 120)
    gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 120)
    let track = asset.tracks(withMediaType: .video)[0]
    size = track.naturalSize.applying(track.preferredTransform)
  }
  func frame(_ t: Double) -> CGImage {
    let key = Int((t * 60).rounded())
    if let c = cache[key] { return c }
    let img = try! gen.copyCGImage(at: CMTime(seconds: Double(key) / 60, preferredTimescale: 600), actualTime: nil)
    if cache.count > 6 { cache.removeAll() }
    cache[key] = img
    return img
  }
}
var sources: [String: Source] = [:]
for (k, p) in edl.sources { sources[k] = Source(path: p) }

// MARK: - Bitmap helpers

func makeCtx(_ w: Int, _ h: Int) -> CGContext {
  CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
struct RGB { var r: Double; var g: Double; var b: Double
  var cg: CGColor { CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
  func dist(_ o: RGB) -> Double { abs(r - o.r) + abs(g - o.g) + abs(b - o.b) }
}
// Pixel access on a context whose memory is top-left origin rows (CGContext bitmap memory row 0 = top).
final class Pixels {
  let ptr: UnsafeMutablePointer<UInt8>; let w: Int; let h: Int; let bpr: Int
  init(_ ctx: CGContext) { ptr = ctx.data!.assumingMemoryBound(to: UInt8.self); w = ctx.width; h = ctx.height; bpr = ctx.bytesPerRow }
  func at(_ x: Int, _ y: Int) -> RGB {
    let xx = max(0, min(w - 1, x)), yy = max(0, min(h - 1, y))
    let p = ptr + yy * bpr + xx * 4
    return RGB(r: Double(p[0]), g: Double(p[1]), b: Double(p[2]))
  }
}
func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
func stroke(_ v: [Double]) -> Double {
  let m = median(v); let k = v.filter { $0 <= m * 2 }
  return k.isEmpty ? m : k.reduce(0, +) / Double(k.count)
}

// MARK: - Name replacement

struct Hit { var rect: CGRect; var line: CGRect; var text: String; var original: String; var coverLeft: Double; var lineText: String = ""; var logo: Bool = false }
let compiled: [(NSRegularExpression, Rule)] = edl.rules.map {
  (try! NSRegularExpression(pattern: $0.find, options: ($0.caseInsensitive ?? false) ? [.caseInsensitive] : []), $0)
}

func findHits(_ img: CGImage) -> [Hit] {
  let W = Double(img.width), H = Double(img.height)
  let req = VNRecognizeTextRequest()
  req.recognitionLevel = .accurate
  req.usesLanguageCorrection = false
  req.minimumTextHeight = 0.004
  var readOK = false
  for attempt in 0..<4 where !readOK {   // a failed read must never pass as "no text" (that would leak a name)
    do { try VNImageRequestHandler(cgImage: img).perform([req]); readOK = req.results != nil } catch { if attempt < 3 { usleep(300_000) } }
  }
  if !readOK { fatalError("text recognition failed; stopping rather than risk an unreplaced name") }
  var hits: [Hit] = []
  func px(_ b: CGRect) -> CGRect { CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H) }
  for obs in req.results ?? [] {
    var done = false
    for cand in obs.topCandidates(3) where !done {
      let s = cand.string
      let ns = s as NSString
      var used: [NSRange] = []
      for (re, rule) in compiled {
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
          if used.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
          used.append(m.range)
          guard let r = Range(m.range, in: s), let box0 = try? cand.boundingBox(for: r)?.boundingBox else { continue }
          var rect = px(box0)
          let lineR = px(obs.boundingBox)
          // Vision sometimes returns the whole line for a sub-word (no space around it): place it by character widths
          if m.range.length < ns.length * 4 / 5 && rect.width > lineR.width * 0.9 {
            let f = NSFont.systemFont(ofSize: 20)
            let full = textWidth(s, f), pre = textWidth(ns.substring(to: m.range.location), f), mid = textWidth(ns.substring(with: m.range), f)
            rect = CGRect(x: lineR.minX + lineR.width * pre / full, y: rect.minY, width: lineR.width * mid / full, height: rect.height)
          }
          hits.append(Hit(rect: rect, line: lineR, text: re.replacementString(for: m, in: s, offset: 0, template: rule.replace), original: rule.measureAs ?? String(s[r]), coverLeft: rule.coverLeft ?? 0, lineText: s, logo: rule.logo ?? false))
          done = true
        }
      }
    }
  }
  return hits
}

// Temporal hold: keep a hit alive across frames where recognition misses it, as long as the pixels under it are unchanged.
final class HitMemory {
  var prev: [(Hit, [UInt8])] = []
  func signature(_ px: Pixels, _ r: CGRect) -> [UInt8] {
    var s: [UInt8] = []
    let x0 = Int(r.minX), y0 = Int(r.minY), x1 = Int(r.maxX), y1 = Int(r.maxY)
    for j in 0..<6 { for i in 0..<16 {
      let c = px.at(x0 + (x1 - x0) * i / 15, y0 + (y1 - y0) * j / 5)
      s.append(UInt8((c.r + c.g + c.b) / 3))
    } }
    return s
  }
  func merge(_ fresh: [Hit], _ px: Pixels) -> [Hit] {
    var out = fresh
    for (h, sig) in prev {
      if fresh.contains(where: { $0.rect.intersects(h.rect) }) { continue }
      // follow the word if it moved (scrolling, animated menus): search nearby offsets for the same pixels
      var best = (Int.max, 0, 0)
      for dy in stride(from: -90, through: 90, by: 3) { for dx in stride(from: -24, through: 24, by: 4) {
        let now = signature(px, h.rect.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy)))
        let diff = zip(sig, now).map { abs(Int($0) - Int($1)) }.reduce(0, +) / max(1, sig.count)
        if diff < best.0 { best = (diff, dx, dy) }
      } }
      if best.0 < 9 {
        var m = h
        m.rect = h.rect.offsetBy(dx: CGFloat(best.1), dy: CGFloat(best.2))
        m.line = h.line.offsetBy(dx: CGFloat(best.1), dy: CGFloat(best.2))
        if !out.contains(where: { $0.rect.intersects(m.rect) }) { out.append(m) }
      }
    }
    prev = out.map { ($0, signature(px, $0.rect)) }
    return out
  }
}
var memories: [String: HitMemory] = [:]
var hitCache: [String: [Hit]] = [:]

var fontMemo: [String: NSFont] = [:]
func font(_ size: CGFloat, _ weight: NSFont.Weight, family: String = uiFont) -> NSFont {
  let key = "\(family)|\(weight.rawValue)|\(size)"
  if let f = fontMemo[key] { return f }
  let d = NSFontDescriptor(fontAttributes: [.family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]])
  let f = NSFont(descriptor: d, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
  fontMemo[key] = f
  return f
}

// Draw text in a top-left-origin context (flipped NSGraphicsContext).
func drawText(_ ctx: CGContext, _ s: String, at p: CGPoint, font f: NSFont, color: CGColor, kern: CGFloat = 0, scaleX: CGFloat = 1) {
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
  ctx.saveGState()
  ctx.translateBy(x: p.x, y: p.y); ctx.scaleBy(x: scaleX, y: 1)
  (s as NSString).draw(at: .zero, withAttributes: [.font: f, .foregroundColor: NSColor(cgColor: color)!, .kern: kern])
  ctx.restoreGState()
  NSGraphicsContext.restoreGraphicsState()
}
func textWidth(_ s: String, _ f: NSFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: f]).width }
var inkMemo: [String: (Int, Int, Double)] = [:]
// (ink pixel count, ink width) of a string rendered with a font
func inkBox(_ s: String, _ f: NSFont) -> (Int, Int, Double) {
  let key = "\(s)|\(f.fontName)|\(Int(f.pointSize * 10))"
  if let v = inkMemo[key] { return v }
  let w = Int(textWidth(s, f)) + 16, h = Int(f.ascender - f.descender) + 8
  let c = makeCtx(max(w, 1), max(h, 1))
  c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
  drawText(c, s, at: CGPoint(x: 8, y: 4), font: f, color: CGColor(red: 0, green: 0, blue: 0, alpha: 1))
  let p = c.data!.assumingMemoryBound(to: UInt8.self)
  var n = 0, x0 = Int.max, x1 = -1
  var runs: [Int] = []
  // baseline sits at 4 + ascender; sample rows across the x-height band for stroke runs
  let base = 4 + Int(f.ascender), xh = Int(f.xHeight)
  for y in 0..<c.height {
    var run = 0
    let inBand = y > base - xh + xh / 5 && y < base - xh / 5
    for x in 0..<c.width {
      let on = p[y * c.bytesPerRow + x * 4 + 3] > 115
      if on { n += 1; x0 = min(x0, x); x1 = max(x1, x); run += 1 } else if run > 0 { if inBand { runs.append(run) }; run = 0 }
    }
  }
  let v = (n, max(1, x1 - x0 + 1), stroke(runs.map(Double.init)))
  inkMemo[key] = v
  return v
}

// One name in one place on screen = one cluster: its geometry and style are the medians over every frame it appears in.
final class Cluster {
  var lx: [Int] = [], rx: [Int] = [], tp: [Int] = [], bt: [Int] = [], ft: [Int] = [], fb: [Int] = []
  var cy: [CGFloat] = [], x0: [CGFloat] = [], x1: [CGFloat] = [], sz: [CGFloat] = [], wt: [CGFloat: Int] = [:]
  var ts: [Double] = [], hit: Hit? = nil
  var region = CGRect.zero, patches: [[UInt8]] = [], ref: [UInt8]? = nil
  var still: Bool {
    guard lx.count >= 3 else { return false }
    func iqr(_ v: [CGFloat]) -> CGFloat { let s = v.sorted(); return s[s.count * 3 / 4] - s[s.count / 4] }
    return iqr(cy) <= 3 && iqr(x0) <= 4
  }
  func gray(_ px: Pixels) -> [UInt8] {
    var g: [UInt8] = []
    for y in Int(region.minY)..<Int(region.maxY) { for x in Int(region.minX)..<Int(region.maxX) { let c = px.at(x, y); g.append(UInt8((c.r + c.g + c.b) / 3)) } }
    return g
  }
  func reference() -> [UInt8]? {
    if ref == nil, patches.count >= 3 {
      ref = (0..<patches[0].count).map { i in let v = patches.map { $0[i] }.sorted(); return v[v.count / 2] }
    }
    return ref
  }
}
var clusters: [String: [Cluster]] = [:]
let hideLogo = true
func medI(_ v: [Int]) -> Int { let s = v.sorted(); return s[s.count / 2] }
func medC(_ v: [CGFloat]) -> CGFloat { let s = v.sorted(); return s[s.count / 2] }
// strict: same word (pass 1 grouping). loose: also a partial match that sits inside a known word (pass 2: cover the whole word).
func cluster(_ key: String, _ r: CGRect, loose: Bool = false) -> Cluster? {
  var best: (CGFloat, Cluster)? = nil
  for c in clusters[key] ?? [] where !c.cy.isEmpty {
    let dy = abs(medC(c.cy) - r.midY)
    let overlap = min(medC(c.x1), r.maxX) - max(medC(c.x0), r.minX)
    let mw = medC(c.x1) - medC(c.x0)
    let sameWord = abs(r.width - mw) < max(8, mw * 0.2) && abs(r.minX - medC(c.x0)) < max(8, r.height)
    let inside = r.minX >= medC(c.x0) - 8 && r.maxX <= medC(c.x1) + 8 && c.lx.count >= 8
    // mostly the same box as a well-known still word (recognition drew the box a little differently this frame)
    let mostly = c.lx.count >= 8 && c.still && overlap > 0 && overlap / max(1, min(r.width, mw)) > 0.7
    // strict: nearest same-word group. loose: the widest group that holds this match (never a narrower one)
    let score = loose ? -mw : dy
    if dy < r.height * 0.45 && overlap > 0 && (loose ? (inside || sameWord || mostly) : sameWord) && (best == nil || score < best!.0) { best = (score, c) }
  }
  return best?.1
}
// Same name at the same text size keeps one style across frames (no flicker).
var styleMemo: [String: ([CGFloat], [CGFloat: Int])] = [:]
var collecting = false   // first pass: gather styles; second pass: draw from the settled values

// Returns the source frame with names swapped, as a top-left-origin context image.
func cleanFrame(_ srcKey: String, _ t: Double) -> CGImage {
  let src = sources[srcKey]!
  let img = src.frame(t)
  let W = img.width, H = img.height
  let ctx = makeCtx(W, H)
  ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
  let px = Pixels(ctx)
  let key = "\(srcKey)@\(Int((t * 60).rounded()))"
  let fresh = hitCache[key] ?? findHits(img)
  hitCache[key] = fresh
  let mem = memories[srcKey] ?? HitMemory(); memories[srcKey] = mem
  var hits = mem.merge(fresh, px)
  if !collecting {
    for (k, cs) in clusters where k.hasPrefix(srcKey + "|") {
      for c in cs where c.still && c.lx.count >= 8 {
        guard let h0 = c.hit else { continue }
        var g = h0
        g.rect = CGRect(x: medC(c.x0), y: medC(c.cy) - h0.rect.height / 2, width: medC(c.x1) - medC(c.x0), height: h0.rect.height)
        if hits.contains(where: { $0.rect.intersects(g.rect.insetBy(dx: -g.rect.height, dy: 0)) }) { continue }   // only where nothing was recognised
        guard let b = c.ts.filter({ $0 < t }).max(), let a = c.ts.filter({ $0 > t }).min(), a - b <= 0.8 else { continue }
        hits.append(g)
      }
    }
  }
  if hits.isEmpty { return ctx.makeImage()! }
  // Work in top-left coordinates from here.
  ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
  let snapshot = ctx.makeImage()!
  for h in hits {
    let r = h.rect
    if h.logo {
      // A logo: mark + wordmark, placed from the word's right edge (stable even when recognition varies).
      let hgt = max(8, r.height)
      let f = font(hgt * 0.74, .semibold)
      let wordW = textWidth(h.original.lowercased(), f)
      let markD = hgt * 1.0, gap = hgt * 0.32
      let right = r.maxX + 3
      let left = right - wordW - gap - markD - 4
      let fillR = CGRect(x: left, y: r.midY - hgt * 0.78, width: right - left, height: hgt * 1.56)
      var rs: [Double] = [], gs: [Double] = [], bs: [Double] = []
      for x in stride(from: Int(fillR.minX) - 3, through: Int(fillR.maxX) + 3, by: 2) { for y in [Int(fillR.minY) - 3, Int(fillR.maxY) + 3] { let c = px.at(x, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
      let lbg = RGB(r: median(rs), g: median(gs), b: median(bs))
      ctx.setFillColor(lbg.cg); ctx.fill(fillR)
      if hideLogo { continue }
      let mc = CGRect(x: left + 2, y: r.midY - markD / 2, width: markD, height: markD)
      ctx.setFillColor(CGColor(red: 0.90, green: 0.21, blue: 0.17, alpha: 1)); ctx.fillEllipse(in: mc)
      ctx.setFillColor(lbg.cg); ctx.fillEllipse(in: mc.insetBy(dx: markD * 0.27, dy: markD * 0.27))
      let lum = (lbg.r * 0.3 + lbg.g * 0.59 + lbg.b * 0.11)
      let tc = lum < 128 ? CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1) : CGColor(red: 0.1, green: 0.1, blue: 0.13, alpha: 1)
      drawText(ctx, h.text, at: CGPoint(x: mc.maxX + gap, y: r.midY - (f.ascender - f.descender) / 2), font: f, color: tc)
      continue
    }
    var box = r.insetBy(dx: -2, dy: -r.height * 0.14)
    if h.coverLeft > 0 { box.origin.x -= r.height * h.coverLeft; box.size.width += r.height * h.coverLeft }
    // background: median of a ring just outside the box
    var rs: [Double] = [], gs: [Double] = [], bs: [Double] = []
    let x0 = Int(box.minX) - 3, x1 = Int(box.maxX) + 3, y0 = Int(box.minY) - 3, y1 = Int(box.maxY) + 3
    for x in stride(from: x0, through: x1, by: 2) { for y in [y0, y1] { let c = px.at(x, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
    for y in stride(from: y0, through: y1, by: 2) { for x in [x0, x1] { let c = px.at(x, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
    var bg = RGB(r: median(rs), g: median(gs), b: median(bs))
    do {
      var bins: [Int: (Int, Double, Double, Double)] = [:]
      for y in stride(from: Int(box.minY), through: Int(box.maxY), by: 1) { for x in stride(from: Int(box.minX), through: Int(box.maxX), by: 2) {
        let c = px.at(x, y); let k = (Int(c.r) >> 3) << 10 | (Int(c.g) >> 3) << 5 | (Int(c.b) >> 3)
        let e = bins[k] ?? (0, 0, 0, 0); bins[k] = (e.0 + 1, e.1 + c.r, e.2 + c.g, e.3 + c.b)
      } }
      if let top = bins.values.max(by: { $0.0 < $1.0 }), top.0 > 8 { bg = RGB(r: top.1 / Double(top.0), g: top.2 / Double(top.0), b: top.3 / Double(top.0)) }
    }
    // ink: the most different pixels inside the original glyph box
    var inside: [(Double, RGB)] = []
    for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 1) { for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 2) {
      let c = px.at(x, y); inside.append((c.dist(bg), c))
    } }
    inside.sort { $0.0 > $1.0 }
    let top = inside.prefix(max(1, inside.count / 12))
    var ink = RGB(r: 0, g: 0, b: 0)
    for (_, c) in top { ink.r += c.r; ink.g += c.g; ink.b += c.b }
    ink.r /= Double(top.count); ink.g /= Double(top.count); ink.b /= Double(top.count)
    let maxD = inside.first?.0 ?? 0
    // Glyph metrics from the pixels: ink rows and columns inside a slightly taller box.
    let thr = max(30, maxD * 0.45)
    var inkTop = Int.max, inkBot = -1, inkLeft = Int.max, inkRight = -1, inkCount = 0
    var fullTop = Int(r.minY), fullBot = Int(r.maxY)
    let gy0 = Int(r.minY - r.height * 0.15), gy1 = Int(r.maxY + r.height * 0.15)
    // row profile, then the contiguous band (gaps <= 1px) nearest the word's centre line
    var rows: [Int] = []
    for y in gy0...gy1 { var n = 0; for x in Int(r.minX)...Int(r.maxX) where px.at(x, y).dist(bg) > thr { n += 1 }; rows.append(n) }
    var bands: [(Int, Int)] = []
    var bst = -1, gap = 0
    for (i, n) in rows.enumerated() {
      if n > 0 { if bst < 0 { bst = i }; gap = 0 } else if bst >= 0 { gap += 1; if gap > 1 { bands.append((bst, i - gap)); bst = -1; gap = 0 } }
    }
    if bst >= 0 { bands.append((bst, rows.count - 1 - gap)) }
    let mid = Int(r.midY) - gy0
    if let band = bands.min(by: { a, b in
      func d(_ x: (Int, Int)) -> Int { mid < x.0 ? x.0 - mid : (mid > x.1 ? mid - x.1 : 0) }
      return d(a) != d(b) ? d(a) < d(b) : (a.1 - a.0) > (b.1 - b.0) }) {
      let by0 = gy0 + band.0, by1 = gy0 + band.1
      fullTop = by0; fullBot = by1
      let bandH = Double(by1 - by0 + 1)
      // columns: split into groups at wide gaps (checkboxes, icons), keep the widest group (the words)
      let cx0 = Int(r.minX) - 4, cx1 = Int(r.maxX) + 4
      var cols: [Int] = []
      for x in cx0...cx1 { var n = 0; for y in by0...by1 where px.at(x, y).dist(bg) > thr { n += 1 }; cols.append(n) }
      let gapT = max(6, Int(bandH * 0.3))
      var groups: [(Int, Int)] = []
      var gs0 = -1, last = -1
      for (i, n) in cols.enumerated() where n > 0 {
        if gs0 < 0 { gs0 = i } else if i - last > gapT { groups.append((gs0, last)); gs0 = i }
        last = i
      }
      if gs0 >= 0 { groups.append((gs0, last)) }
      // keep groups inside the recognised box that look like text (not a solid checkbox or icon)
      let kept = groups.filter { gr in
        let a = cx0 + gr.0, b = cx0 + gr.1
        let inside = Double(min(b, Int(r.maxX)) - max(a, Int(r.minX))) / Double(max(1, b - a))
        let ink = cols[gr.0...gr.1].reduce(0, +)
        let fill = Double(ink) / (Double(b - a + 1) * bandH)
        return inside > 0.5 && fill < 0.55
      }
      let g = kept.isEmpty ? (groups.max(by: { ($0.1 - $0.0) < ($1.1 - $1.0) }) ?? (0, cols.count - 1)) : (kept.first!.0, kept.last!.1)
      let gx0 = cx0 + g.0, gx1 = cx0 + g.1
      // rows within those columns; drop sparse rows (a cursor tail, an underline stub)
      var rowN: [Int] = []
      for y in by0...by1 { var n = 0; for x in gx0...gx1 where px.at(x, y).dist(bg) > thr { n += 1 }; rowN.append(n) }
      let peak = rowN.max() ?? 0
      let keep = rowN.enumerated().filter { $0.element > 0 && Double($0.element) >= Double(peak) * 0.4 }.map { $0.offset }
      if let k0 = keep.first, let k1 = keep.last {
        // dense band = x-height (or cap height for words without lowercase)
        inkTop = by0 + k0; inkBot = by0 + k1; inkLeft = gx0; inkRight = gx1
        for y in by0...by1 { for x in gx0...gx1 where px.at(x, y).dist(bg) > thr { inkCount += 1 } }
      }
    }
    if inkBot < 0 { inkTop = Int(r.minY); inkBot = Int(r.maxY); inkLeft = Int(r.minX); inkRight = Int(r.maxX) }
    inkLeft = max(inkLeft, Int(r.minX) - 2); inkRight = min(inkRight, Int(r.maxX) + 2)
    if inkRight <= inkLeft { inkLeft = Int(r.minX); inkRight = Int(r.maxX) }
    let orig = (h.original as NSString)
    // Size from the word's ink width (the UI font is Inter); weight from stroke thickness.
    let obsW = Double(inkRight - inkLeft + 1)
    var oRuns: [Double] = []
    let bh = inkBot - inkTop
    if bh > 4 { for y in (inkTop + bh / 5)...(inkBot - bh / 5) {
      var run = 0
      for x in inkLeft...(inkRight + 1) { if x <= inkRight && px.at(x, y).dist(bg) > thr { run += 1 } else if run > 0 { oRuns.append(Double(run)); run = 0 } }
    } }
    let oRun = stroke(oRuns) * 1.15
    var weight: NSFont.Weight = .regular
    var size: CGFloat = 20
    var best = Double.greatestFiniteMagnitude
    for wgt in [NSFont.Weight.regular, .medium, .semibold, .bold] {
      let unit = inkBox(h.original, font(100, wgt))
      let sz = CGFloat(obsW / Double(unit.1) * 100)
      let pred = inkBox(h.original, font(sz, wgt)).2
      let d = abs(pred - oRun)
      if ProcessInfo.processInfo.environment["DEBUG"] != nil { FileHandle.standardError.write("   w\(wgt.rawValue) sz=\(Int(sz)) run=\(pred) obs=\(oRun)\n".data(using: .utf8)!) }
      if d < best { best = d; weight = wgt; size = sz }
    }
    // Long lines: size from the whole line's width, which evens out a UI font that isn't Inter.
    if h.lineText.count >= 24 && h.line.width > 0 {
      let perPt = textWidth(h.lineText, font(100, weight)) / 100
      if perPt > 0 {
        let lineSize = h.line.width / perPt * 0.985
        if abs(lineSize - size) / max(1, size) < 0.22 { size = lineSize }
      }
    }
    let hasLower = orig.rangeOfCharacter(from: CharacterSet.lowercaseLetters).location != NSNotFound
    let hb = CGFloat(inkBot - inkTop + 1) / (hasLower ? 0.546 : 0.727)
    if hb > 6 && (size > hb * 1.3 || size < hb * 0.75) { size = hb }
    size = min(size, r.height * 1.1); size = max(size, r.height * 0.5)
    do {
      let key = "\(h.original)>\(h.text)#\(Int((CGFloat(inkBot - inkTop) / 2).rounded()))"
      var e = styleMemo[key] ?? ([], [:])
      if (collecting || e.0.isEmpty) && e.0.count < 400 { e.0.append(size); e.1[weight.rawValue, default: 0] += 1 }
      styleMemo[key] = e
      let sorted = e.0.sorted(); size = sorted[sorted.count / 2]
      if let w = e.1.max(by: { $0.value < $1.value })?.key { weight = NSFont.Weight(rawValue: w) }
    }
    do {
      let ck = "\(srcKey)|\(h.text)"
      if collecting {
        let c = cluster(ck, r) ?? { let n = Cluster(); clusters[ck, default: []].append(n); return n }()
        c.lx.append(inkLeft); c.rx.append(inkRight); c.tp.append(inkTop); c.bt.append(inkBot); c.ft.append(fullTop); c.fb.append(fullBot)
        c.cy.append(r.midY); c.x0.append(r.minX); c.x1.append(r.maxX); c.sz.append(size); c.wt[weight.rawValue, default: 0] += 1
        c.ts.append(t)
        if c.hit == nil { c.hit = h; c.region = r.insetBy(dx: -r.height, dy: -r.height * 0.6).integral }
        if c.patches.count < 21 && c.lx.count % 3 == 1 { c.patches.append(c.gray(px)) }
      } else if let c = cluster(ck, r, loose: true), c.lx.count >= 3 {
        func iqr(_ v: [CGFloat]) -> CGFloat { let s = v.sorted(); return s[s.count * 3 / 4] - s[s.count / 4] }
        // a still word that hasn't moved this frame (its ink top or bottom within 2px of usual): pin it.
        // Real movement (a list scrolling a few pixels) follows the word instead.
        let sameSpot = abs(inkTop - medI(c.tp)) <= 2 || abs(inkBot - medI(c.bt)) <= 2
        if iqr(c.cy) <= 3 && iqr(c.x0) <= 4 && sameSpot && abs(medC(c.cy) - r.midY) <= max(6, r.height * 0.3) {
          inkLeft = medI(c.lx); inkRight = medI(c.rx); inkTop = medI(c.tp); inkBot = medI(c.bt); fullTop = medI(c.ft); fullBot = medI(c.fb)
        }
        size = medC(c.sz)
        if let w = c.wt.max(by: { $0.value < $1.value })?.key { weight = NSFont.Weight(rawValue: w) }
      }
    }
    let baseline = CGFloat(inkBot) + 1
    let f = font(size, weight)
    if ProcessInfo.processInfo.environment["DEBUG"] != nil {
      FileHandle.standardError.write("hit '\(h.original)'->'\(h.text)' r=\(r.integral) line=\(h.line.integral) ink y\(inkTop)-\(inkBot) x\(inkLeft)-\(inkRight) size=\(Int(size)) w=\(weight.rawValue) bg=\(Int(bg.r)),\(Int(bg.g)),\(Int(bg.b))\n".data(using: .utf8)!)
    }
    var w = textWidth(h.text, f)
    var sx: CGFloat = 1
    let avail = CGFloat(inkRight - inkLeft + 1)
    // Shift the rest of the line to close a gap, or make room.
    let restStart = CGFloat(inkRight) + 1
    var restEnd = restStart
    var roomRight: CGFloat = 0
    do {
      let bandH = max(6, fullBot - fullTop)
      let gapLimit = max(14, Int(Double(bandH) * 1.1))
      var x = Int(restStart), gap = 0, lastInk = Int(restStart), firstInk = -1
      let xEnd = Int(h.line.maxX) + 4
      while x <= xEnd {
        var ink = false
        for y in fullTop...fullBot where px.at(x, y).dist(bg) > thr { ink = true; break }
        if ink { lastInk = x; gap = 0; if firstInk < 0 { firstInk = x } } else { gap += 1; if gap > gapLimit { break } }
        x += 1
      }
      // Only text that follows after a normal word space belongs to this line. Anything further away
      // (the next chip, a separate column) stays where it is.
      let wordSpace = max(4, Int(Double(bandH) * 0.6))
      restEnd = (firstInk >= 0 && firstInk - Int(restStart) <= wordSpace) ? CGFloat(lastInk) + 2 : restStart
      // Room to the right before the container's edge (a chip's border or background change).
      let midY = (fullTop + fullBot) / 2
      var edge = Int(restStart)
      while edge < Int(restStart) + bandH * 3 && edge < Int(h.line.maxX) + bandH * 3 {
        if px.at(edge, midY).dist(bg) > 14 || px.at(edge, fullTop).dist(bg) > 14 || px.at(edge, fullBot).dist(bg) > 14 { break }
        edge += 1
      }
      roomRight = max(0, CGFloat(edge) - restStart - max(3, CGFloat(bandH) * 0.3))
    }
    let hasRest = restEnd - restStart > 6
    let delta = (CGFloat(inkLeft) + avail) - (CGFloat(inkLeft) + w)
    if w > avail * 2.5 { sx = avail * 2.5 / w; w *= sx }
    // On its own (a chip, a label): fit the space it has, condensing slightly rather than spilling over the edge.
    if !hasRest && w > avail + roomRight { let k = max(0.82, (avail + roomRight) / w); sx *= k; w *= k }
    var fillR = CGRect(x: CGFloat(inkLeft) - 3, y: CGFloat(fullTop) - 2, width: CGFloat(inkRight - inkLeft) + 7, height: CGFloat(fullBot - fullTop) + 5)
    if h.coverLeft > 0 { fillR.origin.x -= r.height * h.coverLeft; fillR.size.width += r.height * h.coverLeft }
    box = fillR
    do {
      var bins: [Int: (Int, Double, Double, Double)] = [:]
      for y in stride(from: Int(fillR.minY), through: Int(fillR.maxY), by: 1) { for x in stride(from: Int(fillR.minX), through: Int(fillR.maxX), by: 1) {
        let c = px.at(x, y); let k = (Int(c.r) >> 3) << 10 | (Int(c.g) >> 3) << 5 | (Int(c.b) >> 3)
        let e = bins[k] ?? (0, 0, 0, 0); bins[k] = (e.0 + 1, e.1 + c.r, e.2 + c.g, e.3 + c.b)
      } }
      if let top = bins.values.max(by: { $0.0 < $1.0 }), top.0 > 8 { bg = RGB(r: top.1 / Double(top.0), g: top.2 / Double(top.0), b: top.3 / Double(top.0)) }
    }
    ctx.setFillColor(bg.cg); ctx.fill(box)
    if hasRest && abs(delta) > 3 {
      let ry0 = min(box.minY, h.line.minY), ry1 = max(box.maxY, h.line.maxY)
      let rest = CGRect(x: restStart, y: ry0, width: restEnd - restStart, height: ry1 - ry0)
      if let piece = snapshot.cropping(to: CGRect(x: rest.minX, y: rest.minY, width: rest.width, height: rest.height)) {
        ctx.setFillColor(bg.cg); ctx.fill(rest)
        ctx.saveGState()
        // draw the piece (image space is top-left in cropping; flip locally)
        let dst = rest.offsetBy(dx: -delta, dy: 0)
        ctx.translateBy(x: dst.minX, y: dst.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(piece, in: CGRect(x: 0, y: 0, width: dst.width, height: dst.height))
        ctx.restoreGState()
      }
    }
    drawText(ctx, h.text, at: CGPoint(x: CGFloat(inkLeft) - f.boundingRectForFont.minX * 0, y: baseline - f.ascender), font: f, color: ink.cg, scaleX: sx)
    if !collecting, let c = cluster("\(srcKey)|\(h.text)", r), c.still, let ref = c.reference() {
      let cur = c.gray(px), R = c.region, rw = Int(R.width)
      let bx = box.intersection(R).integral
      if !bx.isNull && bx.width > 0 && bx.height > 0 {
        let w = Int(bx.width), hh = Int(bx.height)
        var mask = [Bool](repeating: false, count: w * hh)
        for y in 0..<hh { for x in 0..<w {
          let i = (Int(bx.minY) + y - Int(R.minY)) * rw + (Int(bx.minX) + x - Int(R.minX))
          if i >= 0 && i < cur.count && abs(Int(cur[i]) - Int(ref[i])) > 45 { mask[y * w + x] = true }
        } }
        var grown = mask
        for y in 0..<hh { for x in 0..<w where mask[y * w + x] { for dy in -1...1 { for dx in -1...1 {
          let yy = y + dy, xx = x + dx; if yy >= 0 && yy < hh && xx >= 0 && xx < w { grown[yy * w + xx] = true } } } } }
        let frac = Double(grown.filter { $0 }.count) / Double(w * hh)
        if frac > 0.003 && frac < 0.35 {
          let oc = makeCtx(w, hh); let op = oc.data!.assumingMemoryBound(to: UInt8.self)
          for y in 0..<hh { for x in 0..<w where grown[y * w + x] {
            let c = px.at(Int(bx.minX) + x, Int(bx.minY) + y); let o = op + y * oc.bytesPerRow + x * 4
            o[0] = UInt8(c.r); o[1] = UInt8(c.g); o[2] = UInt8(c.b); o[3] = 255
          } }
          // oc's memory row 0 is the top; draw it flipped into the top-left context
          ctx.saveGState(); ctx.translateBy(x: bx.minX, y: bx.maxY); ctx.scaleBy(x: 1, y: -1)
          ctx.draw(oc.makeImage()!, in: CGRect(x: 0, y: 0, width: w, height: hh)); ctx.restoreGState()
        }
      }
    }
  }
  return ctx.makeImage()!
}

// MARK: - Easing / camera

func ease(_ x: Double) -> Double { let t = max(0, min(1, x)); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
func camRect(_ keys: [CamKey], _ t: Double, _ srcSize: CGSize) -> CGRect {
  func r(_ k: CamKey) -> CGRect { CGRect(x: k.rect[0], y: k.rect[1], width: k.rect[2], height: k.rect[2] * 9 / 16) }
  guard let first = keys.first else {
    let h = Double(srcSize.height), w = h * 16 / 9
    return CGRect(x: (Double(srcSize.width) - w) / 2, y: 0, width: w, height: h)
  }
  if t <= first.t { return r(first) }
  for i in 0..<(keys.count - 1) {
    let a = keys[i], b = keys[i + 1]
    if t <= b.t {
      // keys mark the end of a move: a.t holds, then move to b over min(0.7s, gap)
      let moveDur = min(0.7, b.t - a.t)
      let p = ease((t - (b.t - moveDur)) / moveDur)
      let ra = r(a), rb = r(b)
      return CGRect(x: ra.minX + (rb.minX - ra.minX) * p, y: ra.minY + (rb.minY - ra.minY) * p,
                    width: ra.width + (rb.width - ra.width) * p, height: ra.height + (rb.height - ra.height) * p)
    }
  }
  return r(keys.last!)
}
func clampCam(_ c: CGRect, _ size: CGSize, letterbox: Bool = false) -> CGRect {
  var r = c
  if r.width > size.width { r.size = CGSize(width: size.width, height: size.width * 9 / 16) }
  if r.height > size.height && !letterbox { r.size = CGSize(width: size.height * 16 / 9, height: size.height) }
  r.origin.x = max(0, min(size.width - r.width, r.origin.x))
  // letterbox: a frame wider than the recording's 16:9 keeps its width and centres vertically (thin bars)
  r.origin.y = r.height > size.height ? (size.height - r.height) / 2 : max(0, min(size.height - r.height, r.origin.y))
  return r
}

// MARK: - Overlays

let navy = CGColor(red: 0x16 / 255, green: 0x14 / 255, blue: 0x3A / 255, alpha: 1)
let violet = CGColor(red: 0x5B / 255, green: 0x3D / 255, blue: 0xF5 / 255, alpha: 1)
let mint = CGColor(red: 0x2E / 255, green: 0xD6 / 255, blue: 0x9B / 255, alpha: 1)
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

func roundRect(_ ctx: CGContext, _ r: CGRect, _ rad: CGFloat, fill: CGColor?, stroke: CGColor? = nil, lw: CGFloat = 0) {
  let p = CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
  if let f = fill { ctx.addPath(p); ctx.setFillColor(f); ctx.fillPath() }
  if let s = stroke { ctx.addPath(p); ctx.setStrokeColor(s); ctx.setLineWidth(lw); ctx.strokePath() }
}
func drawCaption(_ ctx: CGContext, _ c: Caption, alpha: CGFloat) {
  guard alpha > 0 else { return }
  ctx.saveGState(); ctx.setAlpha(alpha)
  let f = font(30, .semibold)
  let tw = textWidth(c.text, f)
  let h: CGFloat = 60, pad: CGFloat = 12, dot: CGFloat = 38
  let r = CGRect(x: 48, y: CGFloat(OH) - 120 - h, width: pad + dot + 14 + tw + 26, height: h)
  ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 18, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
  roundRect(ctx, r, h / 2, fill: CGColor(red: 0x16 / 255, green: 0x14 / 255, blue: 0x3A / 255, alpha: 0.94))
  ctx.setShadow(offset: .zero, blur: 0)
  let d = CGRect(x: r.minX + pad, y: r.midY - dot / 2, width: dot, height: dot)
  ctx.setFillColor(violet); ctx.fillEllipse(in: d)
  let nf = font(21, .bold)
  let ns = "\(c.n)"
  drawText(ctx, ns, at: CGPoint(x: d.midX - textWidth(ns, nf) / 2, y: d.midY - (nf.ascender - nf.descender) / 2), font: nf, color: white)
  drawText(ctx, c.text, at: CGPoint(x: d.maxX + 14, y: r.midY - (f.ascender - f.descender) / 2), font: f, color: white)
  ctx.restoreGState()
}
func drawBadge(_ ctx: CGContext, _ s: String) {
  let f = font(24, .bold)
  let w = textWidth(s, f) + 34, h: CGFloat = 44
  let r = CGRect(x: CGFloat(OW) - 44 - w, y: 36, width: w, height: h)
  roundRect(ctx, r, h / 2, fill: violet)
  drawText(ctx, s, at: CGPoint(x: r.minX + 17, y: r.midY - (f.ascender - f.descender) / 2), font: f, color: white)
}
func drawImage(_ ctx: CGContext, _ img: CGImage, _ dst: CGRect) {
  ctx.saveGState()
  ctx.translateBy(x: dst.minX, y: dst.maxY); ctx.scaleBy(x: 1, y: -1)
  ctx.draw(img, in: CGRect(x: 0, y: 0, width: dst.width, height: dst.height))
  ctx.restoreGState()
}

// MARK: - Scene rendering

func segDuration(_ s: Segment) -> Double {
  if s.type == "clip" { return (s.out! - s.in!) / (s.speed ?? 1) }
  return s.dur ?? 3
}

func renderClip(_ ctx: CGContext, _ s: Segment, _ lt: Double) {
  let srcT = s.in! + lt * (s.speed ?? 1)
  let img = cleanFrame(s.src!, srcT)
  let src = sources[s.src!]!
  let cam = clampCam(camRect(s.camera ?? [], lt, src.size), src.size, letterbox: s.letterbox ?? false)
  // crop region in source px -> output full frame
  let scale = CGFloat(OW) / cam.width
  let dst = CGRect(x: -cam.minX * scale, y: -cam.minY * scale, width: CGFloat(img.width) * scale, height: CGFloat(img.height) * scale)
  ctx.setFillColor(navy); ctx.fill(CGRect(x: 0, y: 0, width: OW, height: OH))
  ctx.interpolationQuality = .high
  drawImage(ctx, img, dst)
  for c in s.covers ?? [] {
    let r = CGRect(x: c[0], y: c[1], width: c[2], height: c[3])
    // colour: average of thin strips just above and below the box (top-left image coordinates)
    var acc = [CGFloat](repeating: 0, count: 3), n: CGFloat = 0
    for strip in [CGRect(x: r.minX, y: r.minY - 4, width: r.width, height: 3), CGRect(x: r.minX, y: r.maxY + 1, width: r.width, height: 3)] {
      guard let piece = img.cropping(to: strip.integral) else { continue }
      var px = [UInt8](repeating: 0, count: 4)
      let one = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      one.interpolationQuality = .medium
      one.draw(piece, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      for k in 0..<3 { acc[k] += CGFloat(px[k]) }; n += 1
    }
    guard n > 0 else { continue }
    ctx.setFillColor(CGColor(red: acc[0] / n / 255, green: acc[1] / n / 255, blue: acc[2] / n / 255, alpha: 1))
    ctx.fill(CGRect(x: (r.minX - cam.minX) * scale, y: (r.minY - cam.minY) * scale, width: r.width * scale, height: r.height * scale))
  }
  for hl in s.highlights ?? [] where lt >= hl.from && lt <= hl.to {
    let hls = s.highlights ?? []
    let joinedIn = hls.contains { abs($0.to - hl.from) < 0.01 }, joinedOut = hls.contains { abs($0.from - hl.to) < 0.01 }
    let a = CGFloat(min(1, min(joinedIn ? 1 : (lt - hl.from) / 0.25, joinedOut ? 1 : (hl.to - lt) / 0.25)))
    let rr = CGRect(x: (hl.rect[0] - cam.minX) * scale, y: (hl.rect[1] - cam.minY) * scale, width: hl.rect[2] * scale, height: hl.rect[3] * scale)
    if hl.dim ?? true {
      ctx.saveGState()
      ctx.addRect(CGRect(x: 0, y: 0, width: OW, height: OH)); ctx.addPath(CGPath(roundedRect: rr, cornerWidth: 8, cornerHeight: 8, transform: nil))
      ctx.setFillColor(CGColor(red: 0.05, green: 0.04, blue: 0.15, alpha: 0.38 * a)); ctx.fillPath(using: .evenOdd)
      ctx.restoreGState()
    }
    roundRect(ctx, rr.insetBy(dx: -3, dy: -3), 10, fill: nil, stroke: violet.copy(alpha: a), lw: 4)
  }
}

func renderCompare(_ ctx: CGContext, _ s: Segment, _ lt: Double) {
  ctx.setFillColor(CGColor(red: 0x10 / 255, green: 0x0E / 255, blue: 0x2E / 255, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: OW, height: OH))
  let sides = [s.left!, s.right!]
  let gap: CGFloat = 110, margin: CGFloat = 90
  let colW = (CGFloat(OW) - margin * 2 - gap) / 2
  for (i, side) in sides.enumerated() {
    let appear = CGFloat(ease((lt - Double(i) * 0.25) / 0.45))
    let img = cleanFrame(side.src, side.t)
    let crop = CGRect(x: side.crop[0], y: side.crop[1], width: side.crop[2], height: side.crop[3])
    guard let piece = img.cropping(to: crop) else { continue }
    let h = colW * crop.height / crop.width
    let x = margin + CGFloat(i) * (colW + gap)
    let y = (CGFloat(OH) - h) / 2 + 60 + (1 - appear) * 30
    ctx.saveGState(); ctx.setAlpha(appear)
    let tf = font(40, .bold), sf = font(24, .regular)
    drawText(ctx, side.title, at: CGPoint(x: x, y: y - 112), font: tf, color: white)
    drawText(ctx, side.sub, at: CGPoint(x: x, y: y - 58), font: sf, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.7))
    let r = CGRect(x: x, y: y, width: colW, height: h)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.clip()
    drawImage(ctx, piece, r)
    ctx.restoreGState()
    roundRect(ctx, r, 14, fill: nil, stroke: (side.accent ?? false) ? mint : CGColor(red: 1, green: 1, blue: 1, alpha: 0.85), lw: 4)
    ctx.restoreGState()
  }
  // "vs" dot
  let cx = CGFloat(OW) / 2, cy = CGFloat(OH) / 2 + 60
  let d: CGFloat = 64
  ctx.setFillColor(violet); ctx.fillEllipse(in: CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d))
  let f = font(26, .bold)
  drawText(ctx, "vs", at: CGPoint(x: cx - textWidth("vs", f) / 2, y: cy - (f.ascender - f.descender) / 2), font: f, color: white)
}

// A typeset panel in the dark UI style (for content that has no clean recording).
func renderPanel(_ ctx: CGContext, _ s: Segment, _ lt: Double) {
  if let bg = s.panelBg {
    let img = cleanFrame(bg.src, bg.t)
    let crop = CGRect(x: bg.crop[0], y: bg.crop[1], width: bg.crop[2], height: bg.crop[2] * 9 / 16)
    if let piece = img.cropping(to: crop) { drawImage(ctx, piece, CGRect(x: 0, y: 0, width: OW, height: OH)) }
    ctx.setFillColor(CGColor(red: 0.03, green: 0.03, blue: 0.08, alpha: 0.55)); ctx.fill(CGRect(x: 0, y: 0, width: OW, height: OH))
  } else {
    ctx.setFillColor(CGColor(red: 0x12 / 255, green: 0x12 / 255, blue: 0x18 / 255, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: OW, height: OH))
  }
  let pw: CGFloat = 1040
  let px0 = (CGFloat(OW) - pw) / 2
  // measure
  struct L { var style: String; var text: String; var font: NSFont; var color: CGColor; var h: CGFloat }
  var lines: [L] = []
  let textC = CGColor(red: 0.93, green: 0.93, blue: 0.95, alpha: 1), mutedC = CGColor(red: 0.62, green: 0.62, blue: 0.68, alpha: 1)
  for l in s.panel!.lines {
    let st = l[0], tx = l.count > 1 ? l[1] : ""
    switch st {
    case "h": lines.append(L(style: st, text: tx, font: font(34, .bold), color: textC, h: 52))
    case "b": lines.append(L(style: st, text: tx, font: font(26, .semibold), color: textC, h: 42))
    case "s": lines.append(L(style: st, text: tx, font: font(20, .medium), color: mutedC, h: 32))
    case "gap": lines.append(L(style: st, text: "", font: font(10, .regular), color: textC, h: 18))
    default: lines.append(L(style: st, text: tx, font: font(25, .regular), color: textC, h: 38))
    }
  }
  let totalH = lines.reduce(0) { $0 + $1.h } + 80
  let y0 = (CGFloat(OH) - totalH) / 2 - 40
  let appear = CGFloat(ease(lt / 0.4))
  ctx.saveGState(); ctx.setAlpha(appear)
  let card = CGRect(x: px0, y: y0 + (1 - appear) * 24, width: pw, height: totalH)
  ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 40, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
  roundRect(ctx, card, 18, fill: CGColor(red: 0x1F / 255, green: 0x1F / 255, blue: 0x26 / 255, alpha: 1), stroke: CGColor(red: 1, green: 1, blue: 1, alpha: 0.12), lw: 2)
  ctx.setShadow(offset: .zero, blur: 0)
  var y = card.minY + 40
  for l in lines {
    if l.style == "k", let colon = l.text.firstIndex(of: ":") {
      let key = String(l.text[...colon]), val = String(l.text[l.text.index(after: colon)...])
      let kf = font(25, .bold)
      drawText(ctx, key, at: CGPoint(x: card.minX + 44, y: y), font: kf, color: l.color)
      drawText(ctx, val, at: CGPoint(x: card.minX + 44 + textWidth(key, kf), y: y), font: l.font, color: l.color)
    } else {
      drawText(ctx, l.text, at: CGPoint(x: card.minX + 44, y: y), font: l.font, color: l.color)
    }
    y += l.h
  }
  ctx.restoreGState()
}

func renderSegment(_ ctx: CGContext, _ s: Segment, _ lt: Double) {
  switch s.type {
  case "compare": renderCompare(ctx, s, lt)
  case "panel": renderPanel(ctx, s, lt)
  default: renderClip(ctx, s, lt)
  }
}

// MARK: - Main loop

// Output frame context: top-left origin
func frameContext() -> CGContext {
  let c = makeCtx(OW, OH)
  c.translateBy(x: 0, y: CGFloat(OH)); c.scaleBy(x: 1, y: -1)
  return c
}

var starts: [Double] = []
var acc = 0.0
for s in edl.segments { starts.append(acc); acc += segDuration(s) }
let total = acc
let nFrames = Int((total * fps).rounded())
FileHandle.standardError.write("total \(String(format: "%.2f", total))s, \(nFrames) frames\n".data(using: .utf8)!)

func segmentAt(_ t: Double) -> Int {
  var i = 0
  while i + 1 < starts.count && t >= starts[i + 1] { i += 1 }
  return i
}

func renderFrame(_ t: Double) -> CGImage {
  let i = segmentAt(t)
  let s = edl.segments[i]
  let lt = t - starts[i]
  let ctx = frameContext()
  renderSegment(ctx, s, lt)
  // crossfade from the previous segment's last frame
  let fade = s.fade ?? 0.25
  if i > 0 && lt < fade && fade > 0 {
    let p = edl.segments[i - 1]
    let pctx = frameContext()
    renderSegment(pctx, p, segDuration(p) - 0.001)
    ctx.saveGState(); ctx.setAlpha(CGFloat(1 - ease(lt / fade)))
    drawImage(ctx, pctx.makeImage()!, CGRect(x: 0, y: 0, width: OW, height: OH))
    ctx.restoreGState()
  }
  // caption: keep the same caption across segments without fading if unchanged
  if let c = s.caption {
    let prevSame = i > 0 && edl.segments[i - 1].caption?.text == c.text
    let a = prevSame ? 1 : CGFloat(ease(lt / 0.3))
    drawCaption(ctx, c, alpha: a)
  }
  if let b = s.badge { drawBadge(ctx, b) }
  return ctx.makeImage()!
}

if let st = stillTimes {
  if ProcessInfo.processInfo.environment["FULL"] != nil {
    collecting = true
    for f in 0..<nFrames { _ = renderFrame(Double(f) / fps) }
    collecting = false; memories = [:]
    for f in 0..<Int(st.min()! * fps) where Double(f) / fps > st.min()! - 1.0 { _ = renderFrame(Double(f) / fps) }
  }
  for t in st {
    let img = renderFrame(t)
    let rep = NSBitmapImageRep(cgImage: img)
    let url = URL(fileURLWithPath: outPath.replacingOccurrences(of: ".mp4", with: String(format: "-%05.2f.png", t)))
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print(url.path)
  }
  exit(0)
}

// Pass 1: collect each name's size and weight over the whole video (recognition is cached for pass 2).
collecting = true
for f in 0..<nFrames { _ = renderFrame(Double(f) / fps); if f % 120 == 0 { FileHandle.standardError.write("pass1 \(f)/\(nFrames)\n".data(using: .utf8)!) } }
collecting = false
memories = [:]
try? FileManager.default.removeItem(atPath: outPath)
let writer = try! AVAssetWriter(outputURL: URL(fileURLWithPath: outPath), fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
  AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: OW, AVVideoHeightKey: OH,
  AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_500_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                    AVVideoMaxKeyFrameIntervalKey: Int(fps * 2)]])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
  kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: OW, kCVPixelBufferHeightKey as String: OH])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
let dups = Set(edl.dupFrames ?? [])
var lastImg: CGImage? = nil
for f in 0..<nFrames {
  let t = Double(f) / fps
  let img = (dups.contains(f) && lastImg != nil) ? lastImg! : renderFrame(t)
  lastImg = img
  while !input.isReadyForMoreMediaData { usleep(2000) }
  var pb: CVPixelBuffer?
  CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
  let buf = pb!
  CVPixelBufferLockBaseAddress(buf, [])
  let bctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: OW, height: OH, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                       space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  bctx.draw(img, in: CGRect(x: 0, y: 0, width: OW, height: OH))
  CVPixelBufferUnlockBaseAddress(buf, [])
  adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
  if f % 60 == 0 { FileHandle.standardError.write("frame \(f)/\(nFrames)\n".data(using: .utf8)!) }
}
input.markAsFinished()
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
sem.wait()
print(writer.status == .completed ? "OK \(outPath)" : "FAILED \(String(describing: writer.error))")
