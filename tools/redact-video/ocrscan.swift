import AVFoundation
import Vision
// usage: ocrscan <video> <step> -> prints "t<TAB>x,y,w,h<TAB>text" (pixel coords, top-left origin)
let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let step = Double(a[2])!
let dur = CMTimeGetSeconds(asset.duration)
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
var t = 0.0
while t < dur {
  if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
    let W = Double(cg.width), H = Double(cg.height)
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.minimumTextHeight = 0.004
    var readOK = false
  for attempt in 0..<4 where !readOK {   // a failed read must never pass as "no text" (that would leak a name)
    do { try VNImageRequestHandler(cgImage: cg).perform([req]); readOK = req.results != nil } catch { if attempt < 3 { usleep(300_000) } }
  }
  if !readOK { fatalError("text recognition failed; stopping rather than risk an unreplaced name") }
    for o in req.results ?? [] {
      guard let c = o.topCandidates(1).first else { continue }
      let b = o.boundingBox
      print(String(format: "%.1f\t%d,%d,%d,%d\t", t, Int(b.minX*W), Int((1-b.maxY)*H), Int(b.width*W), Int(b.height*H)) + c.string)
    }
  }
  t += step
}
