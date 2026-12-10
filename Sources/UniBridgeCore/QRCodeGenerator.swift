import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Generates crisp, high-contrast QR codes for LAN/mobile pairing and decodes QR images.
public enum QRCodeGenerator {
    public static func generatePNGData(for payload: String, size: Int = 512) -> Data? {
        guard let cgImage = generateCGImage(for: payload, size: size) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    public static func generateNSImage(for payload: String, size: Int = 512) -> NSImage? {
        guard let cgImage = generateCGImage(for: payload, size: size) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    public static func generateCGImage(for payload: String, size: Int = 512) -> CGImage? {
        guard !payload.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let colorFilter = CIFilter.falseColor()
        colorFilter.inputImage = outputImage
        colorFilter.color0 = CIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 1.0)
        colorFilter.color1 = CIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

        guard let colored = colorFilter.outputImage else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let rawCG = context.createCGImage(colored, from: extent) else { return nil }

        let targetSize = max(128, size)
        let quietZone = Int(Double(targetSize) * 0.08)
        let innerSize = targetSize - quietZone * 2

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgCtx = CGContext(
                  data: nil,
                  width: targetSize,
                  height: targetSize,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        cgCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cgCtx.fill(CGRect(x: 0, y: 0, width: targetSize, height: targetSize))
        cgCtx.interpolationQuality = .none
        cgCtx.draw(rawCG, in: CGRect(x: quietZone, y: quietZone, width: innerSize, height: innerSize))

        return cgCtx.makeImage()
    }

    public static func decodeQRString(fromImageURL url: URL) -> String? {
        guard let ciImage = CIImage(contentsOf: url) else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) as? [CIQRCodeFeature]
        return features?.compactMap(\.messageString).first(where: { !$0.isEmpty })
    }
}
