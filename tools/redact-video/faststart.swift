import AVFoundation
// faststart in.mp4 out.mp4 : remux with the index at the front, no re-encode
let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)!
ex.outputURL = URL(fileURLWithPath: a[2]); ex.outputFileType = .mp4; ex.shouldOptimizeForNetworkUse = true
try? FileManager.default.removeItem(atPath: a[2])
let sem = DispatchSemaphore(value: 0)
ex.exportAsynchronously { sem.signal() }
sem.wait()
print(ex.status == .completed ? "OK \(a[2])" : "FAILED \(String(describing: ex.error))")
