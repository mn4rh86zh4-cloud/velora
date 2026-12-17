import Foundation

// MARK: - Deterministic PRNG (SplitMix64)

public struct DeterministicRNG: Sendable, Codable, Equatable {
    public private(set) var state: UInt64

    public init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    public mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Uniform float in [0, 1)
    public mutating func nextFloat() -> Float {
        let bits = UInt32(nextUInt64() >> 40)
        return Float(bits) / Float(1 << 24)
    }

    /// Uniform float in [min, max]
    public mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        return range.lowerBound + nextFloat() * (range.upperBound - range.lowerBound)
    }

    /// Approximate Gaussian N(0, 1) via Box-Muller with floor clamp
    public mutating func nextGaussian() -> Float {
        let u1 = max(1e-6, nextFloat())
        let u2 = nextFloat()
        return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
    }

    public mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 1 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }
}

// MARK: - 2D Vector (Metric Pitch XY)

public struct Vec2: Sendable, Codable, Equatable, Hashable {
    public var x: Float
    public var y: Float

    public static let zero = Vec2(0, 0)
    public static let unitX = Vec2(1, 0)
    public static let unitY = Vec2(0, 1)

    @inline(__always)
    public init(_ x: Float, _ y: Float) {
        self.x = x
        self.y = y
    }

    @inline(__always)
    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }

    @inline(__always)
    public var lengthSquared: Float { x * x + y * y }

    @inline(__always)
    public var length: Float { sqrt(x * x + y * y) }

    @inline(__always)
    public var normalized: Vec2 {
        let lenSq = lengthSquared
        guard lenSq > 1e-10 else { return .zero }
        let inv = 1.0 / sqrt(lenSq)
        return Vec2(x * inv, y * inv)
    }

    @inline(__always)
    public func dot(_ other: Vec2) -> Float {
        x * other.x + y * other.y
    }

    /// 2D scalar cross product (z-component of 3D cross)
    @inline(__always)
    public func cross(_ other: Vec2) -> Float {
        x * other.y - y * other.x
    }

    @inline(__always)
    public func distance(to other: Vec2) -> Float {
        (self - other).length
    }

    @inline(__always)
    public func distanceSquared(to other: Vec2) -> Float {
        (self - other).lengthSquared
    }

    @inline(__always)
    public func rotated(by radians: Float) -> Vec2 {
        let c = cos(radians)
        let s = sin(radians)
        return Vec2(x * c - y * s, x * s + y * c)
    }

    @inline(__always)
    public func clamped(maxLength: Float) -> Vec2 {
        let lenSq = lengthSquared
        guard lenSq > maxLength * maxLength && lenSq > 1e-10 else { return self }
        let scale = maxLength / sqrt(lenSq)
        return Vec2(x * scale, y * scale)
    }

    @inline(__always)
    public static func lerp(_ a: Vec2, _ b: Vec2, t: Float) -> Vec2 {
        Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }

    @inline(__always)
    public static func fromAngle(_ radians: Float) -> Vec2 {
        Vec2(cos(radians), sin(radians))
    }

    @inline(__always)
    public var angle: Float {
        atan2(y, x)
    }

    @inline(__always) public static func + (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(lhs.x + rhs.x, lhs.y + rhs.y) }
    @inline(__always) public static func - (lhs: Vec2, rhs: Vec2) -> Vec2 { Vec2(lhs.x - rhs.x, lhs.y - rhs.y) }
    @inline(__always) public static func * (lhs: Vec2, rhs: Float) -> Vec2 { Vec2(lhs.x * rhs, lhs.y * rhs) }
    @inline(__always) public static func * (lhs: Float, rhs: Vec2) -> Vec2 { Vec2(lhs * rhs.x, lhs * rhs.y) }
    @inline(__always) public static func / (lhs: Vec2, rhs: Float) -> Vec2 { Vec2(lhs.x / rhs, lhs.y / rhs) }
    @inline(__always) public static prefix func - (v: Vec2) -> Vec2 { Vec2(-v.x, -v.y) }
    @inline(__always) public static func += (lhs: inout Vec2, rhs: Vec2) { lhs = lhs + rhs }
    @inline(__always) public static func -= (lhs: inout Vec2, rhs: Vec2) { lhs = lhs - rhs }
    @inline(__always) public static func *= (lhs: inout Vec2, rhs: Float) { lhs = lhs * rhs }
}

// MARK: - 3D Vector (Right-Handed Metric: X Goal-to-Goal, Y Touchline, Z Up)

public struct Vec3: Sendable, Codable, Equatable, Hashable {
    public var x: Float
    public var y: Float
    public var z: Float

    public static let zero = Vec3(0, 0, 0)
    public static let unitX = Vec3(1, 0, 0)
    public static let unitY = Vec3(0, 1, 0)
    public static let unitZ = Vec3(0, 0, 1)

    @inline(__always)
    public init(_ x: Float, _ y: Float, _ z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }

    @inline(__always)
    public init(x: Float, y: Float, z: Float) {
        self.x = x
        self.y = y
        self.z = z
    }

    @inline(__always)
    public init(_ xy: Vec2, z: Float = 0) {
        self.x = xy.x
        self.y = xy.y
        self.z = z
    }

    @inline(__always)
    public var xy: Vec2 { Vec2(x, y) }

    @inline(__always)
    public var lengthSquared: Float { x * x + y * y + z * z }

    @inline(__always)
    public var length: Float { sqrt(lengthSquared) }

    @inline(__always)
    public var normalized: Vec3 {
        let lenSq = lengthSquared
        guard lenSq > 1e-10 else { return .zero }
        let inv = 1.0 / sqrt(lenSq)
        return Vec3(x * inv, y * inv, z * inv)
    }

    @inline(__always)
    public func dot(_ other: Vec3) -> Float {
        x * other.x + y * other.y + z * other.z
    }

    @inline(__always)
    public func cross(_ other: Vec3) -> Vec3 {
        Vec3(
            y * other.z - z * other.y,
            z * other.x - x * other.z,
            x * other.y - y * other.x
        )
    }

    @inline(__always)
    public func distance(to other: Vec3) -> Float {
        (self - other).length
    }

    @inline(__always)
    public func distanceSquared(to other: Vec3) -> Float {
        (self - other).lengthSquared
    }

    @inline(__always)
    public func clamped(maxLength: Float) -> Vec3 {
        let lenSq = lengthSquared
        guard lenSq > maxLength * maxLength && lenSq > 1e-10 else { return self }
        let scale = maxLength / sqrt(lenSq)
        return self * scale
    }

    @inline(__always)
    public static func lerp(_ a: Vec3, _ b: Vec3, t: Float) -> Vec3 {
        Vec3(
            a.x + (b.x - a.x) * t,
            a.y + (b.y - a.y) * t,
            a.z + (b.z - a.z) * t
        )
    }

    @inline(__always) public static func + (lhs: Vec3, rhs: Vec3) -> Vec3 { Vec3(lhs.x + rhs.x, lhs.y + rhs.y, lhs.z + rhs.z) }
    @inline(__always) public static func - (lhs: Vec3, rhs: Vec3) -> Vec3 { Vec3(lhs.x - rhs.x, lhs.y - rhs.y, lhs.z - rhs.z) }
    @inline(__always) public static func * (lhs: Vec3, rhs: Float) -> Vec3 { Vec3(lhs.x * rhs, lhs.y * rhs, lhs.z * rhs) }
    @inline(__always) public static func * (lhs: Float, rhs: Vec3) -> Vec3 { Vec3(lhs * rhs.x, lhs * rhs.y, lhs * rhs.z) }
    @inline(__always) public static func / (lhs: Vec3, rhs: Float) -> Vec3 { Vec3(lhs.x / rhs, lhs.y / rhs, lhs.z / rhs) }
    @inline(__always) public static prefix func - (v: Vec3) -> Vec3 { Vec3(-v.x, -v.y, -v.z) }
    @inline(__always) public static func += (lhs: inout Vec3, rhs: Vec3) { lhs = lhs + rhs }
    @inline(__always) public static func -= (lhs: inout Vec3, rhs: Vec3) { lhs = lhs - rhs }
    @inline(__always) public static func *= (lhs: inout Vec3, rhs: Float) { lhs = lhs * rhs }
}

// MARK: - Quaternion & 4x4 Transform Matrix (for Skeleton, IK & Camera)

public struct Quat: Sendable, Codable, Equatable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var w: Float

    public static let identity = Quat(0, 0, 0, 1)

    @inline(__always)
    public init(_ x: Float, _ y: Float, _ z: Float, _ w: Float) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    public init(axis: Vec3, angle: Float) {
        let n = axis.normalized
        let half = angle * 0.5
        let s = sin(half)
        self.x = n.x * s
        self.y = n.y * s
        self.z = n.z * s
        self.w = cos(half)
    }

    public var normalized: Quat {
        let lenSq = x * x + y * y + z * z + w * w
        guard lenSq > 1e-10 else { return .identity }
        let inv = 1.0 / sqrt(lenSq)
        return Quat(x * inv, y * inv, z * inv, w * inv)
    }

    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
        )
    }

    public func act(_ v: Vec3) -> Vec3 {
        let u = Vec3(x, y, z)
        let uv = u.cross(v)
        let uuv = u.cross(uv)
        return v + ((uv * w) + uuv) * 2.0
    }

    public static func slerp(_ a: Quat, _ b: Quat, t: Float) -> Quat {
        var bAdj = b
        var cosHalfTheta = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
        if cosHalfTheta < 0 {
            bAdj = Quat(-b.x, -b.y, -b.z, -b.w)
            cosHalfTheta = -cosHalfTheta
        }
        if cosHalfTheta >= 0.9995 {
            return Quat(
                a.x + (bAdj.x - a.x) * t,
                a.y + (bAdj.y - a.y) * t,
                a.z + (bAdj.z - a.z) * t,
                a.w + (bAdj.w - a.w) * t
            ).normalized
        }
        let halfTheta = acos(min(1.0, max(-1.0, cosHalfTheta)))
        let sinHalfTheta = sqrt(1.0 - cosHalfTheta * cosHalfTheta)
        let ratioA = sin((1.0 - t) * halfTheta) / sinHalfTheta
        let ratioB = sin(t * halfTheta) / sinHalfTheta
        return Quat(
            a.x * ratioA + bAdj.x * ratioB,
            a.y * ratioA + bAdj.y * ratioB,
            a.z * ratioA + bAdj.z * ratioB,
            a.w * ratioA + bAdj.w * ratioB
        )
    }

    /// Shortest-arc rotation taking unit vector `from` to unit vector `to`
    public static func fromTo(from u: Vec3, to v: Vec3) -> Quat {
        let f = u.normalized
        let t = v.normalized
        let d = f.dot(t)
        if d >= 0.99999 {
            return .identity
        }
        if d <= -0.99999 {
            var ortho = Vec3.unitX.cross(f)
            if ortho.lengthSquared < 1e-6 {
                ortho = Vec3.unitY.cross(f)
            }
            return Quat(axis: ortho.normalized, angle: .pi)
        }
        let c = f.cross(t)
        return Quat(c.x, c.y, c.z, 1.0 + d).normalized
    }
}

public struct Mat4: Sendable, Codable, Equatable {
    /// Column-major 16 floats matching Metal simd_float4x4 layout
    public var m: [Float]

    public static let identity = Mat4([
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1
    ])

    public init(_ columnMajor: [Float]) {
        precondition(columnMajor.count == 16)
        self.m = columnMajor
    }

    public static func trs(translation t: Vec3, rotation q: Quat, scale s: Vec3 = Vec3(1, 1, 1)) -> Mat4 {
        let xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z
        let xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z
        let wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z

        return Mat4([
            (1 - 2 * (yy + zz)) * s.x, (2 * (xy + wz)) * s.x,     (2 * (xz - wy)) * s.x,     0,
            (2 * (xy - wz)) * s.y,     (1 - 2 * (xx + zz)) * s.y, (2 * (yz + wx)) * s.y,     0,
            (2 * (xz + wy)) * s.z,     (2 * (yz - wx)) * s.z,     (1 - 2 * (xx + yy)) * s.z, 0,
            t.x,                       t.y,                       t.z,                       1
        ])
    }

    public static func lookAt(eye: Vec3, target: Vec3, up: Vec3) -> Mat4 {
        let f = (target - eye).normalized
        let r = f.cross(up).normalized
        let u = r.cross(f)
        return Mat4([
            r.x, u.x, -f.x, 0,
            r.y, u.y, -f.y, 0,
            r.z, u.z, -f.z, 0,
            -r.dot(eye), -u.dot(eye), f.dot(eye), 1
        ])
    }

    /// Metal NDC perspective matrix (z in [0, 1], right-handed view space looking down -Z)
    public static func perspectiveMetal(fovYRadians: Float, aspect: Float, nearZ: Float, farZ: Float) -> Mat4 {
        let ys = 1.0 / tan(fovYRadians * 0.5)
        let xs = ys / max(0.01, aspect)
        let zs = farZ / (nearZ - farZ)
        return Mat4([
            xs, 0,  0,          0,
            0,  ys, 0,          0,
            0,  0,  zs,        -1,
            0,  0,  nearZ * zs, 0
        ])
    }

    public static func * (a: Mat4, b: Mat4) -> Mat4 {
        var r = [Float](repeating: 0, count: 16)
        for col in 0..<4 {
            for row in 0..<4 {
                var sum: Float = 0
                for k in 0..<4 {
                    sum += a.m[k * 4 + row] * b.m[col * 4 + k]
                }
                r[col * 4 + row] = sum
            }
        }
        return Mat4(r)
    }
}

// MARK: - Angle & Swept Collision Geometry Helpers

public enum MathUtil {
    @inline(__always)
    public static func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T {
        min(hi, max(lo, v))
    }

    @inline(__always)
    public static func lerp(_ a: Float, _ b: Float, t: Float) -> Float {
        a + (b - a) * t
    }

    /// Wraps angle in radians into [-pi, +pi]
    @inline(__always)
    public static func wrapAngle(_ angle: Float) -> Float {
        var a = fmod(angle + .pi, 2.0 * .pi)
        if a < 0 { a += 2.0 * .pi }
        return a - .pi
    }

    /// Shortest signed angular difference from `from` to `to` in [-pi, +pi]
    @inline(__always)
    public static func angleDelta(from: Float, to: Float) -> Float {
        wrapAngle(to - from)
    }

    @inline(__always)
    public static func lerpAngle(from: Float, to: Float, t: Float) -> Float {
        wrapAngle(from + angleDelta(from: from, to: to) * t)
    }

    /// Closest point on 3D segment AB to point P
    @inline(__always)
    public static func closestPointOnSegment(p: Vec3, a: Vec3, b: Vec3) -> (point: Vec3, t: Float) {
        let ab = b - a
        let lenSq = ab.lengthSquared
        guard lenSq > 1e-10 else { return (a, 0) }
        let t = clamp((p - a).dot(ab) / lenSq, 0.0, 1.0)
        return (a + ab * t, t)
    }

    /// Closest points between segment P1-Q1 and segment P2-Q2 (Ericson, Real-Time Collision Detection)
    public static func closestPointsSegmentSegment(
        p1: Vec3, q1: Vec3,
        p2: Vec3, q2: Vec3
    ) -> (c1: Vec3, c2: Vec3, s: Float, t: Float, distSq: Float) {
        let d1 = q1 - p1
        let d2 = q2 - p2
        let r = p1 - p2
        let a = d1.lengthSquared
        let e = d2.lengthSquared
        let f = d2.dot(r)

        var s: Float = 0
        var t: Float = 0

        if a <= 1e-9 && e <= 1e-9 {
            return (p1, p2, 0, 0, (p1 - p2).lengthSquared)
        }
        if a <= 1e-9 {
            s = 0
            t = clamp(f / e, 0.0, 1.0)
        } else {
            let c = d1.dot(r)
            if e <= 1e-9 {
                t = 0
                s = clamp(-c / a, 0.0, 1.0)
            } else {
                let b = d1.dot(d2)
                let denom = a * e - b * b
                if denom != 0.0 {
                    s = clamp((b * f - c * e) / denom, 0.0, 1.0)
                } else {
                    s = 0.0
                }
                t = (b * s + f) / e
                if t < 0.0 {
                    t = 0.0
                    s = clamp(-c / a, 0.0, 1.0)
                } else if t > 1.0 {
                    t = 1.0
                    s = clamp((b - c) / a, 0.0, 1.0)
                }
            }
        }
        let c1 = p1 + d1 * s
        let c2 = p2 + d2 * t
        return (c1, c2, s, t, (c1 - c2).lengthSquared)
    }
}

public struct Capsule3D: Sendable, Codable, Equatable {
    public var a: Vec3
    public var b: Vec3
    public var radius: Float
    public var velocity: Vec3

    public init(a: Vec3, b: Vec3, radius: Float, velocity: Vec3 = .zero) {
        self.a = a
        self.b = b
        self.radius = radius
        self.velocity = velocity
    }
}
