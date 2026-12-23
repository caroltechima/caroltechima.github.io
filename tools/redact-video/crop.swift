import AVFoundation
import AppKit
let a = CommandLine.arguments
let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: a[1])))
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
let cg = try! gen.copyCGImage(at: CMTime(seconds: Double(a[2])!, preferredTimescale: 600), actualTime: nil)
let r = a[4].split(separator: ",").map { Double($0)! }
let piece = cg.cropping(to: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))!
try! NSBitmapImageRep(cgImage: piece).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[3]))
