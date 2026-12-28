import CoreImage
import Foundation
import UIKit

/// Hardware-backed CoreImage/Metal scope processor for on-device Zebra (clipped highlights)
/// and Focus Peaking (Sobel edges). Zero third-party dependencies.
public final class ScopeOverlayFilter {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    /// Generates a transparent overlay image highlighting overexposed areas (Zebra)
    /// and/or sharp high-frequency edges (Focus Peaking).
    public func renderScopeOverlay(
        from sourceImage: CIImage,
        enableZebra: Bool,
        enablePeaking: Bool,
        zebraThreshold: CGFloat = 0.88
    ) -> UIImage? {
        guard enableZebra || enablePeaking else { return nil }
        let extent = sourceImage.extent
        guard extent.width > 0 && extent.height > 0 else { return nil }

        let scale = min(1.0, 320.0 / max(extent.width, extent.height))
        let base = sourceImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var overlay: CIImage?

        if enablePeaking, let edges = CIFilter(name: "CIEdges") {
            edges.setValue(base, forKey: kCIInputImageKey)
            edges.setValue(2.5, forKey: kCIInputIntensityKey)
            if let edgeOut = edges.outputImage,
               let tint = CIFilter(name: "CIColorMatrix") {
                tint.setValue(edgeOut, forKey: kCIInputImageKey)
                // Tint edges bright cyan-green
                tint.setValue(CIVector(x: 0.0, y: 0.0, z: 0.0, w: 0.0), forKey: "inputRVector")
                tint.setValue(CIVector(x: 0.9, y: 0.9, z: 0.9, w: 0.0), forKey: "inputGVector")
                tint.setValue(CIVector(x: 1.0, y: 1.0, z: 1.0, w: 0.0), forKey: "inputBVector")
                tint.setValue(CIVector(x: 0.0, y: 0.55, z: 0.0, w: 0.0), forKey: "inputAVector")
                overlay = tint.outputImage?.cropped(to: base.extent)
            }
        }

        if enableZebra, let stripes = CIFilter(name: "CIStripesGenerator"),
           let clamp = CIFilter(name: "CIColorClamp") {
            stripes.setValue(CIColor(red: 1, green: 0.85, blue: 0, alpha: 0.55), forKey: "inputColor0")
            stripes.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 0), forKey: "inputColor1")
            stripes.setValue(6.0, forKey: "inputWidth")
            let stripeImg = stripes.outputImage?
                .transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
                .cropped(to: base.extent)

            clamp.setValue(base, forKey: kCIInputImageKey)
            clamp.setValue(CIVector(x: zebraThreshold, y: zebraThreshold, z: zebraThreshold, w: 0), forKey: "inputMinComponents")
            clamp.setValue(CIVector(x: 1, y: 1, z: 1, w: 1), forKey: "inputMaxComponents")

            if let s = stripeImg, let mask = clamp.outputImage,
               let blend = CIFilter(name: "CIBlendWithMask") {
                blend.setValue(s, forKey: kCIInputImageKey)
                blend.setValue(CIImage.empty(), forKey: kCIInputBackgroundImageKey)
                blend.setValue(mask, forKey: kCIInputMaskImageKey)
                let zebraOut = blend.outputImage?.cropped(to: base.extent)
                if let existing = overlay, let z = zebraOut {
                    overlay = z.composited(over: existing)
                } else {
                    overlay = zebraOut
                }
            }
        }

        guard let finalImg = overlay,
              let cg = ciContext.createCGImage(finalImg, from: base.extent) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
}
