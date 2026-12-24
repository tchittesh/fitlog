import Foundation
import simd

/// Real-world measurements taken by ARKit when a food photo is captured.
public struct PhotoScale: Codable, Equatable, Sendable {
    public var distanceCm: Double
    public var frameWidthCm: Double
    public var frameHeightCm: Double
    /// Highest point above the table near the centre, from LiDAR.
    public var heightCm: Double?
    /// Everything above the table near the centre, dishes included, from LiDAR.
    public var volumeMl: Double?

    public init(distanceCm: Double, frameWidthCm: Double, frameHeightCm: Double, heightCm: Double? = nil, volumeMl: Double? = nil) {
        self.distanceCm = distanceCm; self.frameWidthCm = frameWidthCm; self.frameHeightCm = frameHeightCm
        self.heightCm = heightCm; self.volumeMl = volumeMl
    }

    public var prompt: String {
        var s = String(format: "ARKit measurements: camera to table along the view axis %.0f cm. At table depth the full photo spans about %.1f cm wide by %.1f cm tall at its centre (perspective makes near objects look larger). A 5 cm scale bar for that depth is drawn at the lower left.", distanceCm, frameWidthCm, frameHeightCm)
        if let heightCm, let volumeMl {
            s += String(format: " LiDAR: the tallest point near the centre is %.1f cm above the table, and everything above the table there, INCLUDING plates and bowls, encloses about %.0f ml.", heightCm, volumeMl)
        }
        return s
    }
}

public struct DepthGrid {
    public var width: Int, height: Int
    /// Metres along the camera axis, row-major.
    public var depth: [Float]
    /// Intrinsics already scaled to this grid.
    public var fx: Float, fy: Float, cx: Float, cy: Float
    public init(width: Int, height: Int, depth: [Float], fx: Float, fy: Float, cx: Float, cy: Float) {
        self.width = width; self.height = height; self.depth = depth
        self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy
    }

    /// Integrates height above a horizontal table within `radius` metres of `center` (world space, y up).
    public func aboveTable(camera: simd_float4x4, center: SIMD3<Float>, radius: Float = 0.16)
        -> (heightCm: Double, volumeMl: Double)? {
        var volume = 0.0, heights: [Float] = []
        for v in 0..<height {
            for u in 0..<width {
                let d = depth[v * width + u]
                guard d.isFinite, d > 0.05, d < 3 else { continue }
                let ray = SIMD4<Float>((Float(u) + 0.5 - cx) / fx, -(Float(v) + 0.5 - cy) / fy, -1, 0)
                let world = camera * ray
                let p = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z) + d * SIMD3(world.x, world.y, world.z)
                let h = p.y - center.y
                guard h > 0.004, h < 0.25, simd_length(SIMD2(p.x - center.x, p.z - center.z)) < radius else { continue }
                // Horizontal area this pixel covers.
                let area = d * d / (fx * fy) / max(abs(world.y), 0.2)
                volume += Double(h * area)
                heights.append(h)
            }
        }
        guard heights.count > 20 else { return nil }
        heights.sort()
        // 98th percentile, so one noisy pixel does not set the height.
        return (Double(heights[Int(Double(heights.count - 1) * 0.98)]) * 100, volume * 1_000_000)
    }
}
