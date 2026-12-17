import Foundation

// MARK: - Weather & Pitch Dimensions

public enum PitchWeather: String, Sendable, Codable, CaseIterable {
    case floodlitClear
    case goldenDusk
    case overcastRain

    public var turfRestitution: Float {
        switch self {
        case .floodlitClear, .goldenDusk: return 0.60
        case .overcastRain: return 0.52
        }
    }

    public var slidingFriction: Float {
        switch self {
        case .floodlitClear, .goldenDusk: return 0.42
        case .overcastRain: return 0.29
        }
    }

    public var rollingDeceleration: Float {
        switch self {
        case .floodlitClear, .goldenDusk: return 0.64
        case .overcastRain: return 0.76
        }
    }

    public var keeperCatchPenalty: Float {
        self == .overcastRain ? 0.16 : 0.0
    }
}

public struct PitchDimensions: Sendable, Codable, Equatable {
    public var length: Float            // 105.0 m regulation
    public var width: Float             // 68.0 m regulation
    public var goalInnerWidth: Float    // 7.32 m
    public var goalInnerHeight: Float   // 2.44 m
    public var goalDepth: Float         // 2.00 m
    public var postRadius: Float        // 0.06 m

    public static let regulation11v11 = PitchDimensions(
        length: 105.0,
        width: 68.0,
        goalInnerWidth: 7.32,
        goalInnerHeight: 2.44,
        goalDepth: 2.00,
        postRadius: 0.06
    )

    public static let compact3v3 = PitchDimensions(
        length: 52.0,
        width: 36.0,
        goalInnerWidth: 7.32,
        goalInnerHeight: 2.44,
        goalDepth: 2.00,
        postRadius: 0.06
    )

    public var halfLength: Float { length * 0.5 }
    public var halfWidth: Float { width * 0.5 }
    public var goalHalfInnerWidth: Float { goalInnerWidth * 0.5 } // 3.66 m
    public var postCenterY: Float { goalHalfInnerWidth + postRadius } // 3.72 m
    public var crossbarCenterZ: Float { goalInnerHeight + postRadius } // 2.50 m

    public init(
        length: Float,
        width: Float,
        goalInnerWidth: Float,
        goalInnerHeight: Float,
        goalDepth: Float,
        postRadius: Float
    ) {
        self.length = length
        self.width = width
        self.goalInnerWidth = goalInnerWidth
        self.goalInnerHeight = goalInnerHeight
        self.goalDepth = goalDepth
        self.postRadius = postRadius
    }

    /// 3 capsules per goal (left post, right post, crossbar) for both -X and +X goals
    public var goalFrameCapsules: [Capsule3D] {
        var list: [Capsule3D] = []
        list.reserveCapacity(6)
        for sign: Float in [-1.0, 1.0] {
            let gx = sign * halfLength
            let py = postCenterY
            let cz = crossbarCenterZ
            // Left post (-Y)
            list.append(Capsule3D(a: Vec3(gx, -py, 0), b: Vec3(gx, -py, cz), radius: postRadius))
            // Right post (+Y)
            list.append(Capsule3D(a: Vec3(gx,  py, 0), b: Vec3(gx,  py, cz), radius: postRadius))
            // Crossbar
            list.append(Capsule3D(a: Vec3(gx, -py, cz), b: Vec3(gx,  py, cz), radius: postRadius))
        }
        return list
    }
}

// MARK: - Debug Contact Marker (Slow-Mo Inspection & Audio/Haptics Trigger)

public enum ContactMarkerKind: String, Sendable, Codable, Equatable {
    case footStrike
    case cushionTurn
    case limbBlock
    case keeperSaveCatch
    case keeperSaveParry
    case goalpostOrBar
    case goalNetImpact
    case turfBounce
    case plantedFootIK
}

public struct ContactMarker: Sendable, Codable, Equatable {
    public var tick: Int
    public var kind: ContactMarkerKind
    public var position: Vec3
    public var normalOrImpulse: Vec3
    public var impulseMagnitude: Float
    public var athleteID: Int?

    public init(
        tick: Int,
        kind: ContactMarkerKind,
        position: Vec3,
        normalOrImpulse: Vec3,
        impulseMagnitude: Float,
        athleteID: Int? = nil
    ) {
        self.tick = tick
        self.kind = kind
        self.position = position
        self.normalOrImpulse = normalOrImpulse
        self.impulseMagnitude = impulseMagnitude
        self.athleteID = athleteID
    }
}

// MARK: - Local Goal Net Patch Deformation

public struct NetPatchSimulator: Sendable, Codable, Equatable {
    public static let cols = 9
    public static let rows = 6

    /// Outward displacement (meters) of back-net grid vertices for [-X goal, +X goal]
    public var displacements: [Float]
    public var velocities: [Float]
    public var lastImpactUV: Vec2
    public var peakDisplacement: Float

    public init() {
        let count = Self.cols * Self.rows
        self.displacements = [Float](repeating: 0, count: count)
        self.velocities = [Float](repeating: 0, count: count)
        self.lastImpactUV = Vec2(0.5, 0.5)
        self.peakDisplacement = 0
    }

    public mutating func triggerImpact(uv: Vec2, kineticImpulse: Float) {
        let clampedU = MathUtil.clamp(uv.x, 0, 1)
        let clampedV = MathUtil.clamp(uv.y, 0, 1)
        lastImpactUV = Vec2(clampedU, clampedV)
        let impulseVel = min(14.0, kineticImpulse * 1.15)

        for r in 0..<Self.rows {
            let v = Float(r) / Float(Self.rows - 1)
            for c in 0..<Self.cols {
                let u = Float(c) / Float(Self.cols - 1)
                let du = u - clampedU
                let dv = v - clampedV
                let distSq = du * du + dv * dv
                let weight = exp(-distSq / 0.055)
                // Pin outer border slightly stiffer
                let edgePin: Float = (r == Self.rows - 1) ? 0.25 : 1.0
                velocities[r * Self.cols + c] += impulseVel * weight * edgePin
            }
        }
    }

    public mutating func step(dt: Float) {
        let stiffness: Float = 135.0
        let neighborCoupling: Float = 28.0
        let damping: Float = 8.5
        var maxDisp: Float = 0

        let oldDisp = displacements
        for r in 0..<Self.rows {
            for c in 0..<Self.cols {
                let idx = r * Self.cols + c
                let x = oldDisp[idx]
                var laplacian: Float = 0
                var neighbors: Float = 0
                if c > 0 { laplacian += oldDisp[idx - 1] - x; neighbors += 1 }
                if c + 1 < Self.cols { laplacian += oldDisp[idx + 1] - x; neighbors += 1 }
                if r > 0 { laplacian += oldDisp[idx - Self.cols] - x; neighbors += 1 }
                if r + 1 < Self.rows { laplacian += oldDisp[idx + Self.cols] - x; neighbors += 1 }
                if neighbors > 0 { laplacian /= neighbors }

                let accel = -stiffness * x + neighborCoupling * laplacian - damping * velocities[idx]
                velocities[idx] += accel * dt
                displacements[idx] += velocities[idx] * dt
                if abs(displacements[idx]) < 1e-4 && abs(velocities[idx]) < 1e-4 {
                    displacements[idx] = 0
                    velocities[idx] = 0
                }
                maxDisp = max(maxDisp, abs(displacements[idx]))
            }
        }
        peakDisplacement = maxDisp
    }
}

// MARK: - Simultaneous Ball Strike Candidate

public struct BallStrikeCandidate: Sendable, Codable, Equatable {
    public var athleteIndex: Int
    public var teamIndex: Int
    public var impulse: Vec3
    public var contactOffset: Vec3
    public var firmness: Float // 0.3..1.5 based on balance & physical strength
    public var kind: ContactMarkerKind

    public init(
        athleteIndex: Int,
        teamIndex: Int,
        impulse: Vec3,
        contactOffset: Vec3,
        firmness: Float,
        kind: ContactMarkerKind = .footStrike
    ) {
        self.athleteIndex = athleteIndex
        self.teamIndex = teamIndex
        self.impulse = impulse
        self.contactOffset = contactOffset
        self.firmness = firmness
        self.kind = kind
    }
}

// MARK: - Independent 3D Football State & Aerodynamic / Swept Solver

public struct BallState: Sendable, Codable, Equatable {
    public static let radius: Float = 0.11         // 0.11 m
    public static let mass: Float = 0.43           // 0.43 kg
    public static let gravity: Float = 9.81        // 9.81 m/s^2
    public static let airDensity: Float = 1.225    // kg/m^3
    public static let crossSectionArea: Float = .pi * 0.11 * 0.11
    /// Thin spherical shell moment of inertia I = (2/3) m R^2
    public static let momentOfInertia: Float = (2.0 / 3.0) * 0.43 * 0.11 * 0.11

    public var position: Vec3
    public var previousPosition: Vec3
    public var velocity: Vec3
    /// Angular velocity in rad/s (right-handed world axes)
    public var spin: Vec3
    public var orientation: Quat
    public var lastTouchTeamIndex: Int?
    public var lastTouchAthleteIndex: Int?
    public var lastTouchTick: Int

    public init(position: Vec3 = Vec3(0, 0, BallState.radius)) {
        self.position = position
        self.previousPosition = position
        self.velocity = .zero
        self.spin = .zero
        self.orientation = .identity
        self.lastTouchTeamIndex = nil
        self.lastTouchAthleteIndex = nil
        self.lastTouchTick = -1000
    }

    public mutating func reset(at pos: Vec3, velocity: Vec3 = .zero, spin: Vec3 = .zero) {
        self.position = pos
        self.previousPosition = pos
        self.velocity = velocity
        self.spin = spin
        self.orientation = .identity
    }

    /// Applies strike impulse J (N*s) at surface/offset point `contactOffset` from ball center:
    /// dv = J / m, d_omega = I^-1 * (r_c x J)
    public mutating func applyStrikeImpulse(
        impulse: Vec3,
        contactOffset: Vec3,
        athleteIndex: Int? = nil,
        teamIndex: Int? = nil,
        tick: Int = 0
    ) {
        let clampedOffset = contactOffset.clamped(maxLength: Self.radius)
        velocity += impulse / Self.mass
        let torqueImpulse = clampedOffset.cross(impulse)
        spin += torqueImpulse / Self.momentOfInertia
        // Cap spin to physically realistic extreme (~140 rad/s ~ 22 rev/s)
        spin = spin.clamped(maxLength: 145.0)
        // Cap ball velocity to extreme thunderbolt (~48 m/s ~ 173 km/h)
        velocity = velocity.clamped(maxLength: 48.0)

        if let athleteIndex = athleteIndex {
            self.lastTouchAthleteIndex = athleteIndex
        }
        if let teamIndex = teamIndex {
            self.lastTouchTeamIndex = teamIndex
        }
        if athleteIndex != nil || teamIndex != nil {
            self.lastTouchTick = tick
        }
    }

    /// Resolves 1 or more simultaneous foot/body strikes in the same tick symmetrically (order-independent).
    public mutating func resolveSimultaneousStrikes(
        _ candidates: [BallStrikeCandidate],
        tick: Int,
        markers: inout [ContactMarker]
    ) -> [Int] {
        guard !candidates.isEmpty else { return [] }
        if candidates.count == 1 {
            let c = candidates[0]
            applyStrikeImpulse(
                impulse: c.impulse,
                contactOffset: c.contactOffset,
                athleteIndex: c.athleteIndex,
                teamIndex: c.teamIndex,
                tick: tick
            )
            markers.append(ContactMarker(
                tick: tick,
                kind: c.kind,
                position: position + c.contactOffset,
                normalOrImpulse: c.impulse,
                impulseMagnitude: c.impulse.length,
                athleteID: c.athleteIndex
            ))
            return []
        }

        // Order-independent deterministic sort by athleteIndex
        let sorted = candidates.sorted { $0.athleteIndex < $1.athleteIndex }
        var totalWeight: Float = 0
        var netImpulse = Vec3.zero
        var netTorque = Vec3.zero
        var winningCandidate = sorted[0]
        var maxWeightedMag: Float = -1

        for c in sorted {
            let w = max(0.2, c.firmness)
            totalWeight += w
            netImpulse += c.impulse * w
            netTorque += c.contactOffset.clamped(maxLength: Self.radius).cross(c.impulse) * w
            let score = c.impulse.length * w
            if score > maxWeightedMag {
                maxWeightedMag = score
                winningCandidate = c
            }
        }

        // Opposing tackle clashes dissipate ~30% into compression & pop slightly upward
        let invWeight = 1.0 / max(1.0, totalWeight * 0.72)
        var resolvedImpulse = netImpulse * invWeight
        if sorted.first?.teamIndex != sorted.last?.teamIndex {
            resolvedImpulse.z += min(2.4, maxWeightedMag * 0.16)
        }

        velocity += resolvedImpulse / Self.mass
        spin = (spin + (netTorque * invWeight) / Self.momentOfInertia).clamped(maxLength: 145.0)
        velocity = velocity.clamped(maxLength: 48.0)
        lastTouchAthleteIndex = winningCandidate.athleteIndex
        lastTouchTeamIndex = winningCandidate.teamIndex
        lastTouchTick = tick

        markers.append(ContactMarker(
            tick: tick,
            kind: winningCandidate.kind,
            position: position,
            normalOrImpulse: resolvedImpulse,
            impulseMagnitude: resolvedImpulse.length,
            athleteID: winningCandidate.athleteIndex
        ))

        // Losing challengers in a 50/50 duel experience stumble recoil
        return sorted.filter { $0.athleteIndex != winningCandidate.athleteIndex }.map { $0.athleteIndex }
    }

    /// Aerodynamic acceleration (gravity + drag + Magnus lift) at given velocity and spin
    @inline(__always)
    public static func aerodynamicAcceleration(velocity v: Vec3, spin w: Vec3) -> Vec3 {
        var acc = Vec3(0, 0, -gravity)
        let speedSq = v.lengthSquared
        guard speedSq > 1e-6 else { return acc }
        let speed = sqrt(speedSq)

        // Post-critical smooth drag crisis curve for modern football panel geometry
        let cd: Float
        if speed < 10.0 {
            cd = 0.26
        } else if speed < 18.0 {
            let t = (speed - 10.0) / 8.0
            cd = 0.26 - 0.05 * t
        } else {
            cd = 0.21
        }

        let dynCoeff = 0.5 * airDensity * crossSectionArea / mass
        let dragAcc = -dynCoeff * cd * speed * v
        acc += dragAcc

        // Magnus lift: F_m = 0.5 * rho * A * C_L(S) * v^2 * unit(w x v)
        let wMag = w.length
        if wMag > 0.05 && speed > 0.25 {
            let wxv = w.cross(v)
            let wxvLen = wxv.length
            if wxvLen > 1e-5 {
                let spinRatio = (radius * wMag) / speed
                let cl = (0.58 * spinRatio) / (0.32 + spinRatio)
                let magnusAcc = (dynCoeff * cl * speedSq / wxvLen) * wxv
                acc += magnusAcc
            }
        }
        return acc
    }

    /// Steps ball physics over `dt` (normally 1/60 s) with 4 swept sub-steps against ground, goalposts, nets, and moving limb capsules.
    public mutating func step(
        dt: Float,
        pitch: PitchDimensions,
        weather: PitchWeather,
        limbCapsules: [(athleteIndex: Int, teamIndex: Int, capsule: Capsule3D)],
        leftGoalNet: inout NetPatchSimulator,
        rightGoalNet: inout NetPatchSimulator,
        tick: Int,
        markers: inout [ContactMarker],
        goalLineCrossings: inout [(signX: Float, crossPos: Vec3)]
    ) {
        previousPosition = position
        let subSteps = 4
        let subDt = dt / Float(subSteps)
        let frameCapsules = pitch.goalFrameCapsules

        for _ in 0..<subSteps {
            let p0 = position

            // Midpoint RK2 aerodynamic integration
            let a1 = Self.aerodynamicAcceleration(velocity: velocity, spin: spin)
            let vMid = velocity + a1 * (0.5 * subDt)
            let a2 = Self.aerodynamicAcceleration(velocity: vMid, spin: spin)
            velocity += a2 * subDt
            var p1 = p0 + (velocity - a2 * (0.5 * subDt)) * subDt

            // Air spin decay
            let airSpinDamp = max(0.0, 1.0 - (0.18 + 0.012 * velocity.length) * subDt)
            spin *= airSpinDamp

            // 1. Swept check against 6 cylindrical goalposts & crossbars (prevents post tunneling at any shot speed)
            for post in frameCapsules {
                if let hit = Self.sweepSphereAgainstCapsule(p0: p0, p1: p1, radius: Self.radius, capsule: post, dt: subDt) {
                    p1 = hit.contactCenter + hit.normal * 0.0015
                    let vDotN = velocity.dot(hit.normal)
                    if vDotN < 0 {
                        let restitution: Float = 0.68
                        let jNormal = -(1.0 + restitution) * vDotN * Self.mass
                        let normalImpulse = hit.normal * jNormal

                        // Tangential post friction imparts spin deflection
                        let vTangential = velocity - hit.normal * vDotN
                        let rContact = -hit.normal * Self.radius
                        let surfaceSlip = vTangential + spin.cross(rContact)
                        var tangentImpulse = Vec3.zero
                        let slipLen = surfaceSlip.length
                        if slipLen > 1e-4 {
                            let maxFriction = 0.22 * jNormal
                            let jTan = min(maxFriction, slipLen * Self.mass * 0.28)
                            tangentImpulse = -(surfaceSlip / slipLen) * jTan
                        }

                        let totalImpulse = normalImpulse + tangentImpulse
                        velocity += totalImpulse / Self.mass
                        spin += rContact.cross(tangentImpulse) / Self.momentOfInertia
                        let remainingTime = (1.0 - hit.toi) * subDt
                        p1 += velocity * remainingTime

                        markers.append(ContactMarker(
                            tick: tick,
                            kind: .goalpostOrBar,
                            position: hit.contactCenter - hit.normal * Self.radius,
                            normalOrImpulse: totalImpulse,
                            impulseMagnitude: totalImpulse.length
                        ))
                    }
                }
            }

            // 2. Swept check against moving athlete limb/torso capsules (physical lane blocking & deflections)
            for entry in limbCapsules {
                // Avoid re-colliding immediately with the striker's own leg within 4 ticks of intentional strike
                if entry.athleteIndex == lastTouchAthleteIndex && (tick - lastTouchTick) <= 4 {
                    continue
                }
                if let hit = Self.sweepSphereAgainstCapsule(p0: p0, p1: p1, radius: Self.radius, capsule: entry.capsule, dt: subDt) {
                    let relVel = velocity - entry.capsule.velocity
                    let relNormal = relVel.dot(hit.normal)
                    if relNormal < 0 {
                        let bodyRestitution: Float = 0.42
                        let jNormal = -(1.0 + bodyRestitution) * relNormal * Self.mass
                        let impulse = hit.normal * jNormal
                        velocity += impulse / Self.mass
                        let rContact = -hit.normal * Self.radius
                        let tangVel = relVel - hit.normal * relNormal
                        if tangVel.lengthSquared > 1e-4 {
                            let tanImp = -tangVel.normalized * min(0.25 * jNormal, tangVel.length * Self.mass * 0.25)
                            velocity += tanImp / Self.mass
                            spin += rContact.cross(tanImp) / Self.momentOfInertia
                        }
                        p1 = hit.contactCenter + hit.normal * 0.002 + velocity * ((1.0 - hit.toi) * subDt)
                        lastTouchAthleteIndex = entry.athleteIndex
                        lastTouchTeamIndex = entry.teamIndex
                        lastTouchTick = tick

                        markers.append(ContactMarker(
                            tick: tick,
                            kind: .limbBlock,
                            position: hit.contactCenter - hit.normal * Self.radius,
                            normalOrImpulse: impulse,
                            impulseMagnitude: impulse.length,
                            athleteID: entry.athleteIndex
                        ))
                    }
                }
            }

            // 3. Exact Goal-Line Full-Ball Crossing Detection (|x| crosses halfLength + radius)
            let goalThreshold = pitch.halfLength + Self.radius
            for signX: Float in [-1.0, 1.0] {
                let d0 = signX * p0.x - goalThreshold
                let d1 = signX * p1.x - goalThreshold
                if d0 < 0 && d1 >= 0 {
                    let denom = d1 - d0
                    let frac = denom > 1e-7 ? MathUtil.clamp(-d0 / denom, 0, 1) : 0
                    let crossPos = Vec3.lerp(p0, p1, t: frac)
                    goalLineCrossings.append((signX: signX, crossPos: crossPos))
                }
            }

            // 4. Local Goal Net Containment & Mesh Patch Deformation
            Self.resolveGoalNetContainment(
                p0: p0,
                p1: &p1,
                velocity: &velocity,
                spin: &spin,
                pitch: pitch,
                leftGoalNet: &leftGoalNet,
                rightGoalNet: &rightGoalNet,
                tick: tick,
                markers: &markers
            )

            // 5. Ground Plane Contact, Slip-to-Roll Friction & Rolling Stop
            if p1.z <= Self.radius {
                p1.z = Self.radius
                var normalImpulseMag: Float = 0

                if velocity.z < -0.24 {
                    let e = weather.turfRestitution
                    let dvz = -(1.0 + e) * velocity.z
                    normalImpulseMag = dvz * Self.mass
                    velocity.z += dvz
                    markers.append(ContactMarker(
                        tick: tick,
                        kind: .turfBounce,
                        position: Vec3(p1.x, p1.y, 0),
                        normalOrImpulse: Vec3(0, 0, normalImpulseMag),
                        impulseMagnitude: normalImpulseMag
                    ))
                } else if velocity.z < 0 {
                    velocity.z = 0
                    normalImpulseMag = Self.mass * Self.gravity * subDt
                } else {
                    normalImpulseMag = Self.mass * Self.gravity * subDt
                }

                // Bottom contact vector r_bot = (0, 0, -R)
                let rBot = Vec3(0, 0, -Self.radius)
                let rotBottom = spin.cross(rBot)
                let slipXY = Vec3(velocity.x + rotBottom.x, velocity.y + rotBottom.y, 0)
                let slipSpeed = slipXY.length

                if slipSpeed > 1e-4 {
                    // Effective mass for sphere bottom slip coupling: 1 / (1/m + R^2/I) = 1 / (1/m + 1.5/m) = 2/5 m
                    let effectiveMass = (2.0 / 5.0) * Self.mass
                    let impulseToZeroSlip = slipSpeed * effectiveMass
                    let maxFrictionImpulse = weather.slidingFriction * normalImpulseMag
                    let jMag = min(impulseToZeroSlip, maxFrictionImpulse)
                    let jVec = -(slipXY / slipSpeed) * jMag

                    velocity += jVec / Self.mass
                    spin += rBot.cross(jVec) / Self.momentOfInertia
                }

                // Rolling resistance when near ground
                if velocity.z <= 0.05 {
                    let groundSpeed = velocity.xy.length
                    if groundSpeed > 0 {
                        let drop = weather.rollingDeceleration * subDt
                        if groundSpeed <= drop || groundSpeed < 0.015 {
                            velocity.x = 0
                            velocity.y = 0
                            spin.x = 0
                            spin.y = 0
                        } else {
                            let scale = (groundSpeed - drop) / groundSpeed
                            velocity.x *= scale
                            velocity.y *= scale
                            // Maintain rolling match when slip already settled
                            if slipSpeed < 0.08 {
                                spin.x = -velocity.y / Self.radius
                                spin.y =  velocity.x / Self.radius
                            }
                        }
                    }
                    // Vertical z-spin (sidespin) decays against turf blades
                    spin.z *= max(0, 1.0 - 2.8 * subDt)
                    if abs(spin.z) < 0.03 { spin.z = 0 }
                }
            }

            // Integrate visual orientation quaternion from angular velocity
            let wLen = spin.length
            if wLen > 1e-4 {
                let dq = Quat(axis: spin / wLen, angle: wLen * subDt)
                orientation = (dq * orientation).normalized
            }

            position = p1
        }
    }

    // MARK: - Swept Sphere vs Moving Capsule Intersection

    public static func sweepSphereAgainstCapsule(
        p0: Vec3,
        p1: Vec3,
        radius: Float,
        capsule: Capsule3D,
        dt: Float
    ) -> (toi: Float, contactCenter: Vec3, normal: Vec3)? {
        // Transform sphere trajectory into capsule's moving frame
        let relP1 = p1 - capsule.velocity * dt
        let combinedR = radius + capsule.radius
        let combinedRSq = combinedR * combinedR

        let closest = MathUtil.closestPointsSegmentSegment(p1: p0, q1: relP1, p2: capsule.a, q2: capsule.b)
        guard closest.distSq <= combinedRSq else { return nil }

        // Refine exact entry time-of-impact along [0, 1] by 6-step binary/analytic search if p0 started outside
        let startClosest = MathUtil.closestPointOnSegment(p: p0, a: capsule.a, b: capsule.b).point
        let startDistSq = (p0 - startClosest).lengthSquared

        var toi = closest.s
        if startDistSq > combinedRSq {
            var lo: Float = 0.0
            var hi: Float = closest.s
            for _ in 0..<6 {
                let mid = 0.5 * (lo + hi)
                let pMid = Vec3.lerp(p0, relP1, t: mid)
                let cMid = MathUtil.closestPointOnSegment(p: pMid, a: capsule.a, b: capsule.b).point
                if (pMid - cMid).lengthSquared <= combinedRSq {
                    hi = mid
                } else {
                    lo = mid
                }
            }
            toi = hi
        } else {
            toi = 0.0
        }

        let hitRelCenter = Vec3.lerp(p0, relP1, t: toi)
        let capPoint = MathUtil.closestPointOnSegment(p: hitRelCenter, a: capsule.a, b: capsule.b).point
        var diff = hitRelCenter - capPoint
        let dist = diff.length
        let normal: Vec3
        if dist > 1e-5 {
            normal = diff / dist
        } else {
            let moveDir = (relP1 - p0)
            normal = moveDir.lengthSquared > 1e-8 ? -moveDir.normalized : Vec3.unitZ
        }

        let worldCapOffset = capsule.velocity * (toi * dt)
        let resolvedCenter = capPoint + worldCapOffset + normal * combinedR
        return (toi, resolvedCenter, normal)
    }

    private static func resolveGoalNetContainment(
        p0: Vec3,
        p1: inout Vec3,
        velocity: inout Vec3,
        spin: inout Vec3,
        pitch: PitchDimensions,
        leftGoalNet: inout NetPatchSimulator,
        rightGoalNet: inout NetPatchSimulator,
        tick: Int,
        markers: inout [ContactMarker]
    ) {
        let halfL = pitch.halfLength
        let backPlane = halfL + pitch.goalDepth - Self.radius
        let sidePlane = pitch.goalHalfInnerWidth - Self.radius
        let roofPlane = pitch.goalInnerHeight - Self.radius

        for signX: Float in [-1.0, 1.0] {
            // Check if ball was already inside goal mouth cavity
            let wasInsideMouth = (signX * p0.x >= halfL) &&
                                 (abs(p0.y) <= pitch.goalHalfInnerWidth + 0.08) &&
                                 (p0.z <= pitch.goalInnerHeight + 0.08)
            guard wasInsideMouth else { continue }

            // Back net impact
            if signX * p1.x > backPlane {
                p1.x = signX * backPlane
                if signX * velocity.x > 0 {
                    let impactSpeed = abs(velocity.x)
                    let impulseMag = impactSpeed * Self.mass * 1.12
                    velocity.x = -velocity.x * 0.14
                    velocity.y *= 0.55
                    velocity.z *= 0.45
                    spin *= 0.35

                    let u = MathUtil.clamp((p1.y / pitch.goalHalfInnerWidth) * 0.5 + 0.5, 0, 1)
                    let v = MathUtil.clamp(p1.z / pitch.goalInnerHeight, 0, 1)
                    if signX > 0 {
                        rightGoalNet.triggerImpact(uv: Vec2(u, v), kineticImpulse: impulseMag)
                    } else {
                        leftGoalNet.triggerImpact(uv: Vec2(u, v), kineticImpulse: impulseMag)
                    }
                    if impactSpeed > 1.2 {
                        markers.append(ContactMarker(
                            tick: tick,
                            kind: .goalNetImpact,
                            position: Vec3(signX * (halfL + pitch.goalDepth), p1.y, p1.z),
                            normalOrImpulse: Vec3(-signX * impulseMag, 0, 0),
                            impulseMagnitude: impulseMag
                        ))
                    }
                }
            }

            // Side nets inside goal cavity
            if abs(p1.y) > sidePlane {
                let sy: Float = p1.y >= 0 ? 1.0 : -1.0
                p1.y = sy * sidePlane
                if sy * velocity.y > 0 {
                    let imp = abs(velocity.y) * Self.mass
                    velocity.y = -velocity.y * 0.16
                    velocity.x *= 0.65
                    let u: Float = sy > 0 ? 0.96 : 0.04
                    let v = MathUtil.clamp(p1.z / pitch.goalInnerHeight, 0, 1)
                    if signX > 0 {
                        rightGoalNet.triggerImpact(uv: Vec2(u, v), kineticImpulse: imp * 0.8)
                    } else {
                        leftGoalNet.triggerImpact(uv: Vec2(u, v), kineticImpulse: imp * 0.8)
                    }
                }
            }

            // Roof net inside goal cavity
            if p1.z > roofPlane {
                p1.z = roofPlane
                if velocity.z > 0 {
                    velocity.z = -velocity.z * 0.15
                }
            }
        }
    }
}
