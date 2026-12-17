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

        // Home screen vignette animation: Floodlit player kneeling on one knee tightening right boot laces!
        if let t = bootTighteningOverride {
            let base = SIMD3<Float>(pelvisP.x, pelvisP.y, 0)
            let left = SIMD3<Float>(-fwd.y, fwd.x, 0)
            pelvisP = base + SIMD3<Float>(0, 0, 0.44 * heightMeters)
            chestP  = pelvisP + fwd * (0.19 * heightMeters) + SIMD3<Float>(0, 0, 0.14 * heightMeters)
            headP   = chestP + fwd * (0.12 * heightMeters) + SIMD3<Float>(0, 0, 0.08 * heightMeters)
            hipLP   = pelvisP + left * (0.06 * heightMeters)
            hipRP   = pelvisP - left * (0.06 * heightMeters)
            // Left knee resting near turf, right knee raised forward with boot planted for lace tightening!
            kneeLP  = base - fwd * 0.18 + left * 0.10 + SIMD3<Float>(0, 0, 0.06)
            ankleLP = kneeLP - fwd * 0.34 + SIMD3<Float>(0, 0, 0.03)
            toeLP   = ankleLP - fwd * 0.14
            kneeRP  = pelvisP + fwd * 0.32 - left * 0.06 + SIMD3<Float>(0, 0, 0.04)
            ankleRP = base + fwd * 0.34 - left * 0.06 + SIMD3<Float>(0, 0, 0.045)
            toeRP   = ankleRP + fwd * 0.21
            shLP    = chestP + left * (0.12 * heightMeters)
            shRP    = chestP - left * (0.12 * heightMeters)
            let lacePull = sin(t * 3.4) * 0.028
            let bootTop = ankleRP + fwd * 0.10 + SIMD3<Float>(0, 0, 0.05)
            handLP  = bootTop + left * (0.035 + lacePull) + SIMD3<Float>(0, 0, abs(lacePull) * 0.5)
            handRP  = bootTop - left * (0.035 + lacePull) + SIMD3<Float>(0, 0, abs(lacePull) * 0.5)
            elbowLP = (shLP + handLP) * 0.5 + left * 0.09 + SIMD3<Float>(0, 0, 0.05)
            elbowRP = (shRP + handRP) * 0.5 - left * 0.09 + SIMD3<Float>(0, 0, 0.05)
        }

        let midSpine = (pelvisP + chestP) * 0.5
        let neckBase = chestP + (headP - chestP) * 0.34
        let headTop  = headP + SIMD3<Float>(0, 0, 0.11 * heightMeters)

        mats[Int(AthleteBoneIndex.pelvis.rawValue)]     = segmentMatrix(from: pelvisP - SIMD3<Float>(0, 0, 0.07), to: midSpine, forwardRef: fwd, radiusXY: SIMD2<Float>(0.135 * shoulderScale, 0.155 * shoulderScale))
        mats[Int(AthleteBoneIndex.spineLower.rawValue)] = segmentMatrix(from: midSpine, to: chestP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.13 * shoulderScale, 0.165 * shoulderScale))
        mats[Int(AthleteBoneIndex.chest.rawValue)]      = segmentMatrix(from: midSpine, to: neckBase, forwardRef: fwd, radiusXY: SIMD2<Float>(0.142 * shoulderScale, 0.185 * shoulderScale))
        mats[Int(AthleteBoneIndex.neck.rawValue)]       = segmentMatrix(from: neckBase, to: headP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.056, 0.056))
        mats[Int(AthleteBoneIndex.head.rawValue)]       = segmentMatrix(from: headP - SIMD3<Float>(0, 0, 0.04), to: headTop, forwardRef: fwd, radiusXY: SIMD2<Float>(0.096, 0.088))
        mats[Int(AthleteBoneIndex.hairCrown.rawValue)]  = mats[Int(AthleteBoneIndex.head.rawValue)]

        mats[Int(AthleteBoneIndex.upperArmL.rawValue)]  = segmentMatrix(from: shLP, to: elbowLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.052 * widthScale, 0.052 * widthScale))
        mats[Int(AthleteBoneIndex.forearmL.rawValue)]   = segmentMatrix(from: elbowLP, to: handLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.042 * widthScale, 0.042 * widthScale))
        mats[Int(AthleteBoneIndex.handL.rawValue)]      = segmentMatrix(from: handLP, to: handLP + simd_normalize(handLP - elbowLP + SIMD3<Float>(0, 0, 1e-4)) * 0.09, forwardRef: fwd, radiusXY: SIMD2<Float>(0.036, 0.026))

        mats[Int(AthleteBoneIndex.upperArmR.rawValue)]  = segmentMatrix(from: shRP, to: elbowRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.052 * widthScale, 0.052 * widthScale))
        mats[Int(AthleteBoneIndex.forearmR.rawValue)]   = segmentMatrix(from: elbowRP, to: handRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.042 * widthScale, 0.042 * widthScale))
        mats[Int(AthleteBoneIndex.handR.rawValue)]      = segmentMatrix(from: handRP, to: handRP + simd_normalize(handRP - elbowRP + SIMD3<Float>(0, 0, 1e-4)) * 0.09, forwardRef: fwd, radiusXY: SIMD2<Float>(0.036, 0.026))

        mats[Int(AthleteBoneIndex.thighL.rawValue)]     = segmentMatrix(from: hipLP, to: kneeLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.078 * widthScale, 0.074 * widthScale))
        mats[Int(AthleteBoneIndex.shinL.rawValue)]      = segmentMatrix(from: kneeLP, to: ankleLP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.056 * widthScale, 0.054 * widthScale))
        mats[Int(AthleteBoneIndex.footL.rawValue)]      = segmentMatrix(from: ankleLP, to: toeLP, forwardRef: SIMD3<Float>(0, 0, 1), radiusXY: SIMD2<Float>(0.046, 0.048))
        mats[Int(AthleteBoneIndex.bootToeL.rawValue)]   = mats[Int(AthleteBoneIndex.footL.rawValue)]

        mats[Int(AthleteBoneIndex.thighR.rawValue)]     = segmentMatrix(from: hipRP, to: kneeRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.078 * widthScale, 0.074 * widthScale))
        mats[Int(AthleteBoneIndex.shinR.rawValue)]      = segmentMatrix(from: kneeRP, to: ankleRP, forwardRef: fwd, radiusXY: SIMD2<Float>(0.056 * widthScale, 0.054 * widthScale))
        mats[Int(AthleteBoneIndex.footR.rawValue)]      = segmentMatrix(from: ankleRP, to: toeRP, forwardRef: SIMD3<Float>(0, 0, 1), radiusXY: SIMD2<Float>(0.046, 0.048))

        return mats
    }
}

// MARK: - 3-Tier LOD Anatomically Proportioned Skinned Athlete Mesh Builder

public enum VeloraAthleteMeshBuilder {
    /// Builds Tier 0 (high-detail closeup), Tier 1 (broadcast gameplay), and Tier 2 (wide/distant) rigged athlete meshes!
    public static func buildAthleteLODMeshes(device: MTLDevice) -> [GPUMeshBuffer] {
        return [
            buildRiggedAthlete(device: device, radialSlices: 20, axialRings: 7, includeFacialAndHairDetail: true),
            buildRiggedAthlete(device: device, radialSlices: 12, axialRings: 5, includeFacialAndHairDetail: true),
            buildRiggedAthlete(device: device, radialSlices: 7,  axialRings: 3, includeFacialAndHairDetail: false)
        ]
    }

    private static func buildRiggedAthlete(
        device: MTLDevice,
        radialSlices: Int,
        axialRings: Int,
        includeFacialAndHairDetail: Bool
    ) -> GPUMeshBuffer {
        var vertices: [SkinnedMeshVertex] = []
        var indices: [UInt32] = []

        /// Lofts a contoured anatomical limb/torso segment along local Z in [0..1] (unit bone space!) and closes both
        /// ends with domes, so limbs read as rounded capsules (no open tube ends or flat discs at joints and crown).
        /// `startDome` / `endDome` are the dome depths in bone-length units (about world radius / world length).
        func addAnatomicalSegment(
            bone: AthleteBoneIndex,
            materialAtZ: (Float) -> UInt32,
            profileRadiusAtZ: (Float, Float) -> Float, // (zNorm, theta) -> radius multiplier around 1.0
            startDome: Float = 0.14,
            endDome: Float = 0.14,
            ringCount: Int? = nil,
            endDomeMaterial: UInt32? = nil
        ) {
            struct Ring {
                var profileZ: Float
                var z: Float
                var radiusScale: Float
                var normalZ: Float
                var lateral: Float
            }
            let baseVertex = UInt32(vertices.count)
            let slices = radialSlices
            let rings = ringCount ?? axialRings
            let domeRings = max(1, rings / 2)

            var ringList: [Ring] = []
            // Start dome, pole first. Normal z is pre-scaled by the dome depth because the skinning matrix scales
            // local z by the bone length and x/y by the (much smaller) radius.
            for k in stride(from: domeRings, through: 1, by: -1) {
                let phi = Float(k) / Float(domeRings) * (.pi / 2)
                ringList.append(Ring(profileZ: 0, z: -startDome * sin(phi), radiusScale: cos(phi), normalZ: -startDome * sin(phi), lateral: cos(phi)))
            }
            for r in 0...rings {
                let z = Float(r) / Float(rings)
                ringList.append(Ring(profileZ: z, z: z, radiusScale: 1, normalZ: 0, lateral: 1))
            }
            for k in 1...domeRings {
                let phi = Float(k) / Float(domeRings) * (.pi / 2)
                ringList.append(Ring(profileZ: 1, z: 1 + endDome * sin(phi), radiusScale: cos(phi), normalZ: endDome * sin(phi), lateral: cos(phi)))
            }

            let bodyRingCount = ringList.count - domeRings
            for (ringIndex, ring) in ringList.enumerated() {
                // End-dome rings can override the material (e.g. the shirt over the shoulders, so the collar trim
                // is only the thin band where the dome starts)
                let isEndDomeRing = ringIndex >= bodyRingCount
                let mat = (isEndDomeRing ? endDomeMaterial : nil) ?? materialAtZ(ring.profileZ)
                for s in 0...slices {
                    let u = Float(s) / Float(slices)
                    let theta = u * 2.0 * .pi
                    let rad = profileRadiusAtZ(ring.profileZ, theta) * max(0, ring.radiusScale)
                    vertices.append(SkinnedMeshVertex(
                        position: SIMD3<Float>(cos(theta) * rad, sin(theta) * rad, ring.z),
                        normal: SIMD3<Float>(cos(theta) * ring.lateral, sin(theta) * ring.lateral, ring.normalZ),
                        uv: SIMD2<Float>(u, ring.profileZ),
                        boneIndex: bone.rawValue,
                        materialRegion: mat
                    ))
                }
            }

            let ringStride = UInt32(slices + 1)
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
            profileRadiusAtZ: { z, _ in 0.92 + 0.12 * sin(z * .pi) },
            startDome: 0.25,
            endDome: 0.10
        )

        // 2. Torso & Athletic Chest / Jersey + Collar Trim
        addAnatomicalSegment(
            bone: .chest,
            materialAtZ: { z in z > 0.97 ? 2 : 1 }, // MAT_SHIRT_SECONDARY collar trim (top ring) + MAT_SHIRT_PRIMARY
            profileRadiusAtZ: { z, theta in
                // Tapered waist widening smoothly into athletic V-taper chest & pectorals
                let vTaper = 0.84 + 0.24 * z
                let chestContour = 1.0 + 0.06 * cos(2.0 * theta)
                return vTaper * chestContour
            },
            startDome: 0.10,
            endDome: 0.13, // rounded shoulders / trapezius instead of a flat-topped barrel
            endDomeMaterial: 1 // shirt over the shoulders; the collar trim stays a thin band
        )

        // 3. Neck (Skin)
        addAnatomicalSegment(
            bone: .neck,
            materialAtZ: { _ in 0 },
            profileRadiusAtZ: { z, _ in 1.05 - 0.12 * z },
            startDome: 0.10,
            endDome: 0.10
        )

        // 4. Sculpted Cranium, Jawline, Nose & Ears. The whole head is MAT_HEAD (8): face features, hairline,
        // hairstyle and beard are drawn by the procedural head shader from uv (u = angle, 0 = forward; v = chin->crown),
        // so every LOD gets the same face and the hairline does not depend on ring spacing.
        addAnatomicalSegment(
            bone: .head,
            materialAtZ: { _ in 8 },
            profileRadiusAtZ: { z, theta in
                // Tapered chin at z=0, cheekbones at z=0.45, rounded cranium at z=0.75, nose along +X (theta ~ 0)
                let verticalOval = sin(max(0.12, min(0.96, z)) * .pi) * 0.55 + 0.58
                let noseWindow = max(0, 1 - abs(z - 0.45) / 0.15)
                let nose: Float = includeFacialAndHairDetail ? pow(max(0, cos(theta)), 6) * 0.16 * noseWindow : 0.0
                let earWindow = max(0, 1 - abs(z - 0.50) / 0.10)
                let ears: Float = includeFacialAndHairDetail ? pow(abs(sin(theta)), 8) * 0.07 * earWindow : 0.0
                let chinTaper: Float = z < 0.3 ? (0.3 - z) * 0.25 * (1 - abs(cos(theta))) : 0.0
                let hairVolume = 0.06 * MathUtil.clamp((z - 0.58) / 0.2, 0, 1)
                return verticalOval + nose + ears + hairVolume - chinTaper
            },
            startDome: 0.12,
            endDome: 0.22, // round crown
            ringCount: includeFacialAndHairDetail ? axialRings + 3 : axialRings + 1
        )

        // 5. Left & Right Arms (Short-Sleeve Jersey + Muscular Forearm + Hand)
        for (uArm, fArm, hand) in [
            (AthleteBoneIndex.upperArmL, AthleteBoneIndex.forearmL, AthleteBoneIndex.handL),
            (AthleteBoneIndex.upperArmR, AthleteBoneIndex.forearmR, AthleteBoneIndex.handR)
        ] {
            addAnatomicalSegment(
                bone: uArm,
                materialAtZ: { z in z < 0.62 ? 1 : (z < 0.68 ? 2 : 0) }, // Jersey sleeve + cuff + bicep skin
                profileRadiusAtZ: { z, _ in (z < 0.68 ? 1.12 : 0.96) * (1.05 - 0.14 * z) },
                startDome: 0.20,
                endDome: 0.15
            )
            addAnatomicalSegment(
                bone: fArm,
                materialAtZ: { _ in 0 },
                profileRadiusAtZ: { z, _ in 1.02 - 0.26 * z },
                startDome: 0.15,
                endDome: 0.12
            )
            addAnatomicalSegment(
                bone: hand,
                materialAtZ: { _ in 0 },
                profileRadiusAtZ: { z, _ in 0.95 - 0.25 * z },
                startDome: 0.20,
                endDome: 0.35
            )
        }

        // 6. Left & Right Legs (Shorts Hem + Quadriceps Skin + Knee + Athletic Calf Sock + Contoured Football Boot!)
        for (thigh, shin, foot) in [
            (AthleteBoneIndex.thighL, AthleteBoneIndex.shinL, AthleteBoneIndex.footL),
            (AthleteBoneIndex.thighR, AthleteBoneIndex.shinR, AthleteBoneIndex.footR)
        ] {
            addAnatomicalSegment(
                bone: thigh,
                materialAtZ: { z in z < 0.56 ? 3 : 0 }, // MAT_SHORTS upper thigh -> MAT_SKIN quad/knee
                profileRadiusAtZ: { z, _ in (z < 0.56 ? 1.14 : 1.0) * (1.08 - 0.24 * z) },
                startDome: 0.18,
                endDome: 0.12
            )
            addAnatomicalSegment(
                bone: shin,
                materialAtZ: { z in z < 0.18 ? 0 : (z < 0.24 ? 2 : 4) }, // Knee skin -> sock turnover band -> MAT_SOCKS
                profileRadiusAtZ: { z, _ in
                    // Realistic gastrocnemius calf swell around z=0.35 tapering cleanly to Achilles ankle at z=0.95
                    let calfSwell = sin(MathUtil.clamp((z - 0.1) * 1.4, 0, 1) * .pi) * 0.20
                    return 0.88 + calfSwell - 0.22 * z
                },
                startDome: 0.12,
                endDome: 0.10
            )
            addAnatomicalSegment(
                bone: foot,
                materialAtZ: { _ in 5 }, // MAT_BOOTS
                profileRadiusAtZ: { z, theta in
                    let archTaper = 1.02 - 0.22 * z
                    let soleFlatten: Float = theta > .pi ? 0.82 : 1.05
                    return archTaper * soleFlatten
                },
                startDome: 0.25, // heel
                endDome: 0.30    // rounded toe box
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
