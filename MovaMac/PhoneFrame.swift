import Accelerate
import CoreGraphics
import CoreVideo
import VideoToolbox

/// One picture of the iPhone's screen on its way to being read. It stays as the decoder's own
/// pixels until text recognition really needs an image: most frames are unchanged and never do.
nonisolated struct PhoneFrame: @unchecked Sendable {
    let pixels: CVPixelBuffer

    func image() -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        return image
    }

    var isLandscape: Bool { CVPixelBufferGetWidth(pixels) > CVPixelBufferGetHeight(pixels) }

    static func crop(_ image: CGImage, to area: TextBox) -> CGImage? {
        image.cropping(to: CGRect(x: area.x * Double(image.width), y: area.y * Double(image.height),
                                  width: area.width * Double(image.width), height: area.height * Double(image.height)).integral)
    }

    /// The picture, or an area of it, shrunk to `side` × `side` grey levels (0…255), straight
    /// from the pixels.
    func fingerprint(side: Int, area: TextBox? = nil) -> [UInt8]? {
        let format = CVPixelBufferGetPixelFormatType(pixels)
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_32BGRA:
            break
        default:
            guard let whole = image() else { return nil }
            return Self.fingerprint(area.flatMap { Self.crop(whole, to: $0) } ?? whole, side: side)
        }
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        if format == kCVPixelFormatType_32BGRA {
            guard let small = shrink(CVPixelBufferGetBaseAddress(pixels), width: CVPixelBufferGetWidth(pixels),
                                     height: CVPixelBufferGetHeight(pixels), rowBytes: CVPixelBufferGetBytesPerRow(pixels),
                                     side: side, channels: 4, area: area) else { return nil }
            return (0..<side * side).map { i in
                UInt8((Int(small[i * 4]) * 11 + Int(small[i * 4 + 1]) * 59 + Int(small[i * 4 + 2]) * 30) / 100)
            }
        }
        // The first plane is the brightness, which is all a fingerprint needs.
        guard let small = shrink(CVPixelBufferGetBaseAddressOfPlane(pixels, 0), width: CVPixelBufferGetWidthOfPlane(pixels, 0),
                                 height: CVPixelBufferGetHeightOfPlane(pixels, 0),
                                 rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), side: side, channels: 1, area: area) else { return nil }
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return small }
        return small.map { UInt8(min(255, max(0, (Int($0) - 16) * 255 / 219))) } // video range is 16…235
    }

    private func shrink(_ base: UnsafeMutableRawPointer?, width: Int, height: Int, rowBytes: Int, side: Int, channels: Int, area: TextBox?) -> [UInt8]? {
        guard let base else { return nil }
        var part = (x: 0, y: 0, width: width, height: height)
        if let area {
            part.x = min(max(Int(area.x * Double(width)), 0), width - 1)
            part.y = min(max(Int(area.y * Double(height)), 0), height - 1)
            part.width = min(max(Int(area.width * Double(width)), 1), width - part.x)
            part.height = min(max(Int(area.height * Double(height)), 1), height - part.y)
        }
        var source = vImage_Buffer(data: base + part.y * rowBytes + part.x * channels, height: vImagePixelCount(part.height),
                                   width: vImagePixelCount(part.width), rowBytes: rowBytes)
        var small = [UInt8](repeating: 0, count: side * side * channels)
        let error = small.withUnsafeMutableBytes { bytes -> vImage_Error in
            var target = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side),
                                       rowBytes: side * channels)
            let flags = vImage_Flags(kvImageDoNotTile)
            return channels == 4 ? vImageScale_ARGB8888(&source, &target, nil, flags) : vImageScale_Planar8(&source, &target, nil, flags)
        }
        return error == kvImageNoError ? small : nil
    }

    /// For pixel formats that can't be read directly.
    static func fingerprint(_ image: CGImage, side: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: side * side)
        let made = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return made ? pixels : nil
    }
}
