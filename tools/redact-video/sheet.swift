import AVFoundation
import AppKit
// usage: sheet <video> <out.jpg> <start> <end> <step> <cols> <thumbW>
let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let start = Double(a[3])!, end = Double(a[4])!, step = Double(a[5])!
let cols = Int(a[6])!, tw = CGFloat(Double(a[7])!)
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
gen.maximumSize = CGSize(width: tw, height: tw)
var imgs: [(Double, CGImage)] = []
var t = start
while t <= end + 0.0001 {
  if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) { imgs.append((t, cg)) }
  t += step
}
guard let first = imgs.first?.1 else { print("no frames"); exit(1) }
let th = CGFloat(first.height) * tw / CGFloat(first.width)
let rows = (imgs.count + cols - 1) / cols
let W = Int(tw) * cols, H = Int(th) * rows
let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = ns
for (i, (tt, cg)) in imgs.enumerated() {
  let x = CGFloat(i % cols) * tw, y = CGFloat(H) - CGFloat(i / cols + 1) * th
  ctx.draw(cg, in: CGRect(x: x, y: y, width: tw, height: th))
  let label = String(format: "%.1fs", tt) as NSString
  let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.yellow, .backgroundColor: NSColor.black]
  label.draw(at: CGPoint(x: x + 4, y: y + th - 18), withAttributes: attrs)
  ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.stroke(CGRect(x: x, y: y, width: tw, height: th))
}
let out = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
try! out.write(to: URL(fileURLWithPath: a[2]))
print("frames:", imgs.count)
