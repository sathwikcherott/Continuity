import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum PairingQRCode {
    public static func image(for offer: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(offer.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let modules = output.cgImage ?? CIContext().createCGImage(output, from: output.extent) else { return nil }
        let scale = 4
        let margin = 4 * scale
        let width = modules.width * scale + 2 * margin
        let height = modules.height * scale + 2 * margin
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .none
        context.draw(modules, in: bounds.insetBy(dx: CGFloat(margin), dy: CGFloat(margin)))
        return context.makeImage()
    }
}
