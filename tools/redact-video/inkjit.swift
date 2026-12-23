import AVFoundation
import AppKit
// inkjit <video> <from> <to> name:x,y,w,h ... : per region, ink bbox (lum<150) per frame; summary of frame-to-frame changes
let a = CommandLine.arguments
let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: a[1])))
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
struct Reg { let name: String; let r: [Int] }
let regs = a[4...].map { s -> Reg in let p = s.split(separator: ":"); return Reg(name: String(p[0]), r: p[1].split(separator: ",").map { Int($0)! }) }
var prev: [String: [Int]] = [:]
var changes: [String: Int] = [:], total = 0, sigs: [String: [String]] = [:]
let verbose = ProcessInfo.processInfo.environment["V"] != nil
var f = Int(Double(a[2])! * 30)
while Double(f) / 30 <= Double(a[3])! {
  guard let cg = try? gen.copyCGImage(at: CMTime(value: CMTimeValue(f), timescale: 30), actualTime: nil) else { break }
  let w = cg.width, h = cg.height
  var buf = [UInt8](repeating: 0, count: w * h * 4)
  let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
  var line = "f\(f)"
  for g in regs {
    var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1, n = 0
    for y in g.r[1]..<(g.r[1] + g.r[3]) { for x in g.r[0]..<(g.r[0] + g.r[2]) {
      let i = (y * w + x) * 4; let l = (Int(buf[i]) * 3 + Int(buf[i + 1]) * 6 + Int(buf[i + 2])) / 10
      if l < 150 { n += 1; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
    } }
    let v = n == 0 ? [0, 0, 0, 0, 0] : [x0, y0, x1, y1, n / 10]
    if let p = prev[g.name], zip(p.prefix(4), v.prefix(4)).contains(where: { abs($0 - $1) >= 1 }) { changes[g.name, default: 0] += 1 }
    prev[g.name] = v
    line += " \(g.name)=\(x0),\(y0),\(x1),\(y1),n\(n)"
  }
  if verbose { print(line) }
  total += 1; f += 1
}
for g in regs { print("\(g.name): ink edges moved in \(changes[g.name] ?? 0) of \(total - 1) frame steps") }
