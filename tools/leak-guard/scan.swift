// scan: read the text in images and videos with on-device recognition (Apple Vision) and report
// any line that matches a blocked pattern. Exit code 1 when something matches.
//
// usage: scan --patterns <file> [--step <seconds> | --every-frame] [--from s] [--to s] <file>...
//   --patterns    one case-insensitive regex per line; blank lines and lines starting with # are skipped
//   --step        seconds between sampled video frames (default 0.25)
//   --every-frame read every frame of a video (the gate for a finished render)
// Images: png, jpg, jpeg, webp, gif, heic, tiff. Videos: mp4, mov, m4v.
import AVFoundation
import AppKit
import Vision

var args = Array(CommandLine.arguments.dropFirst())
var patternsPath = "", step = 0.25, every = false, from = 0.0, to = Double.infinity
var files: [String] = []
while !args.isEmpty {
  let a = args.removeFirst()
  switch a {
  case "--patterns": patternsPath = args.removeFirst()
  case "--step": step = Double(args.removeFirst())!
  case "--every-frame": every = true
  case "--from": from = Double(args.removeFirst())!
  case "--to": to = Double(args.removeFirst())!
  default: files.append(a)
  }
}
guard !patternsPath.isEmpty, let raw = try? String(contentsOfFile: patternsPath, encoding: .utf8) else {
  FileHandle.standardError.write("scan: --patterns <file> is required and must exist\n".data(using: .utf8)!); exit(2)
}
let patterns: [NSRegularExpression] = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
  .filter { !$0.isEmpty && !$0.hasPrefix("#") }
  .map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

var found = 0, linesRead = 0
func check(_ img: CGImage, _ label: String) {
  let req = VNRecognizeTextRequest()
  req.recognitionLevel = .accurate
  req.usesLanguageCorrection = false
  req.minimumTextHeight = 0.004
  // Never treat a failed read as "no text": retry, then stop with an error.
  var ok = false
  for attempt in 0..<4 where !ok {
    do { try VNImageRequestHandler(cgImage: img).perform([req]); ok = req.results != nil }
    catch { if attempt < 3 { usleep(300_000) } }
  }
  if !ok { FileHandle.standardError.write("scan: text recognition failed on \(label); result not trusted\n".data(using: .utf8)!); exit(2) }
  linesRead += req.results?.count ?? 0
  var seen = Set<String>()
  for o in req.results ?? [] {
    for c in o.topCandidates(2) {
      let s = c.string, r = NSRange(location: 0, length: (s as NSString).length)
      for p in patterns where p.firstMatch(in: s, range: r) != nil && !seen.contains(s) {
        seen.insert(s); found += 1
        print("\(label)\t/\(p.pattern)/\t\(s)")
      }
    }
  }
}

let videoExt: Set<String> = ["mp4", "mov", "m4v"]
for path in files {
  let ext = (path as NSString).pathExtension.lowercased()
  if videoExt.contains(ext) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let gen = AVAssetImageGenerator(asset: asset)
    gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
    let dur = CMTimeGetSeconds(asset.duration)
    let fps = Double(asset.tracks(withMediaType: .video).first?.nominalFrameRate ?? 30)
    let dt = every ? 1 / fps : step
    var t = from
    while t <= min(dur, to) {
      if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
        check(cg, String(format: "%@ @%.3fs (frame %d)", path, t, Int((t * fps).rounded())))
      }
      t += dt
    }
  } else if let img = NSImage(contentsOfFile: path), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    check(cg, path)
    // a second read, enlarged, catches small text the first one can miss
    let w = cg.width * 3 / 2, h = cg.height * 3 / 2
    if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
      ctx.interpolationQuality = .high
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
      if let big = ctx.makeImage() { check(big, path + " (1.5x)") }
    }
  } else {
    FileHandle.standardError.write("scan: skipped \(path) (can't read)\n".data(using: .utf8)!)
  }
}
if linesRead == 0 && !files.isEmpty {
  FileHandle.standardError.write("scan: read no text at all in \(files.count) file(s); result not trusted\n".data(using: .utf8)!); exit(2)
}
exit(found > 0 ? 1 : 0)
