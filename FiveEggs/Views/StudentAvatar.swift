import ImageIO
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

nonisolated struct StudentAvatar: Sendable {
    @concurrent static func decode(_ data: Data) async -> StudentAvatar? {
        guard !Task.isCancelled else { return nil }
        return StudentAvatar(data: data)
    }

    let image: CGImage
    let tones: [Color]

    init?(data: Data?) {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 360
              ] as CFDictionary) else { return nil }
        image = thumbnail
        tones = Self.palette(from: thumbnail)
    }

    private static func palette(from image: CGImage) -> [Color] {
        let side = 32
        let extent = CGFloat(side)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue
              ),
              let bytes = context.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else { return [] }
        let scale = extent / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: (extent - width) / 2, y: (extent - height) / 2, width: width, height: height))

        var buckets = Array(repeating: Swatch(), count: 12)
        for y in 0..<side {
            for x in 0..<side {
                let dx = Double(x) + 0.5 - Double(side) / 2
                let dy = Double(y) + 0.5 - Double(side) / 2
                guard dx * dx + dy * dy <= Double(side * side) / 4 else { continue }
                let index = (y * side + x) * 4
                let alpha = CGFloat(bytes[index + 3])
                guard alpha >= 128 else { continue }
                let red = CGFloat(bytes[index]) / alpha
                let green = CGFloat(bytes[index + 1]) / alpha
                let blue = CGFloat(bytes[index + 2]) / alpha
                var hue: CGFloat = 0
                var saturation: CGFloat = 0
                var brightness: CGFloat = 0
                #if os(macOS)
                NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
                    .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                #else
                UIColor(red: red, green: green, blue: blue, alpha: 1)
                    .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                #endif
                guard saturation >= 0.12, brightness >= 0.20 else { continue }
                let bucket = min(Int(hue * CGFloat(buckets.count)), buckets.count - 1)
                let weight = saturation * brightness * alpha / 255
                buckets[bucket].add(red: red, green: green, blue: blue, weight: weight)
            }
        }

        let ranked = buckets.indices.sorted { buckets[$0].weight > buckets[$1].weight }
        guard let first = ranked.first, buckets[first].weight > 0 else { return [.gray] }
        let second = ranked.dropFirst().first { index in
            let distance = abs(index - first)
            return min(distance, buckets.count - distance) >= 2 && buckets[index].weight >= buckets[first].weight * 0.28
        }
        return [buckets[first].color] + (second.map { [buckets[$0].color] } ?? [])
    }

    private struct Swatch {
        var weight: CGFloat = 0
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0

        mutating func add(red: CGFloat, green: CGFloat, blue: CGFloat, weight: CGFloat) {
            self.weight += weight
            self.red += red * weight
            self.green += green * weight
            self.blue += blue * weight
        }

        var color: Color {
            Color(red: red / weight, green: green / weight, blue: blue / weight)
        }
    }
}

struct StudentAvatarView: View {
    let avatar: StudentAvatar?
    let size: CGFloat

    var body: some View {
        Group {
            if let avatar {
                Image(decorative: avatar.image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: size))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
