// Adapted from Evan Wallace's ThumbHash reference implementation (MIT License).
// Copyright (c) 2023 Evan Wallace — https://github.com/evanw/thumbhash

import Foundation

/// Decoded RGBA bitmap produced from an Immich Base64 ThumbHash string.
public struct ThumbHashImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) {
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

public enum ThumbHashDecoder {
    public static func decode(base64: String) -> ThumbHashImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return decode(hash: data)
    }

    public static func decode(hash: Data) -> ThumbHashImage? {
        let bytes = [UInt8](hash)
        guard bytes.count >= 5 else { return nil }

        let header24 = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16)
        let header16 = UInt16(bytes[3]) | (UInt16(bytes[4]) << 8)

        let lDC = Float(header24 & 63) / 63.0
        let pDC = Float((header24 >> 6) & 63) / 31.5 - 1.0
        let qDC = Float((header24 >> 12) & 63) / 31.5 - 1.0
        let lScale = Float((header24 >> 18) & 31) / 31.0
        let hasAlpha = ((header24 >> 23) & 1) != 0

        let pScale = Float((header16 >> 3) & 63) / 63.0
        let qScale = Float((header16 >> 9) & 63) / 63.0
        let isLandscape = ((header16 >> 15) & 1) != 0

        let lx = max(3, isLandscape ? (hasAlpha ? 5 : 7) : Int(header16 & 7))
        let ly = max(3, isLandscape ? Int(header16 & 7) : (hasAlpha ? 5 : 7))

        var aDC: Float = 1.0
        var aScale: Float = 1.0
        if hasAlpha {
            guard bytes.count >= 6 else { return nil }
            aDC = Float(bytes[5] & 15) / 15.0
            aScale = Float(bytes[5] >> 4) / 15.0
        }

        let acStart = hasAlpha ? 6 : 5
        var acIndex = 0

        func decodeChannel(nx: Int, ny: Int, scale: Float) -> [Float] {
            var ac: [Float] = []
            for cy in 0..<ny {
                var cx = cy > 0 ? 0 : 1
                while cx * ny < nx * (ny - cy) {
                    let byteIdx = acStart + (acIndex >> 1)
                    let nibble: UInt8
                    if byteIdx < bytes.count {
                        nibble = (bytes[byteIdx] >> ((acIndex & 1) << 2)) & 15
                    } else {
                        nibble = 7
                    }
                    ac.append((Float(nibble) / 7.5 - 1.0) * scale)
                    acIndex += 1
                    cx += 1
                }
            }
            return ac
        }

        let lAC = decodeChannel(nx: lx, ny: ly, scale: lScale)
        let pAC = decodeChannel(nx: 3, ny: 3, scale: pScale * 1.25)
        let qAC = decodeChannel(nx: 3, ny: 3, scale: qScale * 1.25)
        let aAC = hasAlpha ? decodeChannel(nx: 5, ny: 5, scale: aScale) : []

        let ratio = approximateAspectRatio(bytes: bytes)
        let w = Int((ratio > 1 ? 32.0 : 32.0 * ratio).rounded())
        let h = Int((ratio > 1 ? 32.0 / ratio : 32.0).rounded())
        guard w > 0, h > 0 else { return nil }

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cxStop = max(lx, hasAlpha ? 5 : 3)
        let cyStop = max(ly, hasAlpha ? 5 : 3)
        var fx = [Float](repeating: 0, count: cxStop)
        var fy = [Float](repeating: 0, count: cyStop)

        var idx = 0
        for y in 0..<h {
            for cy in 0..<cyStop {
                fy[cy] = cos(Float.pi / Float(h) * (Float(y) + 0.5) * Float(cy))
            }
            for x in 0..<w {
                var l = lDC
                var p = pDC
                var q = qDC
                var a = aDC

                for cx in 0..<cxStop {
                    fx[cx] = cos(Float.pi / Float(w) * (Float(x) + 0.5) * Float(cx))
                }

                // Luminance
                var j = 0
                for cy in 0..<ly {
                    let fy2 = fy[cy] * 2.0
                    var cx = cy > 0 ? 0 : 1
                    while cx * ly < lx * (ly - cy) {
                        l += lAC[j] * fx[cx] * fy2
                        j += 1
                        cx += 1
                    }
                }

                // Chrominance P & Q
                j = 0
                for cy in 0..<3 {
                    let fy2 = fy[cy] * 2.0
                    var cx = cy > 0 ? 0 : 1
                    while cx < 3 - cy {
                        let f = fx[cx] * fy2
                        p += pAC[j] * f
                        q += qAC[j] * f
                        j += 1
                        cx += 1
                    }
                }

                // Alpha
                if hasAlpha {
                    j = 0
                    for cy in 0..<5 {
                        let fy2 = fy[cy] * 2.0
                        var cx = cy > 0 ? 0 : 1
                        while cx < 5 - cy {
                            a += aAC[j] * fx[cx] * fy2
                            j += 1
                            cx += 1
                        }
                    }
                }

                let b = l - (2.0 / 3.0) * p
                let r = (3.0 * l - b + q) / 2.0
                let g = r - q

                rgba[idx] = UInt8(max(0, min(255, (r * 255.0).rounded())))
                rgba[idx + 1] = UInt8(max(0, min(255, (g * 255.0).rounded())))
                rgba[idx + 2] = UInt8(max(0, min(255, (b * 255.0).rounded())))
                rgba[idx + 3] = UInt8(max(0, min(255, (a * 255.0).rounded())))
                idx += 4
            }
        }

        return ThumbHashImage(width: w, height: h, rgba: rgba)
    }

    private static func approximateAspectRatio(bytes: [UInt8]) -> Float {
        guard bytes.count >= 5 else { return 1.0 }
        let header = bytes[3]
        let hasAlpha = (bytes[2] & 0x80) != 0
        let isLandscape = (bytes[4] & 0x80) != 0
        let lx = isLandscape ? (hasAlpha ? 5 : 7) : Int(header & 7)
        let ly = isLandscape ? Int(header & 7) : (hasAlpha ? 5 : 7)
        guard ly > 0 else { return 1.0 }
        return Float(lx) / Float(ly)
    }
}
