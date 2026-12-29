import CoreML
import CoreVideo
import Foundation
import Vision

public struct VisionTargetResult: Sendable {
    public let centerX: Double      // 0...1 normalized (top-left origin)
    public let centerY: Double      // 0...1 normalized (top-left origin)
    public let detectedCount: Int
    public let source: String       // "coreml" | "vision-players" | "none"
}

/// Real-time on-device sports tracker targeting the Apple Neural Engine (ANE).
/// - Uses a bundled CoreML model (`yolo11n.mlmodelc` / `yolov8n.mlmodelc`) if present.
/// - Otherwise uses built-in `VNDetectHumanRectanglesRequest` out-of-the-box (zero downloads!)
///   to compute the live centroid of players on screen for `AutoFramingController`.
public final class VisionBallTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var coreMlModel: VNCoreMLModel?
    private var isProcessing = false
    private let queue = DispatchQueue(label: "com.mixcam.vision.ane", qos: .userInitiated)

    public init() {
        loadBundledModelIfAvailable()
    }

    private func loadBundledModelIfAvailable() {
        let candidates = ["yolo11n", "yolov8n", "sports_ball"]
        for name in candidates {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndNeuralEngine
                if let mlModel = try? MLModel(contentsOf: url, configuration: cfg),
                   let vnModel = try? VNCoreMLModel(for: mlModel) {
                    self.coreMlModel = vnModel
                    return
                }
            }
        }
    }

    public func processFrame(
        pixelBuffer: CVPixelBuffer,
        completion: @escaping @Sendable (VisionTargetResult) -> Void
    ) {
        lock.lock()
        if isProcessing {
            lock.unlock()
            return
        }
        isProcessing = true
        let model = self.coreMlModel
        lock.unlock()

        queue.async { [weak self] in
            defer {
                self?.lock.lock()
                self?.isProcessing = false
                self?.lock.unlock()
            }

            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
            if let model {
                let req = VNCoreMLRequest(model: model)
                req.imageCropAndScaleOption = .scaleFill
                do {
                    try handler.perform([req])
                    if let results = req.results as? [VNRecognizedObjectObservation], !results.isEmpty {
                        // Prefer ball if labeled, else centroid of top detections
                        let ball = results.first { obs in
                            let label = obs.labels.first?.identifier.lowercased() ?? ""
                            return label.contains("ball") || label.contains("sports")
                        }
                        if let b = ball {
                            let midX = Double(b.boundingBox.midX)
                            let midY = 1.0 - Double(b.boundingBox.midY)
                            completion(VisionTargetResult(centerX: midX, centerY: midY, detectedCount: results.count, source: "coreml"))
                            return
                        }
                        let top = Array(results.prefix(5))
                        let avgX = top.map { Double($0.boundingBox.midX) }.reduce(0, +) / Double(top.count)
                        let avgY = top.map { 1.0 - Double($0.boundingBox.midY) }.reduce(0, +) / Double(top.count)
                        completion(VisionTargetResult(centerX: avgX, centerY: avgY, detectedCount: top.count, source: "coreml"))
                        return
                    }
                } catch {
                    // fall through to built-in player detection
                }
            }

            // Built-in zero-dependency player centroid detector (runs on ANE on A18 / iPhone 16e)
            let humanReq = VNDetectHumanRectanglesRequest()
            humanReq.upperBodyOnly = false
            do {
                try handler.perform([humanReq])
                if let humans = humanReq.results, !humans.isEmpty {
                    let top = Array(humans.prefix(6))
                    let avgX = top.map { Double($0.boundingBox.midX) }.reduce(0, +) / Double(top.count)
                    let avgY = top.map { 1.0 - Double($0.boundingBox.midY) }.reduce(0, +) / Double(top.count)
                    completion(VisionTargetResult(centerX: avgX, centerY: avgY, detectedCount: top.count, source: "vision-players"))
                    return
                }
            } catch {
                // ignore frame error
            }
            completion(VisionTargetResult(centerX: 0.5, centerY: 0.5, detectedCount: 0, source: "none"))
        }
    }
}
