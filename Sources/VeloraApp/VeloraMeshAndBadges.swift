#if canImport(UIKit) && canImport(Metal)
import UIKit
import Metal
import simd
#if canImport(VeloraCore)
import VeloraCore
#endif

// MARK: - GPU Vertex Layouts Matching VeloraShaders.metal

public struct SkinnedMeshVertex {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    public var uv: SIMD2<Float>
    public var boneIndices: SIMD4<UInt16>
    public var boneWeights: SIMD4<Float>
    public var materialRegion: UInt32

    public init(
        position: SIMD3<Float>,
        normal: SIMD3<Float>,
        uv: SIMD2<Float>,
        boneIndex: UInt16,
        secondaryBone: UInt16 = 0,
        secondaryWeight: Float = 0.0,
        materialRegion: UInt32
    ) {
        self.position = position
        self.normal = simd_normalize(normal + SIMD3<Float>(0, 0, 1e-6))
        self.uv = uv
        self.boneIndices = SIMD4<UInt16>(boneIndex, secondaryBone, 0, 0)
        self.boneWeights = SIMD4<Float>(1.0 - secondaryWeight, secondaryWeight, 0, 0)
        self.materialRegion = materialRegion
    }
}

public struct StaticWorldVertex {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    public var color: SIMD4<Float>
    public var uv: SIMD2<Float>

    public init(position: SIMD3<Float>, normal: SIMD3<Float>, color: SIMD4<Float>, uv: SIMD2<Float> = .zero) {
        self.position = position
        self.normal = normal
        self.color = color
        self.uv = uv
    }
}

public struct CrowdInstanceGPU {
    public var positionAndPhase: SIMD4<Float>
    public var clubColorAndScale: SIMD4<Float>
}

public struct GPUMeshBuffer {
    public let vertexBuffer: MTLBuffer
    public let indexBuffer: MTLBuffer
    public let indexCount: Int
}

// MARK: - 19-Bone Indices & Skinning Matrix Builder

public enum AthleteBoneIndex: UInt16, CaseIterable {
    case pelvis = 0
    case spineLower = 1
    case chest = 2
    case neck = 3
    case head = 4
    case upperArmL = 5
    case forearmL = 6
    case handL = 7
    case upperArmR = 8
    case forearmR = 9
    case handR = 10
    case thighL = 11
    case shinL = 12
    case footL = 13
    case thighR = 14
    case shinR = 15
    case footR = 16
    case hairCrown = 17
    case bootToeL = 18
}

public enum VeloraSkinningPalette {
    /// Natural skin tone palette (6 diverse, restrained-specular tones)
    public static let skinTones: [SIMD4<Float>] = [
        SIMD4<Float>(0.93, 0.76, 0.65, 1.0),
        SIMD4<Float>(0.86, 0.66, 0.52, 1.0),
        SIMD4<Float>(0.75, 0.54, 0.39, 1.0),
        SIMD4<Float>(0.61, 0.41, 0.28, 1.0),
        SIMD4<Float>(0.45, 0.29, 0.20, 1.0),
        SIMD4<Float>(0.31, 0.20, 0.14, 1.0)
    ]

    public static func simdColor(_ rgb: RGBColor, alpha: Float = 1.0) -> SIMD4<Float> {
        SIMD4<Float>(rgb.r, rgb.g, rgb.b, alpha)
    }

    /// Computes 19 world bone matrices aligning bind-pose unit limb segments (+Z from 0..1) to solved IK joints!
    public static func computeBoneMatrices(
        pose: AthletePose,
        hipYaw: Float,
        heightMeters: Float,
        build: AthleteBuildType,
        bootTighteningOverride: Float? = nil
    ) -> [simd_float4x4] {
        var mats = [simd_float4x4](repeating: matrix_identity_float4x4, count: 19)
        let fwd = SIMD3<Float>(cos(hipYaw), sin(hipYaw), 0)
        let widthScale = build.limbThicknessScale
        let shoulderScale = build.shoulderWidthScale

        func s3(_ v: Vec3) -> SIMD3<Float> { SIMD3<Float>(v.x, v.y, v.z) }

        func segmentMatrix(from a: SIMD3<Float>, to b: SIMD3<Float>, forwardRef: SIMD3<Float>, radiusXY: SIMD2<Float>) -> simd_float4x4 {
            let delta = b - a
            let len = max(0.02, simd_length(delta))
            let zAxis = delta / len
            var xAxis = forwardRef - zAxis * simd_dot(forwardRef, zAxis)
            if simd_length_squared(xAxis) < 1e-5 {
                xAxis = SIMD3<Float>(1, 0, 0) - zAxis * zAxis.x
                if simd_length_squared(xAxis) < 1e-5 {
                    xAxis = SIMD3<Float>(0, 1, 0) - zAxis * zAxis.y
                }
            }
            xAxis = simd_normalize(xAxis)
            let yAxis = simd_cross(zAxis, xAxis)

            return simd_float4x4(columns: (
                SIMD4<Float>(xAxis * radiusXY.x, 0),
                SIMD4<Float>(yAxis * radiusXY.y, 0),
                SIMD4<Float>(zAxis * len, 0),
                SIMD4<Float>(a, 1)
            ))
        }

        var pelvisP = s3(pose.pelvis)
        var chestP = s3(pose.chest)
        var headP = s3(pose.head)
        var handLP = s3(pose.handL)
        var handRP = s3(pose.handR)
        var elbowLP = s3(pose.elbowL)
        var elbowRP = s3(pose.elbowR)
        var shLP = s3(pose.shoulderL)
        var shRP = s3(pose.shoulderR)
        var kneeLP = s3(pose.leftLeg.knee)
        var ankleLP = s3(pose.leftLeg.ankle)
        var toeLP = s3(pose.leftLeg.toe)
        var kneeRP = s3(pose.rightLeg.knee)
        var ankleRP = s3(pose.rightLeg.ankle)
        var toeRP = s3(pose.rightLeg.toe)
        var hipLP = s3(pose.leftLeg.hip)
        var hipRP = s3(pose.rightLeg.hip)

        // Home screen vignette animation: Floodlit player kneeling naturally on left knee tightening right boot laces
        let isKneelingVignette = (bootTighteningOverride != nil)
        if let t = bootTighteningOverride {
            let base = SIMD3<Float>(pelvisP.x, pelvisP.y, 0)
            let left = SIMD3<Float>(-fwd.y, fwd.x, 0)
            pelvisP = base + SIMD3<Float>(0, 0, 0.42 * heightMeters)
            chestP  = pelvisP + fwd * (0.16 * heightMeters) + SIMD3<Float>(0, 0, 0.19 * heightMeters)
            headP   = chestP + fwd * (0.09 * heightMeters) + SIMD3<Float>(0, 0, 0.14 * heightMeters)
            hipLP   = pelvisP + left * (0.056 * heightMeters)
            hipRP   = pelvisP - left * (0.056 * heightMeters)
            // Left knee resting cleanly on turf, right foot planted flat in front for lace tightening
            kneeLP  = base - fwd * 0.06
            kneeLP  += left * 0.10 + SIMD3<Float>(0, 0, 0.065)
            ankleLP = kneeLP - fwd * 0.36
            ankleLP.z += 0.04
            toeLP   = ankleLP - fwd * 0.13
            toeLP.z += 0.01
            kneeRP  = pelvisP + fwd * 0.30
            kneeRP  -= left * 0.09
            kneeRP.z += 0.03
            ankleRP = base + fwd * 0.34
            ankleRP -= left * 0.09
            ankleRP.z += 0.055
            toeRP   = ankleRP + fwd * 0.21
            shLP    = chestP + left * (0.100 * heightMeters * shoulderScale)
            shRP    = chestP - left * (0.100 * heightMeters * shoulderScale)
            let lacePull: Float = sin(t * 3.2) * 0.022
            // Wrist joints stop cleanly above and behind the laces so fingertips touch the top of the boot (never piercing turf)
            var wristTarget = ankleRP + fwd * 0.04
            wristTarget.z += 0.155
            let handLift = abs(lacePull) * 0.35
            let handSpread = left * (0.048 + lacePull)
            handLP  = wristTarget + handSpread
            handLP.z += handLift
            handRP  = wristTarget - handSpread
            handRP.z += handLift
            let midL = (shLP + handLP) * 0.5
            elbowLP = midL + left * 0.14
            elbowLP -= fwd * 0.06
            elbowLP.z += 0.07
            let midR = (shRP + handRP) * 0.5
            elbowRP = midR - left * 0.14
            elbowRP -= fwd * 0.06
            elbowRP.z += 0.07
        }

        // Classical 7.2-7.5 head athletic proportions derived cleanly from pelvis -> chest axis (keeps VeloraCore physics untouched)
        let torsoAxisRaw = chestP - pelvisP
        let torsoLen = max(0.05, simd_length(torsoAxisRaw))
        let torsoUp = torsoAxisRaw / torsoLen
        let leftAxis = SIMD3<Float>(-fwd.y, fwd.x, 0)

        let pelvisBottom = pelvisP - torsoUp * (0.055 * heightMeters)
        let waistP       = pelvisP + torsoUp * (0.085 * heightMeters)
        let collarTop    = chestP + torsoUp * (0.092 * heightMeters)
        let neckBase     = collarTop - torsoUp * (0.030 * heightMeters)

        // Head height ~1/7.3 of stature (~0.246 m for 1.80 m player); chin overhangs ~2.5 cm above jersey crew collar!
        let headHeight = heightMeters / 7.3
        let headUp: SIMD3<Float>
        let headForward: SIMD3<Float>
        let headChin: SIMD3<Float>
        let headTop: SIMD3<Float>
        if isKneelingVignette {
            headUp = simd_normalize(torsoUp + fwd * 0.42)
            headForward = simd_normalize(fwd - torsoUp * 0.42)
            let chinBase = collarTop + torsoUp * (0.012 * heightMeters)
            headChin = chinBase + fwd * (0.008 * heightMeters)
            headTop = headChin + headUp * headHeight
        } else {
            headUp = simd_normalize(SIMD3<Float>(torsoUp.x * 0.35, torsoUp.y * 0.35, 1.0))
            headForward = fwd
            headChin = collarTop + torsoUp * (0.014 * heightMeters)
            headTop = headChin + headUp * headHeight
        }
        // Anatomically, the neck attaches to the rear-center of the skull base behind the jawline, creating clean chin overhang
        let neckTopBase = headChin + headUp * (0.042 * heightMeters)
        let neckTop = neckTopBase - headForward * (0.022 * heightMeters)
        let neckStart = neckBase - headForward * (0.010 * heightMeters)

        // Anchor shoulder caps snugly inside the upper torso slope so sleeves flow cleanly off the shoulders (no shoulder pads!)
        let shoulderHeightOffset = chestP + torsoUp * (0.018 * heightMeters)
        let shoulderSideOffset = leftAxis * (0.095 * heightMeters * shoulderScale)
        let shoulderAnchorL = shoulderHeightOffset + shoulderSideOffset
        let shoulderAnchorR = shoulderHeightOffset - shoulderSideOffset

        let armBaseL = isKneelingVignette ? shLP : shoulderAnchorL
        let armBaseR = isKneelingVignette ? shRP : shoulderAnchorR

        mats[Int(AthleteBoneIndex.pelvis.rawValue)]     = segmentMatrix(from: pelvisBottom, to: waistP + torsoUp * (0.03 * heightMeters), forwardRef: fwd, radiusXY: SIMD2<Float>(0.112 * shoulderScale, 0.156 * shoulderScale))
        mats[Int(AthleteBoneIndex.spineLower.rawValue)] = segmentMatrix(from: waistP, to: chestP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.110 * shoulderScale, 0.158 * shoulderScale))
        mats[Int(AthleteBoneIndex.chest.rawValue)]      = segmentMatrix(from: waistP - torsoUp * (0.02 * heightMeters), to: collarTop, forwardRef: fwd, radiusXY: SIMD2<Float>(0.118 * shoulderScale, 0.186 * shoulderScale))
        mats[Int(AthleteBoneIndex.neck.rawValue)]       = segmentMatrix(from: neckStart, to: neckTop, forwardRef: headForward, radiusXY: SIMD2<Float>(0.033 * heightMeters * widthScale, 0.033 * heightMeters * widthScale))
        mats[Int(AthleteBoneIndex.head.rawValue)]       = segmentMatrix(from: headChin, to: headTop, forwardRef: headForward, radiusXY: SIMD2<Float>(0.059 * heightMeters, 0.050 * heightMeters))
        mats[Int(AthleteBoneIndex.hairCrown.rawValue)]  = mats[Int(AthleteBoneIndex.head.rawValue)]

        mats[Int(AthleteBoneIndex.upperArmL.rawValue)]  = segmentMatrix(from: armBaseL, to: elbowLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.051 * widthScale, 0.048 * widthScale))
        mats[Int(AthleteBoneIndex.forearmL.rawValue)]   = segmentMatrix(from: elbowLP, to: handLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.045 * widthScale, 0.041 * widthScale))
        var laceAimTarget = ankleRP + fwd * 0.10
        laceAimTarget.z += 0.06
        let handVecL = isKneelingVignette ? (laceAimTarget - handLP) : (handLP - elbowLP + SIMD3<Float>(0, 0, -1e-4))
        let handDirL = simd_normalize(handVecL)
        mats[Int(AthleteBoneIndex.handL.rawValue)]      = segmentMatrix(from: handLP - handDirL * 0.010, to: handLP + handDirL * (0.085 * heightMeters), forwardRef: fwd, radiusXY: SIMD2<Float>(0.040 * widthScale, 0.018 * widthScale))

        mats[Int(AthleteBoneIndex.upperArmR.rawValue)]  = segmentMatrix(from: armBaseR, to: elbowRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.051 * widthScale, 0.048 * widthScale))
        mats[Int(AthleteBoneIndex.forearmR.rawValue)]   = segmentMatrix(from: elbowRP, to: handRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.045 * widthScale, 0.041 * widthScale))
        let handVecR = isKneelingVignette ? (laceAimTarget - handRP) : (handRP - elbowRP + SIMD3<Float>(0, 0, -1e-4))
        let handDirR = simd_normalize(handVecR)
        mats[Int(AthleteBoneIndex.handR.rawValue)]      = segmentMatrix(from: handRP - handDirR * 0.010, to: handRP + handDirR * (0.085 * heightMeters), forwardRef: fwd, radiusXY: SIMD2<Float>(0.040 * widthScale, 0.018 * widthScale))

        mats[Int(AthleteBoneIndex.thighL.rawValue)]     = segmentMatrix(from: hipLP + torsoUp * 0.02, to: kneeLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.086 * widthScale, 0.080 * widthScale))
        mats[Int(AthleteBoneIndex.shinL.rawValue)]      = segmentMatrix(from: kneeLP, to: ankleLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.059 * widthScale, 0.055 * widthScale))
        mats[Int(AthleteBoneIndex.footL.rawValue)]      = segmentMatrix(from: ankleLP, to: toeLP, forwardRef: SIMD3<Float>(0, 0, 1), radiusXY: SIMD2<Float>(0.045, 0.050))
        mats[Int(AthleteBoneIndex.bootToeL.rawValue)]   = mats[Int(AthleteBoneIndex.footL.rawValue)]

        mats[Int(AthleteBoneIndex.thighR.rawValue)]     = segmentMatrix(from: hipRP + torsoUp * 0.02, to: kneeRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.086 * widthScale, 0.080 * widthScale))
        mats[Int(AthleteBoneIndex.shinR.rawValue)]      = segmentMatrix(from: kneeRP, to: ankleRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.059 * widthScale, 0.055 * widthScale))
        mats[Int(AthleteBoneIndex.footR.rawValue)]      = segmentMatrix(from: ankleRP, to: toeRP, forwardRef: SIMD3<Float>(0, 0, 1), radiusXY: SIMD2<Float>(0.045, 0.050))

        return mats
    }
}

// MARK: - 3-Tier LOD Anatomically Proportioned Skinned Athlete Mesh Builder

public enum VeloraAthleteMeshBuilder {
    /// Builds Tier 0 (high-detail closeup), Tier 1 (broadcast gameplay), and Tier 2 (wide/distant) rigged athlete meshes.
    /// Triangle budgets are concentrated on the sculpted head, 3D hair cap, and upper-body silhouette while keeping
    /// 22-player broadcast scenes lightweight for the A12 Bionic GPU.
    public static func buildAthleteLODMeshes(device: MTLDevice) -> [GPUMeshBuffer] {
        return [
            buildRiggedAthlete(device: device, radialSlices: 16, axialRings: 5, headSlices: 28, headRings: 18, includeDetail: true),
            buildRiggedAthlete(device: device, radialSlices: 10, axialRings: 4, headSlices: 16, headRings: 10, includeDetail: true),
            buildRiggedAthlete(device: device, radialSlices: 7,  axialRings: 3, headSlices: 10, headRings: 6,  includeDetail: false)
        ]
    }

    private static func buildRiggedAthlete(
        device: MTLDevice,
        radialSlices: Int,
        axialRings: Int,
        headSlices: Int,
        headRings: Int,
        includeDetail: Bool
    ) -> GPUMeshBuffer {
        var vertices: [SkinnedMeshVertex] = []
        var indices: [UInt32] = []

        /// Parametric grid helper that computes true outward normals via finite differences (dP/du x dP/dv),
        /// paired with inverse-transpose bone normal transformation in VeloraShaders.metal.
        func addParametricSurface(
            bone: AthleteBoneIndex,
            slices: Int,
            rings: Int,
            materialAt: (Float, Float) -> UInt32,
            positionAt: (Float, Float) -> SIMD3<Float>,
            secondaryBoneAt: ((Float) -> (UInt16, Float))? = nil
        ) {
            let baseVertex = UInt32(vertices.count)
            let du: Float = 0.0025
            let dv: Float = 0.0025

            for r in 0...rings {
                let v = Float(r) / Float(rings)
                let (secBone, secW) = secondaryBoneAt?(v) ?? (0, 0)
                for s in 0...slices {
                    let u = Float(s) / Float(slices)
                    let p = positionAt(u, v)

                    // Finite-difference tangent vectors for accurate sculpted shading
                    let uNext = u + du
                    let uPrev = u - du
                    let vNext = min(1.0, v + dv)
                    let vPrev = max(0.0, v - dv)
                    let dPdu = positionAt(uNext, v) - positionAt(uPrev, v)
                    let dPdv = positionAt(u, vNext) - positionAt(u, vPrev)
                    var n = simd_cross(dPdu, dPdv)
                    if simd_length_squared(n) < 1e-10 {
                        n = SIMD3<Float>(0, 0, v > 0.5 ? 1.0 : -1.0)
                    } else {
                        n = simd_normalize(n)
                    }

                    vertices.append(SkinnedMeshVertex(
                        position: p,
                        normal: n,
                        uv: SIMD2<Float>(u, v),
                        boneIndex: bone.rawValue,
                        secondaryBone: secBone,
                        secondaryWeight: secW,
                        materialRegion: materialAt(u, v)
                    ))
                }
            }

            let ringStride = UInt32(slices + 1)
            for r in 0..<UInt32(rings) {
                for s in 0..<UInt32(slices) {
                    let i0 = baseVertex + r * ringStride + s
                    let i1 = i0 + 1
                    let i2 = i0 + ringStride
                    let i3 = i2 + 1
                    indices.append(contentsOf: [i0, i1, i2, i1, i3, i2])
                }
            }
        }

        /// Lofts a contoured anatomical limb/torso segment along local Z in [0..1] with smooth dome caps
        /// and optional center-offset sculpting (e.g. pectorals forward, calf gastrocnemius backward).
        func addAnatomicalSegment(
            bone: AthleteBoneIndex,
            materialAtZ: (Float) -> UInt32,
            profileRadiusAtZ: (Float, Float) -> Float,
            centerOffsetAtZ: ((Float) -> SIMD2<Float>)? = nil,
            startDome: Float = 0.14,
            endDome: Float = 0.14,
            ringCount: Int? = nil,
            endDomeMaterial: UInt32? = nil
        ) {
            struct Ring {
                var profileZ: Float
                var z: Float
                var radiusScale: Float
                var isEndDome: Bool
            }
            let baseVertex = UInt32(vertices.count)
            let slices = radialSlices
            let rings = ringCount ?? axialRings
            let domeRings = max(1, rings / 2)

            var ringList: [Ring] = []
            for k in stride(from: domeRings, through: 1, by: -1) {
                let phi = Float(k) / Float(domeRings) * (.pi / 2)
                ringList.append(Ring(profileZ: 0, z: -startDome * sin(phi), radiusScale: cos(phi), isEndDome: false))
            }
            for r in 0...rings {
                let z = Float(r) / Float(rings)
                ringList.append(Ring(profileZ: z, z: z, radiusScale: 1, isEndDome: false))
            }
            for k in 1...domeRings {
                let phi = Float(k) / Float(domeRings) * (.pi / 2)
                ringList.append(Ring(profileZ: 1, z: 1 + endDome * sin(phi), radiusScale: cos(phi), isEndDome: true))
            }

            // Precompute positions so normals come from true neighboring surface tangents
            let cols = slices + 1
            var gridPos = [SIMD3<Float>](repeating: .zero, count: ringList.count * cols)
            for (rIdx, ring) in ringList.enumerated() {
                let off = centerOffsetAtZ?(ring.profileZ) ?? .zero
                for s in 0...slices {
                    let u = Float(s) / Float(slices)
                    let theta = u * 2.0 * .pi
                    let rad = profileRadiusAtZ(ring.profileZ, theta) * max(0, ring.radiusScale)
                    gridPos[rIdx * cols + s] = SIMD3<Float>(off.x + cos(theta) * rad, off.y + sin(theta) * rad, ring.z)
                }
            }

            for (rIdx, ring) in ringList.enumerated() {
                let mat = (ring.isEndDome ? endDomeMaterial : nil) ?? materialAtZ(ring.profileZ)
                let rPrev = max(0, rIdx - 1)
                let rNext = min(ringList.count - 1, rIdx + 1)
                for s in 0...slices {
                    let u = Float(s) / Float(slices)
                    let sPrev = (s == 0) ? (slices - 1) : (s - 1)
                    let sNext = (s == slices) ? 1 : (s + 1)
                    let p = gridPos[rIdx * cols + s]
                    let dU = gridPos[rIdx * cols + sNext] - gridPos[rIdx * cols + sPrev]
                    let dV = gridPos[rNext * cols + s] - gridPos[rPrev * cols + s]
                    var n = simd_cross(dU, dV)
                    if simd_length_squared(n) < 1e-10 {
                        n = SIMD3<Float>(0, 0, ring.isEndDome ? 1.0 : -1.0)
                    } else {
                        n = simd_normalize(n)
                    }
                    vertices.append(SkinnedMeshVertex(
                        position: p,
                        normal: n,
                        uv: SIMD2<Float>(u, ring.profileZ),
                        boneIndex: bone.rawValue,
                        materialRegion: mat
                    ))
                }
            }

            let ringStride = UInt32(cols)
            for r in 0..<UInt32(ringList.count - 1) {
                for s in 0..<UInt32(slices) {
                    let i0 = baseVertex + r * ringStride + s
                    let i1 = i0 + 1
                    let i2 = i0 + ringStride
                    let i3 = i2 + 1
                    indices.append(contentsOf: [i0, i1, i2, i1, i3, i2])
                }
            }
        }

        // 1. Pelvis / Shorts Hip Block
        addAnatomicalSegment(
            bone: .pelvis,
            materialAtZ: { _ in 3 }, // MAT_SHORTS
            profileRadiusAtZ: { z, theta in
                let gluteBack: Float = (z < 0.65) ? max(0, -cos(theta)) * 0.14 * sin((z / 0.65) * .pi) : 0.0
                return 0.94 + 0.08 * sin(z * .pi) + gluteBack
            },
            startDome: 0.24,
            endDome: 0.12
        )

        // 2. Athletic Torso: tapered waist, sculpted pectorals, natural sloping shoulders into crew collar
        addAnatomicalSegment(
            bone: .chest,
            materialAtZ: { z in z > 0.93 ? 2 : 1 }, // Crisp crew-neck collar trim + jersey body
            profileRadiusAtZ: { z, theta in
                let cosT = cos(theta)
                let sinT = sin(theta)
                // Waist-to-ribcage V-taper, keeping full athletic chest up to z = 0.84, then gentle trapezius slope to collar
                let baseWidth: Float
                if z < 0.84 {
                    baseWidth = 0.78 + 0.25 * (z / 0.84)
                } else {
                    let shoulderT = (z - 0.84) / 0.16
                    let trapeziusDrop = shoulderT * shoulderT * (3.0 - 2.0 * shoulderT)
                    baseWidth = MathUtil.lerp(1.03, 0.46, t: trapeziusDrop)
                }
                let pecSwell = max(0, cosT) * 0.10 * sin(MathUtil.clamp((z - 0.36) / 0.50, 0, 1) * .pi)
                let shoulderBreadth = (sinT * sinT) * 0.07 * sin(MathUtil.clamp((z - 0.45) / 0.45, 0, 1) * .pi)
                return baseWidth + pecSwell + shoulderBreadth
            },
            centerOffsetAtZ: { z in
                // Slight natural athletic chest forward posture
                let fwdShift = 0.05 * sin(z * .pi)
                return SIMD2<Float>(fwdShift, 0)
            },
            startDome: 0.10,
            endDome: 0.06,
            ringCount: axialRings + 2,
            endDomeMaterial: 1
        )

        // 3. Athletic Neck (thick trapezius base tapering gently toward jaw, tucked cleanly into collar & skull)
        addAnatomicalSegment(
            bone: .neck,
            materialAtZ: { _ in 0 },
            profileRadiusAtZ: { z, theta in
                let trapFlare = (1.0 - z) * (1.0 - z) * (0.28 + 0.14 * abs(sin(theta)))
                return 0.96 + trapFlare
            },
            startDome: 0.12,
            endDome: 0.14,
            ringCount: max(3, axialRings - 1)
        )

        // 4. Sculpted 3D Anatomical Head (Exact chin-to-crown z in [0..1] = H/7.5, ZERO beehive overshoot!)
        // Shared surface evaluator so the 3D hair cap sits seamlessly over the cranium.
        func sculptedHeadPoint(u: Float, v: Float) -> SIMD3<Float> {
            let theta = u * 2.0 * .pi
            let cosT = cos(theta) // +1 = nose/face forward, -1 = occiput back of skull
            let sinT = sin(theta) // +/-1 = left/right ears
            let absSinT = abs(sinT)

            // Spherical polar mapping: v = 0 -> chin/jaw bottom pole, v = 1 -> crown apex
            let phi = v * .pi
            let sinPhi = sin(phi)

            // Cranial dome (v >= 0.46) is broad and spherical; lower face (v < 0.46) tapers cleanly into jaw & chin
            let craniumBlend = MathUtil.clamp((v - 0.36) / 0.28, 0, 1)
            let smoothCranium = craniumBlend * craniumBlend * (3.0 - 2.0 * craniumBlend)

            // Cranium sits slightly back (-X); chin & lower face sit slightly forward (+X)
            let occiputShift: Float = -0.14 * sin(MathUtil.clamp((v - 0.30) / 0.65, 0, 1) * .pi)
            let chinForwardShift: Float = 0.18 * (1.0 - smoothCranium) * sin(MathUtil.clamp(v / 0.44, 0, 1) * .pi)
            let centerX = occiputShift + chinForwardShift

            // Width (Y) and depth (X) envelope: fuller rounded skull top, strong athletic mandible/jawline below
            let topRoundBoost: Float = 1.0 + 0.12 * sin(MathUtil.clamp((v - 0.48) / 0.52, 0, 1) * .pi)
            let jawTaperY: Float = MathUtil.lerp(0.78, 1.02, t: smoothCranium)
            let jawAngleShelf: Float = (v > 0.12 && v < 0.38) ? (0.10 * sin(((v - 0.12) / 0.26) * .pi) * absSinT) : 0.0
            let frontFaceFlatten: Float = (cosT > 0 && v > 0.15 && v < 0.72) ? (1.0 - 0.05 * cosT * cosT) : 1.0

            var rx = sinPhi * topRoundBoost * frontFaceFlatten * MathUtil.lerp(0.92, 1.02, t: smoothCranium)
            var ry = sinPhi * topRoundBoost * jawTaperY + jawAngleShelf

            if includeDetail {
                @inline(__always) func gauss(_ x: Float, _ center: Float, _ width: Float) -> Float {
                    let d = (x - center) / width
                    return exp(-(d * d))
                }
                let az = abs(atan2(sinT, cosT))
                let cosPos = max(0, cosT)

                // Brow ridge (supraorbital arch at v ~ 0.575)
                let browV = gauss(v, 0.575, 0.055)
                let browA = cosPos * cosPos * cosPos
                rx += 0.065 * browV * browA

                // Eye sockets (orbital recesses at v ~ 0.50, |theta| ~ 0.38 rad)
                let eyeSocket = gauss(v, 0.50, 0.052) * gauss(az, 0.38, 0.20)
                rx -= 0.075 * eyeSocket

                // Cheekbones (zygomatic arches at v ~ 0.40, |theta| ~ 0.68 rad)
                let cheek = gauss(v, 0.40, 0.075) * gauss(az, 0.68, 0.32)
                rx += 0.045 * cheek
                ry += 0.055 * cheek

                // Sculpted 3D Nose (bridge from v=0.52 down to tip at v=0.362, dropping cleanly to philtrum at v=0.315)
                let noseBridge = gauss(v, 0.415, 0.088) * MathUtil.clamp((v - 0.315) / 0.045, 0, 1)
                let noseTip = gauss(v, 0.362, 0.032)
                let c2 = cosPos * cosPos
                let c4 = c2 * c2
                let c10 = c4 * c4 * c2
                rx += c10 * (0.14 * noseBridge + 0.11 * noseTip)

                // Lips cushion (v ~ 0.228) & chin boss (v ~ 0.095)
                let lipsBump = gauss(v, 0.228, 0.032) * (c4 * c4)
                let chinBoss = gauss(v, 0.095, 0.048) * c4
                rx += 0.055 * lipsBump + 0.070 * chinBoss

                // Sculpted 3D Ears at +/-Y (v in [0.35, 0.55])
                let ear = gauss(v, 0.455, 0.072) * gauss(az, 1.56, 0.16)
                ry += 0.145 * ear
            }

            // True vertical height strictly inside [0.0, 1.0]: cosine sphere mapping rounded cleanly at crown & chin
            let z = 0.5 - 0.5 * cos(phi)
            return SIMD3<Float>(centerX + cosT * rx, sinT * ry, z)
        }

        addParametricSurface(
            bone: .head,
            slices: headSlices,
            rings: headRings,
            materialAt: { _, _ in 8 }, // MAT_HEAD
            positionAt: { u, v in sculptedHeadPoint(u: u, v: v) }
        )

        // 4B. Real 3D Volumetric Hair Cap Geometry (bound to .hairCrown, MAT_HAIR = 6; per-style sculpted in vertex shader!)
        // Exact same radial slice count as the head so hair chords never poke inside the scalp at any LOD.
        let hairSlices = headSlices
        let hairRings = max(4, headRings / 2)
        addParametricSurface(
            bone: .hairCrown,
            slices: hairSlices,
            rings: hairRings,
            materialAt: { _, _ in 6 }, // MAT_HAIR
            positionAt: { u, vCap in
                let fu = u > 0.5 ? u - 1.0 : u
                let a = abs(fu) // 0 = forehead, 0.25 = ear/temple, 0.5 = back nape
                let toSide = MathUtil.clamp((a - 0.06) / 0.14, 0, 1)
                let sSide = toSide * toSide * (3.0 - 2.0 * toSide)
                let toBack = MathUtil.clamp((a - 0.26) / 0.18, 0, 1)
                let sBack = toBack * toBack * (3.0 - 2.0 * toBack)
                let hairlineV = MathUtil.lerp(MathUtil.lerp(0.65, 0.54, t: sSide), 0.26, t: sBack)
                let headV = MathUtil.lerp(hairlineV, 1.0, t: vCap)
                let basePt = sculptedHeadPoint(u: u, v: headV)
                // Tuck rim slightly inside skull at vCap == 0 so hairline never floats, then lift cleanly above scalp!
                let outRaw = SIMD3<Float>(basePt.x + 0.06, basePt.y, basePt.z - 0.52 + 1e-5)
                let outDir = simd_normalize(outRaw)
                let isoOut = SIMD3<Float>(outDir.x, outDir.y, outDir.z * 0.42)
                let rimTaper = MathUtil.clamp(vCap / 0.18, 0, 1)
                let thickness = MathUtil.lerp(-0.020, 0.055, t: rimTaper)
                return basePt + isoOut * thickness
            }
        )

        // 5. Left & Right Muscular Arms (Deltoid shoulder cap + short jersey sleeve + bicep/tricep + forearm + sculpted hand)
        for (uArm, fArm, hand) in [
            (AthleteBoneIndex.upperArmL, AthleteBoneIndex.forearmL, AthleteBoneIndex.handL),
            (AthleteBoneIndex.upperArmR, AthleteBoneIndex.forearmR, AthleteBoneIndex.handR)
        ] {
            addAnatomicalSegment(
                bone: uArm,
                materialAtZ: { z in z < 0.54 ? 1 : (z < 0.60 ? 2 : 0) }, // Short-sleeve jersey + cuff + athletic bicep
                profileRadiusAtZ: { z, theta in
                    // Smooth natural deltoid curve (no shoulder-pad bulge), relaxed jersey sleeve, athletic bicep to elbow
                    let dSh = (z - 0.12) / 0.22
                    let deltoidCap = 0.08 * exp(-(dSh * dSh))
                    let sleeveLooseness: Float = z < 0.58 ? 0.07 : 0.0
                    let bicepFullness = 0.08 * sin(MathUtil.clamp((z - 0.40) / 0.48, 0, 1) * .pi) * (0.6 + 0.4 * abs(cos(theta)))
                    return (0.98 - 0.18 * z) + deltoidCap + sleeveLooseness + bicepFullness
                },
                startDome: 0.15, // Natural shoulder slope seamlessly meeting torso
                endDome: 0.15
            )
            addAnatomicalSegment(
                bone: fArm,
                materialAtZ: { _ in 0 },
                profileRadiusAtZ: { z, theta in
                    // Muscular brachioradialis upper-forearm bulge tapering smoothly to an athletic wrist
                    let dArm = (z - 0.24) / 0.22
                    let muscleBelly = 0.18 * exp(-(dArm * dArm)) * (0.7 + 0.3 * abs(cos(theta)))
                    return (0.94 - 0.30 * z) + muscleBelly
                },
                startDome: 0.16,
                endDome: 0.10
            )
            // Sculpted Palm + Thumb + Slightly Cupped Fingers (elliptical palm cross-section, NOT a tube!)
            addAnatomicalSegment(
                bone: hand,
                materialAtZ: { _ in 0 },
                profileRadiusAtZ: { z, theta in
                    // Wider across knuckles (z ~ 0.45), thumb bulge on front (+X), tapered fingertips (z ~ 0.95)
                    let palmWidth = 0.82 + 0.26 * sin(MathUtil.clamp(z / 0.85, 0, 1) * .pi)
                    let thumbBump = (z > 0.12 && z < 0.58) ? max(0, cos(theta)) * 0.28 * sin(((z - 0.12) / 0.46) * .pi) : 0.0
                    let fingerTaper: Float = z > 0.65 ? (1.0 - 0.35 * ((z - 0.65) / 0.35)) : 1.0
                    return (palmWidth + thumbBump) * fingerTaper
                },
                startDome: 0.18,
                endDome: 0.24,
                ringCount: max(3, axialRings - 1)
            )
        }

        // 6. Left & Right Athletic Legs (Shorts + Quadriceps/Hamstring + Knee + Sculpted Calf Sock + Contoured Boot)
        for (thigh, shin, foot) in [
            (AthleteBoneIndex.thighL, AthleteBoneIndex.shinL, AthleteBoneIndex.footL),
            (AthleteBoneIndex.thighR, AthleteBoneIndex.shinR, AthleteBoneIndex.footR)
        ] {
            addAnatomicalSegment(
                bone: thigh,
                materialAtZ: { z in z < 0.56 ? 3 : 0 }, // MAT_SHORTS upper thigh -> MAT_SKIN quad/knee
                profileRadiusAtZ: { z, theta in
                    let shortsFlare: Float = z < 0.56 ? 0.15 : 0.0
                    let quadCurve = 0.10 * max(0, cos(theta)) * sin(z * .pi)
                    return (1.04 - 0.28 * z) + shortsFlare + quadCurve
                },
                startDome: 0.20,
                endDome: 0.14
            )
            addAnatomicalSegment(
                bone: shin,
                materialAtZ: { z in z < 0.18 ? 0 : (z < 0.24 ? 2 : 4) }, // Knee skin -> sock turnover -> MAT_SOCKS
                profileRadiusAtZ: { z, theta in
                    let calfSwell = sin(MathUtil.clamp((z - 0.08) / 0.65, 0, 1) * .pi) * (0.16 + 0.12 * max(0, -cos(theta)))
                    return 0.88 + calfSwell - 0.28 * z
                },
                centerOffsetAtZ: { z in
                    // Gastrocnemius belly sits anatomically behind the shin axis (-X)
                    let backCalf = -0.10 * sin(MathUtil.clamp((z - 0.12) / 0.55, 0, 1) * .pi)
                    return SIMD2<Float>(backCalf, 0)
                },
                startDome: 0.14,
                endDome: 0.10
            )
            addAnatomicalSegment(
                bone: foot,
                materialAtZ: { _ in 5 }, // MAT_BOOTS
                profileRadiusAtZ: { z, theta in
                    let vampTaper = 1.00 - 0.24 * z
                    let soleFlat: Float = cos(theta) < 0 ? 0.68 : 1.04 // Flat studded sole (-X in boot bone frame = down!)
                    return vampTaper * soleFlat
                },
                startDome: 0.24,
                endDome: 0.28,
                ringCount: max(3, axialRings - 1)
            )
        }

        let vBuf = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SkinnedMeshVertex>.stride, options: .storageModeShared)!
        let iBuf = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)!
        return GPUMeshBuffer(vertexBuffer: vBuf, indexBuffer: iBuf, indexCount: indices.count)
    }
}

// MARK: - Stadium Bowl, Pitch, Goalposts, Deformable Goal Net, Ball & Crowd Builder

public struct StadiumSceneMeshes {
    public let pitchMesh: GPUMeshBuffer
    public let stadiumArchitectureMesh: GPUMeshBuffer
    public let goalFramesMesh: GPUMeshBuffer
    public let unitGoalNetMesh: GPUMeshBuffer
    public let ballMesh: GPUMeshBuffer
    public let spectatorUnitMesh: GPUMeshBuffer
    public let crowdInstanceBuffer: MTLBuffer
    public let totalCrowdInstances: Int
    public let markerCubeMesh: GPUMeshBuffer
}

public enum VeloraStadiumMeshBuilder {
    public static func buildSceneMeshes(
        device: MTLDevice,
        pitch: PitchDimensions,
        homeColor: RGBColor,
        awayColor: RGBColor
    ) -> StadiumSceneMeshes {
        let pitchMesh = buildPitchQuad(device: device, pitch: pitch)
        let archMesh = buildStadiumBowlAndFloodlights(device: device, pitch: pitch, homeColor: homeColor, awayColor: awayColor)
        let framesMesh = buildGoalFrames(device: device, pitch: pitch)
        let netMesh = buildSubdividedGoalNet(device: device, pitch: pitch)
        let ballMesh = buildFootballSphere(device: device, radius: BallState.radius)
        let specUnit = buildSpectatorLowPoly(device: device)
        let (crowdBuf, crowdCount) = buildCrowdInstances(device: device, pitch: pitch, homeColor: homeColor, awayColor: awayColor)
        let markerCube = buildUnitBox(device: device)

        return StadiumSceneMeshes(
            pitchMesh: pitchMesh,
            stadiumArchitectureMesh: archMesh,
            goalFramesMesh: framesMesh,
            unitGoalNetMesh: netMesh,
            ballMesh: ballMesh,
            spectatorUnitMesh: specUnit,
            crowdInstanceBuffer: crowdBuf,
            totalCrowdInstances: crowdCount,
            markerCubeMesh: markerCube
        )
    }

    private static func makeGPUBuffer(device: MTLDevice, verts: [StaticWorldVertex], inds: [UInt32]) -> GPUMeshBuffer {
        let vb = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<StaticWorldVertex>.stride, options: .storageModeShared)!
        let ib = device.makeBuffer(bytes: inds, length: inds.count * MemoryLayout<UInt32>.stride, options: .storageModeShared)!
        return GPUMeshBuffer(vertexBuffer: vb, indexBuffer: ib, indexCount: inds.count)
    }

    private static func appendBox(
        verts: inout [StaticWorldVertex],
        inds: inout [UInt32],
        minP: SIMD3<Float>,
        maxP: SIMD3<Float>,
        color: SIMD4<Float>
    ) {
        let corners: [SIMD3<Float>] = [
            SIMD3(minP.x, minP.y, minP.z), SIMD3(maxP.x, minP.y, minP.z),
            SIMD3(maxP.x, maxP.y, minP.z), SIMD3(minP.x, maxP.y, minP.z),
            SIMD3(minP.x, minP.y, maxP.z), SIMD3(maxP.x, minP.y, maxP.z),
            SIMD3(maxP.x, maxP.y, maxP.z), SIMD3(minP.x, maxP.y, maxP.z)
        ]
        let faces: [([Int], SIMD3<Float>)] = [
            ([4, 5, 6, 7], SIMD3(0, 0, 1)),
            ([1, 0, 3, 2], SIMD3(0, 0, -1)),
            ([0, 1, 5, 4], SIMD3(0, -1, 0)),
            ([2, 3, 7, 6], SIMD3(0, 1, 0)),
            ([1, 2, 6, 5], SIMD3(1, 0, 0)),
            ([3, 0, 4, 7], SIMD3(-1, 0, 0))
        ]
        for (f, n) in faces {
            let b = UInt32(verts.count)
            verts.append(StaticWorldVertex(position: corners[f[0]], normal: n, color: color, uv: SIMD2(0, 0)))
            verts.append(StaticWorldVertex(position: corners[f[1]], normal: n, color: color, uv: SIMD2(1, 0)))
            verts.append(StaticWorldVertex(position: corners[f[2]], normal: n, color: color, uv: SIMD2(1, 1)))
            verts.append(StaticWorldVertex(position: corners[f[3]], normal: n, color: color, uv: SIMD2(0, 1)))
            inds.append(contentsOf: [b, b + 1, b + 2, b, b + 2, b + 3])
        }
    }

    private static func buildPitchQuad(device: MTLDevice, pitch: PitchDimensions) -> GPUMeshBuffer {
        let hx = pitch.halfLength + 7.5
        let hy = pitch.halfWidth + 6.5
        let n = SIMD3<Float>(0, 0, 1)
        let c = SIMD4<Float>(1, 1, 1, 1)
        let verts = [
            StaticWorldVertex(position: SIMD3(-hx, -hy, 0), normal: n, color: c, uv: SIMD2(0, 0)),
            StaticWorldVertex(position: SIMD3( hx, -hy, 0), normal: n, color: c, uv: SIMD2(1, 0)),
            StaticWorldVertex(position: SIMD3( hx,  hy, 0), normal: n, color: c, uv: SIMD2(1, 1)),
            StaticWorldVertex(position: SIMD3(-hx,  hy, 0), normal: n, color: c, uv: SIMD2(0, 1))
        ]
        let inds: [UInt32] = [0, 1, 2, 0, 2, 3]
        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    private static func buildStadiumBowlAndFloodlights(
        device: MTLDevice,
        pitch: PitchDimensions,
        homeColor: RGBColor,
        awayColor: RGBColor
    ) -> GPUMeshBuffer {
        var verts: [StaticWorldVertex] = []
        var inds: [UInt32] = []

        let hx = pitch.halfLength + 7.5
        let hy = pitch.halfWidth + 6.5
        let standConcrete    = SIMD4<Float>(0.17, 0.19, 0.24, 1.0)
        let copperTrim       = SIMD4<Float>(0.784, 0.459, 0.267, 1.0)
        let darkRoof         = SIMD4<Float>(0.035, 0.052, 0.095, 1.0)
        let floodlightGlow   = SIMD4<Float>(1.000, 0.965, 0.890, 0.96) // Unlit emissive panel!
        let homeVec = SIMD3<Float>(homeColor.r, homeColor.g, homeColor.b)
        let awayVec = SIMD3<Float>(awayColor.r, awayColor.g, awayColor.b)
        // Seat rows: club colour lifted toward grey so dark kits still read against the concrete
        func seatColor(_ club: SIMD3<Float>) -> SIMD4<Float> {
            SIMD4<Float>(club * 0.75 + SIMD3<Float>(repeating: 0.12), 1.0)
        }
        // Alpha 0.50 = animated LED board (see veloraLEDBoard in the shader); rgb tints the club-colour scene
        let ledBoard = SIMD4<Float>(homeVec, 0.5)

        // Perimeter LED advertising hoardings with copper top rail
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx, hy - 0.4, 0), maxP: SIMD3(hx, hy, 1.05), color: ledBoard)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx, hy - 0.42, 1.02), maxP: SIMD3(hx, hy + 0.02, 1.12), color: copperTrim)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx, -hy, 0), maxP: SIMD3(hx, -hy + 0.4, 1.05), color: ledBoard)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(hx - 0.4, -hy, 0), maxP: SIMD3(hx, hy, 1.05), color: ledBoard)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx, -hy, 0), maxP: SIMD3(-hx + 0.4, hy, 1.05), color: ledBoard)

        // 8-tier stands on all four sides, each tier with a row of club-coloured seat backs behind the fans
        for tier in 0..<8 {
            let step = Float(tier)
            let z0 = 0.6 + step * 1.45
            let z1 = z0 + 1.48
            let d0 = step * 2.1
            let d1 = d0 + 2.15
            let seatD0 = d0 + 1.45
            let seatD1 = d0 + 1.62
            let sideSeats = seatColor(homeVec)
            let awayEndSeats = seatColor(tier % 2 == 0 ? awayVec : homeVec)
            // North & South sideline stands
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - d0, hy + 1.2 + d0, z0), maxP: SIMD3(hx + d0, hy + 1.2 + d1, z1), color: standConcrete)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - d0, -hy - 1.2 - d1, z0), maxP: SIMD3(hx + d0, -hy - 1.2 - d0, z1), color: standConcrete)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - d0, hy + 1.2 + seatD0, z1), maxP: SIMD3(hx + d0, hy + 1.2 + seatD1, z1 + 0.42), color: sideSeats)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - d0, -hy - 1.2 - seatD1, z1), maxP: SIMD3(hx + d0, -hy - 1.2 - seatD0, z1 + 0.42), color: sideSeats)
            // East & West goal-end stands (East is the away end)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(hx + 1.2 + d0, -hy - d0, z0), maxP: SIMD3(hx + 1.2 + d1, hy + d0, z1), color: standConcrete)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 1.2 - d1, -hy - d0, z0), maxP: SIMD3(-hx - 1.2 - d0, hy + d0, z1), color: standConcrete)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(hx + 1.2 + seatD0, -hy - d0, z1), maxP: SIMD3(hx + 1.2 + seatD1, hy + d0, z1 + 0.42), color: awayEndSeats)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 1.2 - seatD1, -hy - d0, z1), maxP: SIMD3(-hx - 1.2 - seatD0, hy + d0, z1 + 0.42), color: sideSeats)
        }

        // Cantilever roof canopies with burnished copper fascia and a lit strip along the leading edge
        let roofZ: Float = 15.2
        let roofLight = SIMD4<Float>(0.95, 0.92, 0.84, 0.96)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, hy + 4, roofZ), maxP: SIMD3(hx + 18, hy + 20, roofZ + 0.8), color: darkRoof)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, hy + 3.7, roofZ - 0.15), maxP: SIMD3(hx + 18, hy + 4.1, roofZ + 0.35), color: copperTrim)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, hy + 4.1, roofZ - 0.22), maxP: SIMD3(hx + 18, hy + 4.6, roofZ - 0.12), color: roofLight)
        // The main (south) stand roof sits above the broadcast camera, which rides between 17.8 and 21.7 m and moves
        // back over this stand when play is near the near touchline. At 15.2 m it hid the ball and most of the
        // screen whenever play was in the near third of the pitch.
        let southRoofZ: Float = 23.0
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, -hy - 20, southRoofZ), maxP: SIMD3(hx + 18, -hy - 4, southRoofZ + 0.8), color: darkRoof)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, -hy - 4.1, southRoofZ - 0.15), maxP: SIMD3(hx + 18, -hy - 3.7, southRoofZ + 0.35), color: copperTrim)
        appendBox(verts: &verts, inds: &inds, minP: SIMD3(-hx - 18, -hy - 4.6, southRoofZ - 0.22), maxP: SIMD3(hx + 18, -hy - 4.1, southRoofZ - 0.12), color: roofLight)

        // 4 corner floodlight masts with LED banks
        for sx: Float in [-1.0, 1.0] {
            for sy: Float in [-1.0, 1.0] {
                let mx = sx * (hx + 16.0)
                let my = sy * (hy + 15.0)
                appendBox(verts: &verts, inds: &inds, minP: SIMD3(mx - 0.7, my - 0.7, 0), maxP: SIMD3(mx + 0.7, my + 0.7, 28.0), color: standConcrete)
                appendBox(verts: &verts, inds: &inds, minP: SIMD3(mx - 3.2, my - 1.2, 25.5), maxP: SIMD3(mx + 3.2, my + 1.2, 29.5), color: floodlightGlow)
            }
        }

        // Team dugouts on the south touchline: smoked-glass shells, copper roof edge, lit bench strip
        let dugoutGlass = SIMD4<Float>(0.08, 0.11, 0.16, 1.0)
        let benchLight = SIMD4<Float>(0.55, 0.75, 0.95, 0.96)
        for sx: Float in [-1.0, 1.0] {
            let x0 = sx > 0 ? Float(5.5) : Float(-13.5)
            let y0 = -pitch.halfWidth - 5.6
            let y1 = -pitch.halfWidth - 3.9
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(x0, y0, 0), maxP: SIMD3(x0 + 8.0, y1, 1.9), color: dugoutGlass)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(x0 - 0.1, y0 - 0.1, 1.9), maxP: SIMD3(x0 + 8.1, y1 + 0.15, 2.02), color: copperTrim)
            appendBox(verts: &verts, inds: &inds, minP: SIMD3(x0 + 0.2, y1 + 0.01, 0.55), maxP: SIMD3(x0 + 7.8, y1 + 0.05, 0.62), color: benchLight)
        }

        // Corner flags (visual only)
        let flagPole = SIMD4<Float>(0.92, 0.92, 0.90, 1.0)
        for sx: Float in [-1.0, 1.0] {
            for sy: Float in [-1.0, 1.0] {
                let cx = sx * pitch.halfLength
                let cy = sy * pitch.halfWidth
                appendBox(verts: &verts, inds: &inds, minP: SIMD3(cx - 0.02, cy - 0.02, 0), maxP: SIMD3(cx + 0.02, cy + 0.02, 1.5), color: flagPole)
                appendBox(verts: &verts, inds: &inds, minP: SIMD3(cx - 0.01, cy, 1.22), maxP: SIMD3(cx + 0.01, cy - sy * 0.36, 1.48), color: copperTrim)
            }
        }

        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    private static func buildGoalFrames(device: MTLDevice, pitch: PitchDimensions) -> GPUMeshBuffer {
        var verts: [StaticWorldVertex] = []
        var inds: [UInt32] = []
        let whiteFrame = SIMD4<Float>(0.97, 0.97, 0.98, 1.0)

        func addCylinder(a: SIMD3<Float>, b: SIMD3<Float>, r: Float) {
            let slices = 12
            let axis = b - a
            let len = simd_length(axis)
            let zDir = axis / max(1e-4, len)
            var xDir = SIMD3<Float>(1, 0, 0) - zDir * zDir.x
            if simd_length_squared(xDir) < 1e-4 { xDir = SIMD3<Float>(0, 1, 0) - zDir * zDir.y }
            xDir = simd_normalize(xDir)
            let yDir = simd_cross(zDir, xDir)

            let base = UInt32(verts.count)
            for ring in 0...1 {
                let pCenter = (ring == 0) ? a : b
                for s in 0...slices {
                    let th = (Float(s) / Float(slices)) * 2.0 * .pi
                    let n = xDir * cos(th) + yDir * sin(th)
                    verts.append(StaticWorldVertex(position: pCenter + n * r, normal: n, color: whiteFrame))
                }
            }
            let st = UInt32(slices + 1)
            for s in 0..<UInt32(slices) {
                let i0 = base + s, i1 = i0 + 1, i2 = i0 + st, i3 = i2 + 1
                inds.append(contentsOf: [i0, i1, i2, i1, i3, i2])
            }
        }

        for cap in pitch.goalFrameCapsules {
            addCylinder(a: SIMD3(cap.a.x, cap.a.y, cap.a.z), b: SIMD3(cap.b.x, cap.b.y, cap.b.z), r: cap.radius)
        }
        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    /// Builds a subdivided unit goal net centered at X = 0 (goal line), extending +X to `goalDepth` (mirrored for -X goal via model matrix!)
    private static func buildSubdividedGoalNet(device: MTLDevice, pitch: PitchDimensions) -> GPUMeshBuffer {
        var verts: [StaticWorldVertex] = []
        var inds: [UInt32] = []
        let hw = pitch.goalHalfInnerWidth
        let hh = pitch.goalInnerHeight
        let depth = pitch.goalDepth

        // Back net subdivided 16x10 with color.a = 1.0 (triggers NetPatchSimulator deformation in shader!)
        let cols = 16, rows = 10
        let base = UInt32(verts.count)
        for r in 0...rows {
            let v = Float(r) / Float(rows)
            for c in 0...cols {
                let u = Float(c) / Float(cols)
                let y = -hw + u * (2.0 * hw)
                let z = v * hh
                verts.append(StaticWorldVertex(
                    position: SIMD3(depth, y, z),
                    normal: SIMD3(-1, 0, 0),
                    color: SIMD4(1, 1, 1, 1.0), // alpha 1.0 = deformable back net!
                    uv: SIMD2(u, v)
                ))
            }
        }
        let st = UInt32(cols + 1)
        for r in 0..<UInt32(rows) {
            for c in 0..<UInt32(cols) {
                let i0 = base + r * st + c, i1 = i0 + 1, i2 = i0 + st, i3 = i2 + 1
                inds.append(contentsOf: [i0, i1, i2, i1, i3, i2])
            }
        }

        // Left, Right & Roof net panels (color.a = 0.25 -> static perimeter anchor)
        let staticFlag = SIMD4<Float>(1, 1, 1, 0.25)
        for sy: Float in [-1.0, 1.0] {
            let b = UInt32(verts.count)
            let y = sy * hw
            verts.append(StaticWorldVertex(position: SIMD3(0, y, 0), normal: SIMD3(0, -sy, 0), color: staticFlag, uv: SIMD2(0, 0)))
            verts.append(StaticWorldVertex(position: SIMD3(depth, y, 0), normal: SIMD3(0, -sy, 0), color: staticFlag, uv: SIMD2(0.3, 0)))
            verts.append(StaticWorldVertex(position: SIMD3(depth, y, hh), normal: SIMD3(0, -sy, 0), color: staticFlag, uv: SIMD2(0.3, 1)))
            verts.append(StaticWorldVertex(position: SIMD3(0, y, hh), normal: SIMD3(0, -sy, 0), color: staticFlag, uv: SIMD2(0, 1)))
            inds.append(contentsOf: [b, b + 1, b + 2, b, b + 2, b + 3])
        }
        let rb = UInt32(verts.count)
        verts.append(StaticWorldVertex(position: SIMD3(0, -hw, hh), normal: SIMD3(0, 0, -1), color: staticFlag, uv: SIMD2(0, 0)))
        verts.append(StaticWorldVertex(position: SIMD3(0,  hw, hh), normal: SIMD3(0, 0, -1), color: staticFlag, uv: SIMD2(1, 0)))
        verts.append(StaticWorldVertex(position: SIMD3(depth, hw, hh), normal: SIMD3(0, 0, -1), color: staticFlag, uv: SIMD2(1, 0.3)))
        verts.append(StaticWorldVertex(position: SIMD3(depth, -hw, hh), normal: SIMD3(0, 0, -1), color: staticFlag, uv: SIMD2(0, 0.3)))
        inds.append(contentsOf: [rb, rb + 1, rb + 2, rb, rb + 2, rb + 3])

        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    private static func buildFootballSphere(device: MTLDevice, radius: Float) -> GPUMeshBuffer {
        var verts: [StaticWorldVertex] = []
        var inds: [UInt32] = []
        let stacks = 14, slices = 22
        let ivoryPanel = SIMD4<Float>(0.96, 0.95, 0.92, 1.0)
        let copperNavyAccent = SIMD4<Float>(0.10, 0.16, 0.28, 1.0)

        for st in 0...stacks {
            let phi = (Float(st) / Float(stacks)) * .pi
            for sl in 0...slices {
                let theta = (Float(sl) / Float(slices)) * 2.0 * .pi
                let n = SIMD3<Float>(sin(phi) * cos(theta), sin(phi) * sin(theta), cos(phi))
                // Geometric modern match-ball panel graphic so ball spin is visibly readable in flight!
                let panelPattern = sin(n.x * 5.2) * sin(n.y * 5.2) + sin(n.z * 5.2)
                let col = (abs(panelPattern) > 0.58) ? copperNavyAccent : ivoryPanel
                verts.append(StaticWorldVertex(position: n * radius, normal: n, color: col, uv: SIMD2(Float(sl) / Float(slices), Float(st) / Float(stacks))))
            }
        }
        let rowStride = UInt32(slices + 1)
        for st in 0..<UInt32(stacks) {
            for sl in 0..<UInt32(slices) {
                let i0 = st * rowStride + sl, i1 = i0 + 1, i2 = i0 + rowStride, i3 = i2 + 1
                inds.append(contentsOf: [i0, i2, i1, i1, i2, i3])
            }
        }
        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    /// Seated supporter (local -Y faces the pitch). Each box is tagged with its part in uv.x for the crowd shader:
    /// 0 torso, 1 head, 2 hair, 3 left arm, 4 right arm, 5 scarf, 6 legs. Bottom faces are skipped except on arms.
    private static func buildSpectatorLowPoly(device: MTLDevice) -> GPUMeshBuffer {
        var verts: [StaticWorldVertex] = []
        var inds: [UInt32] = []
        func part(_ tag: Float, _ minP: SIMD3<Float>, _ maxP: SIMD3<Float>) {
            let start = verts.count
            appendBox(verts: &verts, inds: &inds, minP: minP, maxP: maxP, color: SIMD4(1, 1, 1, 1))
            for i in start..<verts.count {
                verts[i].uv = SIMD2<Float>(tag, 0)
            }
            // appendBox emits the bottom (-Z) face second: drop its 6 indices, except on arms, whose hand end
            // points up when the fan waves
            if tag != 3 && tag != 4 {
                let bottomFaceFirstIndex = inds.count - 30
                inds.removeSubrange(bottomFaceFirstIndex..<(bottomFaceFirstIndex + 6))
            }
        }
        part(0, SIMD3(-0.22, -0.13, 0.0), SIMD3(0.22, 0.13, 0.52))     // torso + shoulders
        part(1, SIMD3(-0.10, -0.11, 0.55), SIMD3(0.10, 0.09, 0.79))    // head
        part(2, SIMD3(-0.106, -0.07, 0.72), SIMD3(0.106, 0.10, 0.815)) // hair / cap
        part(3, SIMD3(-0.31, -0.06, 0.18), SIMD3(-0.22, 0.06, 0.52))   // left arm (pivots at the shoulder)
        part(4, SIMD3(0.22, -0.06, 0.18), SIMD3(0.31, 0.06, 0.52))     // right arm
        part(5, SIMD3(-0.34, -0.025, 0.50), SIMD3(0.34, 0.025, 0.60))  // scarf (only scarf holders show it)
        part(6, SIMD3(-0.19, -0.44, 0.0), SIMD3(0.19, -0.12, 0.15))    // thighs
        return makeGPUBuffer(device: device, verts: verts, inds: inds)
    }

    private static func buildCrowdInstances(
        device: MTLDevice,
        pitch: PitchDimensions,
        homeColor: RGBColor,
        awayColor: RGBColor
    ) -> (MTLBuffer, Int) {
        var instances: [CrowdInstanceGPU] = []
        instances.reserveCapacity(6400)
        var rng = DeterministicRNG(seed: 0x2026CAFE)

        let hx = pitch.halfLength + 7.5
        let hy = pitch.halfWidth + 6.5
        let homeVec = SIMD3<Float>(homeColor.r, homeColor.g, homeColor.b)
        let awayVec = SIMD3<Float>(awayColor.r, awayColor.g, awayColor.b)
        let neutralNavy = SIMD3<Float>(0.12, 0.16, 0.24)

        for tier in 0..<8 {
            let step = Float(tier)
            let z = 2.02 + step * 1.45
            let d = step * 2.1 + 0.95

            // North & South stands
            for x in stride(from: -hx - d + 1.0, through: hx + d - 1.0, by: 0.85) {
                for sy: Float in [-1.0, 1.0] {
                    if rng.nextFloat() < 0.88 {
                        let y = sy * (hy + 1.2 + d)
                        let isAwaySection = (x > hx * 0.45 && sy < 0)
                        let baseCol = isAwaySection ? awayVec : (rng.nextFloat() < 0.72 ? homeVec : neutralNavy)
                        let shade = rng.nextFloat(in: 0.78...1.12)
                        instances.append(CrowdInstanceGPU(
                            positionAndPhase: SIMD4<Float>(x, y, z, rng.nextFloat(in: 0...(2 * .pi))),
                            clubColorAndScale: SIMD4<Float>(baseCol * shade, rng.nextFloat(in: 0.90...1.08))
                        ))
                    }
                }
            }
            // East & West goal-end stands
            for y in stride(from: -hy - d + 1.5, through: hy + d - 1.5, by: 0.9) {
                for sx: Float in [-1.0, 1.0] {
                    if rng.nextFloat() < 0.86 {
                        let x = sx * (hx + 1.2 + d)
                        let baseCol = (sx > 0 && rng.nextFloat() < 0.55) ? awayVec : (rng.nextFloat() < 0.78 ? homeVec : neutralNavy)
                        let shade = rng.nextFloat(in: 0.78...1.12)
                        instances.append(CrowdInstanceGPU(
                            positionAndPhase: SIMD4<Float>(x, y, z, rng.nextFloat(in: 0...(2 * .pi))),
                            clubColorAndScale: SIMD4<Float>(baseCol * shade, rng.nextFloat(in: 0.90...1.08))
                        ))
                    }
                }
            }
        }

        let buf = device.makeBuffer(bytes: instances, length: max(16, instances.count * MemoryLayout<CrowdInstanceGPU>.stride), options: .storageModeShared)!
        return (buf, instances.count)
    }

    private static func buildUnitBox(device: MTLDevice) -> GPUMeshBuffer {
        var v: [StaticWorldVertex] = []
        var i: [UInt32] = []
        appendBox(verts: &v, inds: &i, minP: SIMD3(-0.5, -0.5, -0.5), maxP: SIMD3(0.5, 0.5, 0.5), color: SIMD4(0.95, 0.55, 0.25, 0.85))
        return makeGPUBuffer(device: device, verts: v, inds: i)
    }
}

// MARK: - Custom Split-V Monogram & 8 Original Club Crest Vector Renderer

public enum VeloraBadgeRenderer {
    public static func uiColor(_ hex: String, alpha: CGFloat = 1.0) -> UIColor {
        let rgb = RGBColor(hex: hex)
        return UIColor(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: alpha)
    }

    /// Renders Velora's custom Split-V Monogram (Warm Ivory left razor stroke + Burnished Copper motion-split right blade)
    public static func renderSplitVMonogram(size: CGSize = CGSize(width: 120, height: 120)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let w = size.width, h = size.height
            let ivory = uiColor("#F4EFE6")
            let copper = uiColor("#C87544")

            // Left stroke: crisp architectural Warm Ivory diagonal
            let leftWing = UIBezierPath()
            leftWing.move(to: CGPoint(x: w * 0.14, y: h * 0.18))
            leftWing.addLine(to: CGPoint(x: w * 0.30, y: h * 0.18))
            leftWing.addLine(to: CGPoint(x: w * 0.52, y: h * 0.82))
            leftWing.addLine(to: CGPoint(x: w * 0.38, y: h * 0.82))
            leftWing.close()
            ivory.setFill()
            leftWing.fill()

            // Right motion-split blade: twin Burnished Copper dynamic chevrons
            let rightMain = UIBezierPath()
            rightMain.move(to: CGPoint(x: w * 0.68, y: h * 0.18))
            rightMain.addLine(to: CGPoint(x: w * 0.85, y: h * 0.18))
            rightMain.addLine(to: CGPoint(x: w * 0.59, y: h * 0.82))
            rightMain.addLine(to: CGPoint(x: w * 0.49, y: h * 0.68))
            rightMain.close()
            copper.setFill()
            rightMain.fill()

            let rightAccent = UIBezierPath()
            rightAccent.move(to: CGPoint(x: w * 0.56, y: h * 0.18))
            rightAccent.addLine(to: CGPoint(x: w * 0.64, y: h * 0.18))
            rightAccent.addLine(to: CGPoint(x: w * 0.48, y: h * 0.56))
            rightAccent.addLine(to: CGPoint(x: w * 0.43, y: h * 0.44))
            rightAccent.close()
            uiColor("#E59663").setFill()
            rightAccent.fill()
        }
    }

    /// Renders each of the 8 distinct club badges from pure resolution-independent vector paths!
    public static func renderClubBadge(club: ClubDefinition, size: CGSize = CGSize(width: 128, height: 128)) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let w = size.width, h = size.height
            let c1 = uiColor(club.badgePrimaryHex)
            let c2 = uiColor(club.badgeSecondaryHex)
            let c3 = uiColor(club.badgeAccentHex)

            switch club.badgeSilhouette {
            case .lighthouseCircle:
                // Port Azur: Copper lighthouse on navy circle
                let circle = UIBezierPath(ovalIn: CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.84))
                c1.setFill(); circle.fill()
                c2.setStroke(); circle.lineWidth = w * 0.045; circle.stroke()
                // Lighthouse tower + lantern beams
                let tower = UIBezierPath()
                tower.move(to: CGPoint(x: w * 0.41, y: h * 0.78))
                tower.addLine(to: CGPoint(x: w * 0.45, y: h * 0.34))
                tower.addLine(to: CGPoint(x: w * 0.55, y: h * 0.34))
                tower.addLine(to: CGPoint(x: w * 0.59, y: h * 0.78))
                tower.close()
                c2.setFill(); tower.fill()
                let beam = UIBezierPath()
                beam.move(to: CGPoint(x: w * 0.50, y: h * 0.28))
                beam.addLine(to: CGPoint(x: w * 0.82, y: h * 0.20))
                beam.addLine(to: CGPoint(x: w * 0.82, y: h * 0.36))
                beam.close()
                c3.withAlphaComponent(0.85).setFill(); beam.fill()

            case .duneLozenge:
                // Sirocco Vale: Ivory dune on rust lozenge
                let loz = UIBezierPath()
                loz.move(to: CGPoint(x: w * 0.50, y: h * 0.06))
                loz.addLine(to: CGPoint(x: w * 0.90, y: h * 0.50))
                loz.addLine(to: CGPoint(x: w * 0.50, y: h * 0.94))
                loz.addLine(to: CGPoint(x: w * 0.10, y: h * 0.50))
                loz.close()
                c1.setFill(); loz.fill()
                c3.setStroke(); loz.lineWidth = w * 0.04; loz.stroke()
                let dune = UIBezierPath()
                dune.move(to: CGPoint(x: w * 0.22, y: h * 0.56))
                dune.addQuadCurve(to: CGPoint(x: w * 0.78, y: h * 0.56), controlPoint: CGPoint(x: w * 0.48, y: h * 0.30))
                dune.addLine(to: CGPoint(x: w * 0.50, y: h * 0.86))
                dune.close()
                c2.setFill(); dune.fill()

            case .cedarOpenArch:
                // Atlas Bloom: Violet cedar in open arch
                let arch = UIBezierPath(roundedRect: CGRect(x: w * 0.16, y: h * 0.10, width: w * 0.68, height: h * 0.80), byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: w * 0.34, height: h * 0.34))
                c1.setFill(); arch.fill()
                c3.setStroke(); arch.lineWidth = w * 0.045; arch.stroke()
                // Tiered cedar crown
                for idx in 0..<3 {
                    let yTop = h * (0.24 + CGFloat(idx) * 0.13)
                    let span = w * (0.14 + CGFloat(idx) * 0.07)
                    let bough = UIBezierPath()
                    bough.move(to: CGPoint(x: w * 0.50, y: yTop))
                    bough.addLine(to: CGPoint(x: w * 0.50 + span, y: yTop + h * 0.14))
                    bough.addLine(to: CGPoint(x: w * 0.50 - span, y: yTop + h * 0.14))
                    bough.close()
                    c2.setFill(); bough.fill()
                }
                UIBezierPath(rect: CGRect(x: w * 0.47, y: h * 0.64, width: w * 0.06, height: h * 0.16)).fill()

            case .heronDoubleWave:
                // Northmere: Teal heron over two waves
                let shield = UIBezierPath(roundedRect: CGRect(x: w * 0.14, y: h * 0.10, width: w * 0.72, height: h * 0.78), cornerRadius: w * 0.18)
                c1.setFill(); shield.fill()
                c2.setStroke(); shield.lineWidth = w * 0.04; shield.stroke()
                // Stylized soaring heron wings
                let heron = UIBezierPath()
                heron.move(to: CGPoint(x: w * 0.24, y: h * 0.44))
                heron.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.36), controlPoint: CGPoint(x: w * 0.36, y: h * 0.22))
                heron.addQuadCurve(to: CGPoint(x: w * 0.76, y: h * 0.44), controlPoint: CGPoint(x: w * 0.64, y: h * 0.22))
                heron.lineWidth = w * 0.055; c2.setStroke(); heron.stroke()
                // Twin waves beneath
                for wy: CGFloat in [0.60, 0.72] {
                    let wave = UIBezierPath()
                    wave.move(to: CGPoint(x: w * 0.24, y: h * wy))
                    wave.addCurve(to: CGPoint(x: w * 0.76, y: h * wy), controlPoint1: CGPoint(x: w * 0.40, y: h * (wy - 0.08)), controlPoint2: CGPoint(x: w * 0.60, y: h * (wy + 0.08)))
                    wave.lineWidth = w * 0.045; c3.setStroke(); wave.stroke()
                }

            case .anvilHexShield:
                // Caldera Forge: Gold anvil spark inside hexagonal basalt shield
                let hex = UIBezierPath()
                for i in 0..<6 {
                    let ang = CGFloat(i) * (.pi / 3.0) - (.pi / 2.0)
                    let pt = CGPoint(x: w * 0.5 + cos(ang) * w * 0.42, y: h * 0.5 + sin(ang) * h * 0.42)
                    i == 0 ? hex.move(to: pt) : hex.addLine(to: pt)
                }
                hex.close()
                c1.setFill(); hex.fill()
                c2.setStroke(); hex.lineWidth = w * 0.045; hex.stroke()
                let anvil = UIBezierPath()
                anvil.move(to: CGPoint(x: w * 0.26, y: h * 0.42))
                anvil.addLine(to: CGPoint(x: w * 0.74, y: h * 0.42))
                anvil.addLine(to: CGPoint(x: w * 0.62, y: h * 0.56))
                anvil.addLine(to: CGPoint(x: w * 0.66, y: h * 0.70))
                anvil.addLine(to: CGPoint(x: w * 0.34, y: h * 0.70))
                anvil.addLine(to: CGPoint(x: w * 0.38, y: h * 0.56))
                anvil.close()
                c2.setFill(); anvil.fill()

            case .spireDiamond:
                // Veridian Crown: Emerald three-leaf spire on diamond escutcheon
                let dia = UIBezierPath()
                dia.move(to: CGPoint(x: w * 0.50, y: h * 0.06))
                dia.addLine(to: CGPoint(x: w * 0.86, y: h * 0.46))
                dia.addLine(to: CGPoint(x: w * 0.50, y: h * 0.94))
                dia.addLine(to: CGPoint(x: w * 0.14, y: h * 0.46))
                dia.close()
                c1.setFill(); dia.fill()
                c3.setStroke(); dia.lineWidth = w * 0.04; dia.stroke()
                for dx: CGFloat in [-0.14, 0.0, 0.14] {
                    let hPeak: CGFloat = (dx == 0) ? 0.24 : 0.36
                    let leaf = UIBezierPath(ovalIn: CGRect(x: w * (0.46 + dx), y: h * hPeak, width: w * 0.08, height: h * 0.30))
                    c2.setFill(); leaf.fill()
                }

            case .sunburstPillars:
                // Solstice Reyes: Ochre sunburst wheel framing twin pillars
                let outer = UIBezierPath(ovalIn: CGRect(x: w * 0.09, y: h * 0.09, width: w * 0.82, height: h * 0.82))
                c2.setFill(); outer.fill()
                c1.setStroke(); outer.lineWidth = w * 0.05; outer.stroke()
                let sun = UIBezierPath(ovalIn: CGRect(x: w * 0.34, y: h * 0.22, width: w * 0.32, height: h * 0.32))
                c1.setFill(); sun.fill()
                c3.setFill()
                UIBezierPath(rect: CGRect(x: w * 0.30, y: h * 0.34, width: w * 0.09, height: h * 0.42)).fill()
                UIBezierPath(rect: CGRect(x: w * 0.61, y: h * 0.34, width: w * 0.09, height: h * 0.42)).fill()

            case .compassOctagon:
                // Brumeux Harbor: Silver anchor-compass rose inside octagonal crest
                let oct = UIBezierPath()
                for i in 0..<8 {
                    let ang = CGFloat(i) * (.pi / 4.0) + (.pi / 8.0)
                    let pt = CGPoint(x: w * 0.5 + cos(ang) * w * 0.42, y: h * 0.5 + sin(ang) * h * 0.42)
                    i == 0 ? oct.move(to: pt) : oct.addLine(to: pt)
                }
                oct.close()
                c1.setFill(); oct.fill()
                c2.setStroke(); oct.lineWidth = w * 0.04; oct.stroke()
                cg.saveGState()
                c3.setFill()
                for i in 0..<4 {
                    let ang = CGFloat(i) * (.pi / 2.0)
                    let needle = UIBezierPath()
                    needle.move(to: CGPoint(x: w * 0.5 + cos(ang) * w * 0.30, y: h * 0.5 + sin(ang) * h * 0.30))
                    needle.addLine(to: CGPoint(x: w * 0.5 + cos(ang + 1.57) * w * 0.07, y: h * 0.5 + sin(ang + 1.57) * h * 0.07))
                    needle.addLine(to: CGPoint(x: w * 0.5 + cos(ang - 1.57) * w * 0.07, y: h * 0.5 + sin(ang - 1.57) * h * 0.07))
                    needle.close()
                    needle.fill()
                }
                cg.restoreGState()
            }
        }
    }
}
#endif
