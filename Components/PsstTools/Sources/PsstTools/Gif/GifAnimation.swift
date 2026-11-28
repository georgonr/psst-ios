// PSST (L2-D): GIF decoding with ImageIO (frames + delays) and an animated SwiftUI view — works on iOS and macOS,
// so the picker grid animates in the simulator gallery too.
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public struct GifAnimation: @unchecked Sendable {
    public var frames: [CGImage]
    public var delays: [Double]
    public var pixelWidth: Int
    public var pixelHeight: Int

    public var duration: Double { delays.reduce(0, +) }

    /// Decodes up to `maxFrames` frames, downsampled to `maxPixelSize` (nil = full size).
    public init?(data: Data, maxPixelSize: Int? = 320, maxFrames: Int = 80) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = min(CGImageSourceGetCount(source), maxFrames)
        guard count > 0 else { return nil }
        var frames: [CGImage] = []
        var delays: [Double] = []
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true]
        if let maxPixelSize { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize }
        for index in 0..<count {
            let image = maxPixelSize == nil ? CGImageSourceCreateImageAtIndex(source, index, nil)
                : CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            guard let image else { continue }
            frames.append(image)
            delays.append(Self.delay(source: source, index: index))
        }
        guard let first = frames.first else { return nil }
        self.frames = frames
        self.delays = delays
        pixelWidth = first.width
        pixelHeight = first.height
    }

    /// The frame shown at `time` (seconds since start), looping.
    public func frameIndex(at time: Double) -> Int {
        guard frames.count > 1, duration > 0 else { return 0 }
        var t = time.truncatingRemainder(dividingBy: duration)
        for (index, delay) in delays.enumerated() {
            if t < delay { return index }
            t -= delay
        }
        return frames.count - 1
    }

    /// Browsers treat delays under 20 ms as 100 ms; so do we.
    static func delay(source: CGImageSource, index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let value = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return value < 0.02 ? 0.1 : value
    }

    /// Image size of a GIF (for the `info` of the sent m.image).
    public static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (width, height)
    }

    /// Builds an animated GIF (gallery and tests: mock data without network).
    public static func makeGIF(width: Int, height: Int, colors: [CGColor], delay: Double = 0.25) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, colors.count, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, color) in colors.enumerated() {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // A moving square so the animation is visible.
            context.setFillColor(CGColor(gray: 1, alpha: 0.85))
            let side = CGFloat(min(width, height)) / 3
            let step = (CGFloat(width) - side) / CGFloat(max(1, colors.count - 1))
            context.fill(CGRect(x: step * CGFloat(index), y: (CGFloat(height) - side) / 2, width: side, height: side))
            guard let image = context.makeImage() else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

public struct AnimatedGifView: View {
    let animation: GifAnimation

    public init(animation: GifAnimation) {
        self.animation = animation
    }

    public var body: some View {
        if animation.frames.count > 1 {
            TimelineView(.animation(minimumInterval: 0.03)) { context in
                frame(animation.frameIndex(at: context.date.timeIntervalSinceReferenceDate))
            }
        } else {
            frame(0)
        }
    }

    private func frame(_ index: Int) -> some View {
        Image(decorative: animation.frames[index], scale: 1)
            .resizable()
            .scaledToFill()
    }
}
