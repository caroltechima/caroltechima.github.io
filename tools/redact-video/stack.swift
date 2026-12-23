import AppKit
// stack out.png img... (vertical)
let a = CommandLine.arguments
let imgs = a[2...].map { NSImage(contentsOfFile: $0)!.cgImage(forProposedRect: nil, context: nil, hints: nil)! }
let W = imgs.map { $0.width }.max()!, H = imgs.reduce(0) { $0 + $1.height + 4 }
let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
var y = H
for im in imgs { y -= im.height; c.draw(im, in: CGRect(x: 0, y: y, width: im.width, height: im.height)); y -= 4 }
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[1]))
