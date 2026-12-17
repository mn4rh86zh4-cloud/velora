#if canImport(UIKit) && canImport(Metal) && canImport(MetalKit)
import UIKit
import Metal
import MetalKit
import simd
#if canImport(VeloraCore)
import VeloraCore
#endif

// MARK: - CPU Mirror of Metal Uniform Structs (Exact Alignment with VeloraShaders.metal)

private struct FrameUniformsGPU {
    var viewProjMatrix: simd_float4x4
    var cameraWorldPos: SIMD4<Float>
    var floodlightDir: SIMD4<Float>
    var floodlightColor: SIMD4<Float>
    var ambientSkyColor: SIMD4<Float>
    var ambientTurfColor: SIMD4<Float>
    var ballWorldShadow: SIMD4<Float>
    var athleteShadowPositions: (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )
}

private struct AthleteUniformsGPU {
    var boneMatrices: (
        simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4,
        simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4,
        simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4,
        simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4,
        simd_float4x4, simd_float4x4, simd_float4x4
    )
    var skinColor: SIMD4<Float>
    var shirtPrimaryColor: SIMD4<Float>
    var shirtSecondaryColor: SIMD4<Float>
    var shortsColor: SIMD4<Float>
    var socksColor: SIMD4<Float>
    var bootColor: SIMD4<Float>
    var hairColor: SIMD4<Float>
    var kitMeta: SIMD4<UInt32>
    var faceMeta: SIMD4<UInt32> // x = hairStyle, y = facial hair (0 none, 1 stubble, 2 beard), z = seed
}

private struct GoalNetUniformsGPU {
    var modelMatrix: simd_float4x4
    var displacements: (
        Float, Float, Float, Float, Float, Float, Float, Float, Float,
        Float, Float, Float, Float, Float, Float, Float, Float, Float,
        Float, Float, Float, Float, Float, Float, Float, Float, Float,
        Float, Float, Float, Float, Float, Float, Float, Float, Float,
        Float, Float, Float, Float, Float, Float, Float, Float, Float,
        Float, Float, Float, Float, Float, Float, Float, Float, Float
    )
    var outwardSignX: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

// MARK: - Pooled Zero-Allocation Rain / Turf Spray Particle

private struct PooledEffectParticle {
    var position: SIMD3<Float> = .zero
    var velocity: SIMD3<Float> = .zero
    var scale: SIMD3<Float> = SIMD3(0.02, 0.02, 0.35)
    var lifeRemaining: Float = 0
}

// MARK: - Velora Metal 3D Renderer (A12 Bionic Optimized, Dynamic 1280x592 -> Native Upscale)

public final class VeloraMetalRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let camera = VeloraCameraController()
    public let telemetry = VeloraTelemetryLogger()

    // Render Pipelines & Depth States
    private let athletePipeline: MTLRenderPipelineState
    private let pitchPipeline: MTLRenderPipelineState
    private let staticLitPipeline: MTLRenderPipelineState
    private let crowdPipeline: MTLRenderPipelineState
    private let goalNetPipeline: MTLRenderPipelineState
    private let upscalePipeline: MTLRenderPipelineState
    private let depthStateReadWrite: MTLDepthStencilState
    private let depthStateReadOnly: MTLDepthStencilState

    // Dynamic Offscreen Render Target (Base 1280 x 592). With 4x MSAA the scene renders into memoryless
    // multisample colour/depth that is resolved on-tile into offscreenColorTex, so edges (pitch lines, kits,
    // stands) stop crawling at almost no bandwidth cost on the A12 tile-based GPU.
    private let msaaSampleCount: Int
    private var lastCPUWorkSeconds: Double = 0
    private var lastGPUWorkSeconds: Double = 0
    private var offscreenColorTex: MTLTexture?
    private var offscreenMSAAColorTex: MTLTexture?
    private var offscreenDepthTex: MTLTexture?
    private var allocatedOffscreenWidth: Int = 0
    private var allocatedOffscreenHeight: Int = 0

    // Geometry Buffers
    private let athleteLODs: [GPUMeshBuffer]
    private var sceneMeshes: StadiumSceneMeshes
    private var particlePool: [PooledEffectParticle]

    // Active Match / Home Vignette State
    public weak var activeEngine: MatchEngine?
    public var latestSnapshot: InterpolatedRenderSnapshot?
    public var settings: VeloraUserSettings = .default
    public var homeVignetteClub: ClubDefinition
    public var resolvedKits: (homeOutfield: ClubKit, awayOutfield: ClubKit, homeGK: ClubKit, awayGK: ClubKit)?
    public var crowdExcitementLevel: Float = 0.25
    public var onFrameStepCallback: ((Double) -> Void)?

    private var lastFrameTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var elapsedTimeSeconds: Float = 0

    public init?(mtkView: MTKView, defaultClub: ClubDefinition) {
        guard let dev = mtkView.device ?? MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let library = dev.makeDefaultLibrary() else {
            return nil
        }
        self.device = dev
        self.commandQueue = queue
        self.homeVignetteClub = defaultClub
        self.athleteLODs = VeloraAthleteMeshBuilder.buildAthleteLODMeshes(device: dev)
        self.sceneMeshes = VeloraStadiumMeshBuilder.buildSceneMeshes(
            device: dev,
            pitch: .regulation11v11,
            homeColor: defaultClub.homeKit.primaryColor,
            awayColor: defaultClub.awayKit.primaryColor
        )
        self.particlePool = [PooledEffectParticle](repeating: PooledEffectParticle(), count: 96)

        mtkView.device = dev
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.depthStencilPixelFormat = .invalid // Upscale pass writes directly to drawable without depth!
        mtkView.preferredFramesPerSecond = 60

        // Vertex Descriptors
        let skinnedVD = MTLVertexDescriptor()
        skinnedVD.attributes[0].format = .float3;  skinnedVD.attributes[0].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.position)!;       skinnedVD.attributes[0].bufferIndex = 0
        skinnedVD.attributes[1].format = .float3;  skinnedVD.attributes[1].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.normal)!;         skinnedVD.attributes[1].bufferIndex = 0
        skinnedVD.attributes[2].format = .float2;  skinnedVD.attributes[2].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.uv)!;             skinnedVD.attributes[2].bufferIndex = 0
        skinnedVD.attributes[3].format = .ushort4; skinnedVD.attributes[3].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.boneIndices)!;    skinnedVD.attributes[3].bufferIndex = 0
        skinnedVD.attributes[4].format = .float4;  skinnedVD.attributes[4].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.boneWeights)!;    skinnedVD.attributes[4].bufferIndex = 0
        skinnedVD.attributes[5].format = .uint;    skinnedVD.attributes[5].offset = MemoryLayout<SkinnedMeshVertex>.offset(of: \.materialRegion)!; skinnedVD.attributes[5].bufferIndex = 0
        skinnedVD.layouts[0].stride = MemoryLayout<SkinnedMeshVertex>.stride

        let staticVD = MTLVertexDescriptor()
        staticVD.attributes[0].format = .float3; staticVD.attributes[0].offset = MemoryLayout<StaticWorldVertex>.offset(of: \.position)!; staticVD.attributes[0].bufferIndex = 0
        staticVD.attributes[1].format = .float3; staticVD.attributes[1].offset = MemoryLayout<StaticWorldVertex>.offset(of: \.normal)!;   staticVD.attributes[1].bufferIndex = 0
        staticVD.attributes[2].format = .float4; staticVD.attributes[2].offset = MemoryLayout<StaticWorldVertex>.offset(of: \.color)!;    staticVD.attributes[2].bufferIndex = 0
        staticVD.attributes[3].format = .float2; staticVD.attributes[3].offset = MemoryLayout<StaticWorldVertex>.offset(of: \.uv)!;       staticVD.attributes[3].bufferIndex = 0
        staticVD.layouts[0].stride = MemoryLayout<StaticWorldVertex>.stride

        let sampleCount = dev.supportsTextureSampleCount(4) ? 4 : 1
        func makeOffscreenPipe(vFunc: String, fFunc: String, vd: MTLVertexDescriptor?, alphaBlend: Bool = false) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.rasterSampleCount = sampleCount
            desc.vertexFunction = library.makeFunction(name: vFunc)
            desc.fragmentFunction = library.makeFunction(name: fFunc)
            desc.vertexDescriptor = vd
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.depthAttachmentPixelFormat = .depth32Float
            if alphaBlend {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? dev.makeRenderPipelineState(descriptor: desc)
        }

        let upDesc = MTLRenderPipelineDescriptor()
        upDesc.vertexFunction = library.makeFunction(name: "upscaleQuadVertex")
        upDesc.fragmentFunction = library.makeFunction(name: "upscaleSharpenFragment")
        upDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pAth = makeOffscreenPipe(vFunc: "athleteSkinnedVertex", fFunc: "athleteFragment", vd: skinnedVD),
              let pTurf = makeOffscreenPipe(vFunc: "staticWorldVertex", fFunc: "pitchTurfFragment", vd: staticVD),
              let pStat = makeOffscreenPipe(vFunc: "staticWorldVertex", fFunc: "staticLitFragment", vd: staticVD, alphaBlend: true),
              let pCrowd = makeOffscreenPipe(vFunc: "instancedCrowdVertex", fFunc: "staticLitFragment", vd: staticVD),
              let pNet = makeOffscreenPipe(vFunc: "goalNetDeformedVertex", fFunc: "goalNetFragment", vd: staticVD, alphaBlend: true),
              let pUp = try? dev.makeRenderPipelineState(descriptor: upDesc) else {
            return nil
        }

        self.msaaSampleCount = sampleCount
        self.athletePipeline = pAth
        self.pitchPipeline = pTurf
        self.staticLitPipeline = pStat
        self.crowdPipeline = pCrowd
        self.goalNetPipeline = pNet
        self.upscalePipeline = pUp

        let dsRW = MTLDepthStencilDescriptor()
        dsRW.depthCompareFunction = .lessEqual
        dsRW.isDepthWriteEnabled = true
        self.depthStateReadWrite = dev.makeDepthStencilState(descriptor: dsRW)!

        let dsRO = MTLDepthStencilDescriptor()
        dsRO.depthCompareFunction = .lessEqual
        dsRO.isDepthWriteEnabled = false
        self.depthStateReadOnly = dev.makeDepthStencilState(descriptor: dsRO)!

        super.init()
        ensureOffscreenTargets(width: VeloraTelemetryLogger.baseRenderWidth, height: VeloraTelemetryLogger.baseRenderHeight)
    }

    public func configureForMatch(engine: MatchEngine) {
        self.activeEngine = engine
        let kits = KitContrastChecker.resolveMatchKits(
            homeClub: engine.homeClub,
            awayClub: engine.awayClub,
            highContrast: settings.highContrastMode
        )
        self.resolvedKits = kits
        self.sceneMeshes = VeloraStadiumMeshBuilder.buildSceneMeshes(
            device: device,
            pitch: engine.pitch,
            homeColor: kits.homeOutfield.primaryColor,
            awayColor: kits.awayOutfield.primaryColor
        )
        camera.mode = .broadcastSideline
    }

    public func returnToHomeVignette(club: ClubDefinition) {
        self.activeEngine = nil
        self.latestSnapshot = nil
        self.homeVignetteClub = club
        self.camera.mode = .homeBootTighteningVignette
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func ensureOffscreenTargets(width: Int, height: Int) {
        guard width != allocatedOffscreenWidth || height != allocatedOffscreenHeight || offscreenColorTex == nil else {
            return
        }
        allocatedOffscreenWidth = width
        allocatedOffscreenHeight = height

        let cDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        cDesc.usage = [.renderTarget, .shaderRead]
        cDesc.storageMode = .private
        offscreenColorTex = device.makeTexture(descriptor: cDesc)

        let dDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        dDesc.usage = .renderTarget
        dDesc.storageMode = .memoryless // Zero DRAM bandwidth cost on Apple A12 TBDR GPU!
        if msaaSampleCount > 1 {
            dDesc.textureType = .type2DMultisample
            dDesc.sampleCount = msaaSampleCount
        }
        offscreenDepthTex = device.makeTexture(descriptor: dDesc) ?? {
            dDesc.storageMode = .private
            return device.makeTexture(descriptor: dDesc)
        }()

        if msaaSampleCount > 1 {
            let mDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            mDesc.textureType = .type2DMultisample
            mDesc.sampleCount = msaaSampleCount
            mDesc.usage = .renderTarget
            mDesc.storageMode = .memoryless
            offscreenMSAAColorTex = device.makeTexture(descriptor: mDesc) ?? {
                mDesc.storageMode = .private
                return device.makeTexture(descriptor: mDesc)
            }()
        } else {
            offscreenMSAAColorTex = nil
        }
    }

    public func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let frameWorkStart = now
        let dtDouble = min(0.1, max(0.001, now - lastFrameTimestamp))
        lastFrameTimestamp = now
        let dt = Float(dtDouble)
        elapsedTimeSeconds += dt

        let targetFPS = settings.batterySaver30FPS ? 30 : 60
        if view.preferredFramesPerSecond != targetFPS {
            view.preferredFramesPerSecond = targetFPS
        }

        // Advance simulation & UI callback before encoding GPU frame
        onFrameStepCallback?(dtDouble)

        // The quality governor is fed the previous frame's real cost (main-thread simulation + encoding, and GPU time),
        // not the vsync interval, which reads ~16.7 ms whenever the game keeps up
        telemetry.recordFrameCompleted(
            frameDurationSeconds: dtDouble,
            workSeconds: max(lastCPUWorkSeconds, lastGPUWorkSeconds),
            targetFPS: targetFPS,
            userCrowdTier: settings.crowdDensityTier,
            userShadowsEnabled: settings.shadowsEnabled
        )

        ensureOffscreenTargets(width: telemetry.currentInternalWidth, height: telemetry.currentInternalHeight)

        camera.step(
            dt: dt,
            engine: activeEngine,
            snapshot: latestSnapshot,
            reducedMotion: settings.reducedMotionMode,
            timeSeconds: elapsedTimeSeconds
        )
        if let snap = latestSnapshot {
            camera.recordReplayFrame(from: snap)
        }

        guard let colorTex = offscreenColorTex,
              let depthTex = offscreenDepthTex,
              let drawable = view.currentDrawable,
              let drawablePassDesc = view.currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            return
        }

        // --- PASS 1: 3D Stadium, Pitch, Instanced Crowd, Skinned Athletes, Ball & Deformed Nets at Dynamic Internal Resolution ---
        let pass1 = MTLRenderPassDescriptor()
        if msaaSampleCount > 1, let msaaTex = offscreenMSAAColorTex {
            pass1.colorAttachments[0].texture = msaaTex
            pass1.colorAttachments[0].resolveTexture = colorTex
            pass1.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass1.colorAttachments[0].texture = colorTex
            pass1.colorAttachments[0].storeAction = .store
        }
        pass1.colorAttachments[0].loadAction = .clear
        pass1.colorAttachments[0].clearColor = clearSkyColor(for: activeEngine?.weather ?? settings.weather)
        pass1.depthAttachment.texture = depthTex
        pass1.depthAttachment.loadAction = .clear
        pass1.depthAttachment.storeAction = .dontCare
        pass1.depthAttachment.clearDepth = 1.0

        let aspect = Float(allocatedOffscreenWidth) / Float(max(1, allocatedOffscreenHeight))
        var frameUni = buildFrameUniforms(aspect: aspect)

        if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass1) {
            enc.setCullMode(.none)
            enc.setDepthStencilState(depthStateReadWrite)

            // 1A. Pitch Turf + SDF Chalk Lines + Contact Shadows
            enc.setRenderPipelineState(pitchPipeline)
            var ident = matrix_identity_float4x4
            enc.setVertexBuffer(sceneMeshes.pitchMesh.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
            enc.setVertexBytes(&ident, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            enc.setFragmentBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.pitchMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.pitchMesh.indexBuffer, indexBufferOffset: 0)

            // 1B. Stadium Architecture & Floodlight Masts
            enc.setRenderPipelineState(staticLitPipeline)
            enc.setVertexBuffer(sceneMeshes.stadiumArchitectureMesh.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
            enc.setVertexBytes(&ident, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            enc.setFragmentBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.stadiumArchitectureMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.stadiumArchitectureMesh.indexBuffer, indexBufferOffset: 0)

            // 1C. GPU-Instanced Animated Crowd (Scaled dynamically by telemetry.dynamicCrowdFraction!)
            let activeCrowdCount = Int(Float(sceneMeshes.totalCrowdInstances) * telemetry.dynamicCrowdFraction)
            if activeCrowdCount > 0 {
                enc.setRenderPipelineState(crowdPipeline)
                enc.setVertexBuffer(sceneMeshes.spectatorUnitMesh.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
                enc.setVertexBuffer(sceneMeshes.crowdInstanceBuffer, offset: 0, index: 2)
                enc.setFragmentBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
                enc.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: sceneMeshes.spectatorUnitMesh.indexCount,
                    indexType: .uint32,
                    indexBuffer: sceneMeshes.spectatorUnitMesh.indexBuffer,
                    indexBufferOffset: 0,
                    instanceCount: activeCrowdCount
                )
            }

            // 1D. Goalposts & Crossbars
            enc.setRenderPipelineState(staticLitPipeline)
            enc.setVertexBuffer(sceneMeshes.goalFramesMesh.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&ident, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.goalFramesMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.goalFramesMesh.indexBuffer, indexBufferOffset: 0)

            // 1E. 4-Bone GPU-Skinned Athletes (with 3-Tier Distance LOD!)
            encodeSkinnedAthletes(encoder: enc, frameUni: &frameUni)

            // 1F. 3D Match Ball
            encodeMatchBall(encoder: enc, frameUni: &frameUni)

            // 1G. Locally Deformed Left & Right Goal Nets
            encodeDeformedGoalNets(encoder: enc, frameUni: &frameUni)

            // 1H. Slow-Motion Debug 3D Contact Markers, Cushion Drill Timing Ring & Pooled Rain Streaks
            encodeDebugMarkersAndWeatherParticles(encoder: enc, frameUni: &frameUni, dt: dt)

            enc.endEncoding()
        }

        // --- PASS 2: Contrast-Adaptive Sharpening Upscale to Native iPhone XS Max Retina Drawable ---
        drawablePassDesc.colorAttachments[0].loadAction = .dontCare
        drawablePassDesc.colorAttachments[0].storeAction = .store
        if let upEnc = cmdBuf.makeRenderCommandEncoder(descriptor: drawablePassDesc) {
            upEnc.setRenderPipelineState(upscalePipeline)
            upEnc.setFragmentTexture(colorTex, index: 0)
            upEnc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            upEnc.endEncoding()
        }

        lastCPUWorkSeconds = CACurrentMediaTime() - frameWorkStart
        cmdBuf.addCompletedHandler { [weak self] completed in
            let gpuSeconds = max(0, completed.gpuEndTime - completed.gpuStartTime)
            DispatchQueue.main.async { self?.lastGPUWorkSeconds = gpuSeconds }
        }
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    // MARK: - Scene Encoding Helpers

    private func clearSkyColor(for weather: PitchWeather) -> MTLClearColor {
        switch weather {
        case .floodlitClear: return MTLClearColor(red: 0.032, green: 0.056, blue: 0.115, alpha: 1.0)
        case .goldenDusk:    return MTLClearColor(red: 0.145, green: 0.095, blue: 0.135, alpha: 1.0)
        case .overcastRain:  return MTLClearColor(red: 0.055, green: 0.072, blue: 0.102, alpha: 1.0)
        }
    }

    private func buildFrameUniforms(aspect: Float) -> FrameUniformsGPU {
        let weather = activeEngine?.weather ?? settings.weather
        let pitch = activeEngine?.pitch ?? .regulation11v11
        let vp = camera.viewProjectionMatrix(aspect: aspect)
        let rain: Float = (weather == .overcastRain) ? 1.0 : 0.0

        let lightCol: SIMD3<Float>
        let skyAmb: SIMD3<Float>
        switch weather {
        case .floodlitClear:
            lightCol = SIMD3<Float>(0.98, 0.96, 0.92)
            skyAmb   = SIMD3<Float>(0.16, 0.24, 0.38)
        case .goldenDusk:
            lightCol = SIMD3<Float>(1.02, 0.84, 0.66)
            skyAmb   = SIMD3<Float>(0.32, 0.24, 0.34)
        case .overcastRain:
            lightCol = SIMD3<Float>(0.84, 0.89, 0.96)
            skyAmb   = SIMD3<Float>(0.20, 0.25, 0.32)
        }

        let ballPos: Vec3 = {
            if camera.isPlayingInstantReplay, !camera.replayFrames.isEmpty {
                return camera.replayFrames[min(camera.replayPlaybackCursor, camera.replayFrames.count - 1)].ballPosition
            }
            return latestSnapshot?.ballPosition ?? Vec3(0.48, 0.24, BallState.radius)
        }()

        var shadows = [SIMD4<Float>](repeating: .zero, count: 24)
        if let snap = latestSnapshot, telemetry.dynamicShadowActiveCount > 0 {
            let limit = min(22, min(snap.athletes.count, telemetry.dynamicShadowActiveCount))
            for i in 0..<limit {
                let p = snap.athletes[i].position
                shadows[i] = SIMD4<Float>(p.x, p.y, p.z, 1.0)
            }
        } else if activeEngine == nil {
            shadows[0] = SIMD4<Float>(0, 0, 0, 1.0)
        }

        return FrameUniformsGPU(
            viewProjMatrix: vp,
            cameraWorldPos: SIMD4<Float>(camera.eyePosition.x, camera.eyePosition.y, camera.eyePosition.z, elapsedTimeSeconds),
            floodlightDir: SIMD4<Float>(simd_normalize(SIMD3<Float>(0.36, -0.44, 0.82)), rain),
            floodlightColor: SIMD4<Float>(lightCol, crowdExcitementLevel),
            ambientSkyColor: SIMD4<Float>(skyAmb, pitch.halfLength),
            ambientTurfColor: SIMD4<Float>(0.09, 0.22, 0.11, pitch.halfWidth),
            ballWorldShadow: SIMD4<Float>(ballPos.x, ballPos.y, ballPos.z, BallState.radius),
            athleteShadowPositions: (
                shadows[0],  shadows[1],  shadows[2],  shadows[3],
                shadows[4],  shadows[5],  shadows[6],  shadows[7],
                shadows[8],  shadows[9],  shadows[10], shadows[11],
                shadows[12], shadows[13], shadows[14], shadows[15],
                shadows[16], shadows[17], shadows[18], shadows[19],
                shadows[20], shadows[21], shadows[22], shadows[23]
            )
        )
    }

    private func encodeSkinnedAthletes(encoder: MTLRenderCommandEncoder, frameUni: inout FrameUniformsGPU) {
        encoder.setRenderPipelineState(athletePipeline)
        encoder.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
        encoder.setFragmentBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)

        // Home Screen 3D Vignette: Render hero player kneeling on floodlit turf tightening boot!
        if activeEngine == nil {
            let hero = homeVignetteClub.roster.first { $0.shirtNumber == 10 } ?? homeVignetteClub.roster[0]
            let neutralPose = AthletePose.neutral(at: .zero, yaw: -0.65, height: hero.heightMeters)
            let bones = VeloraSkinningPalette.computeBoneMatrices(
                pose: neutralPose,
                hipYaw: -0.65,
                heightMeters: hero.heightMeters,
                build: hero.buildType,
                bootTighteningOverride: elapsedTimeSeconds
            )
            var uni = makeAthleteUniforms(definition: hero, kit: homeVignetteClub.homeKit, bones: bones, lodTier: 0, isCursor: false)
            let lod0 = athleteLODs[0]
            encoder.setVertexBuffer(lod0.vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uni, length: MemoryLayout<AthleteUniformsGPU>.stride, index: 2)
            encoder.setFragmentBytes(&uni, length: MemoryLayout<AthleteUniformsGPU>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: lod0.indexCount, indexType: .uint32, indexBuffer: lod0.indexBuffer, indexBufferOffset: 0)
            return
        }

        let athletesToDraw: [InterpolatedAthleteRenderState]
        if camera.isPlayingInstantReplay, !camera.replayFrames.isEmpty {
            athletesToDraw = camera.replayFrames[min(camera.replayPlaybackCursor, camera.replayFrames.count - 1)].athletes
        } else if let snap = latestSnapshot {
            athletesToDraw = snap.athletes
        } else {
            return
        }

        let kits = resolvedKits ?? KitContrastChecker.resolveMatchKits(homeClub: homeVignetteClub, awayClub: homeVignetteClub)
        let cursorIdx = activeEngine?.controlledAthleteIndex[0] ?? -1

        for a in athletesToDraw {
            // Distance-based 3-Tier LOD selection!
            let distCam = a.position.distance(to: camera.eyePosition)
            let lodTier: Int = (distCam < 18.0) ? 0 : ((distCam < 44.0) ? 1 : 2)
            let mesh = athleteLODs[lodTier]

            let kit: ClubKit
            if a.definition.primaryPosition == .goalkeeper {
                kit = (a.teamIndex == 0) ? kits.homeGK : kits.awayGK
            } else {
                kit = (a.teamIndex == 0) ? kits.homeOutfield : kits.awayOutfield
            }

            let bones = VeloraSkinningPalette.computeBoneMatrices(
                pose: a.pose,
                hipYaw: a.hipYaw,
                heightMeters: a.definition.heightMeters,
                build: a.definition.buildType
            )
            var uni = makeAthleteUniforms(definition: a.definition, kit: kit, bones: bones, lodTier: UInt32(lodTier), isCursor: a.index == cursorIdx)
            encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uni, length: MemoryLayout<AthleteUniformsGPU>.stride, index: 2)
            encoder.setFragmentBytes(&uni, length: MemoryLayout<AthleteUniformsGPU>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indexBuffer, indexBufferOffset: 0)
        }
    }

    private func makeAthleteUniforms(
        definition: PlayerDefinition,
        kit: ClubKit,
        bones: [simd_float4x4],
        lodTier: UInt32,
        isCursor: Bool
    ) -> AthleteUniformsGPU {
        let skin = VeloraSkinningPalette.skinTones[abs(definition.skinToneIndex) % VeloraSkinningPalette.skinTones.count]
        let patIndex: UInt32 = {
            switch kit.pattern {
            case .solid: return 0
            case .verticalStripes: return 1
            case .diagonalSash: return 2
            case .chestBand: return 3
            case .halves: return 4
            case .pinstripes: return 5
            }
        }()

        return AthleteUniformsGPU(
            boneMatrices: (
                bones[0],  bones[1],  bones[2],  bones[3],
                bones[4],  bones[5],  bones[6],  bones[7],
                bones[8],  bones[9],  bones[10], bones[11],
                bones[12], bones[13], bones[14], bones[15],
                bones[16], bones[17], bones[18]
            ),
            skinColor: skin,
            shirtPrimaryColor: VeloraSkinningPalette.simdColor(kit.primaryColor),
            shirtSecondaryColor: VeloraSkinningPalette.simdColor(kit.secondaryColor),
            shortsColor: VeloraSkinningPalette.simdColor(kit.shortsColor),
            socksColor: VeloraSkinningPalette.simdColor(kit.socksColor),
            bootColor: VeloraSkinningPalette.simdColor(RGBColor(hex: definition.bootColorHex)),
            hairColor: VeloraSkinningPalette.simdColor(RGBColor(hex: definition.hairColorHex)),
            kitMeta: SIMD4<UInt32>(patIndex, UInt32(definition.shirtNumber), isCursor ? 1 : 0, lodTier),
            faceMeta: Self.faceMeta(for: definition)
        )
    }

    /// Per-player look for the procedural head shader: hairstyle from the roster, plus a stable beard choice and
    /// seed hashed from the player id (FNV-1a), so the same player always looks the same.
    private static func faceMeta(for definition: PlayerDefinition) -> SIMD4<UInt32> {
        let style = UInt32(HairStyleType.allCases.firstIndex(of: definition.hairStyle) ?? 0)
        var hash: UInt32 = 2_166_136_261
        for byte in definition.id.utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        let beardRoll = hash % 10
        let facialHair: UInt32 = beardRoll < 5 ? 0 : (beardRoll < 8 ? 1 : 2)
        return SIMD4<UInt32>(style, facialHair, (hash >> 8) & 0xFF, 0)
    }

    private func encodeMatchBall(encoder: MTLRenderCommandEncoder, frameUni: inout FrameUniformsGPU) {
        let ballPos: Vec3
        let ballRot: Quat
        if camera.isPlayingInstantReplay, !camera.replayFrames.isEmpty {
            let f = camera.replayFrames[min(camera.replayPlaybackCursor, camera.replayFrames.count - 1)]
            ballPos = f.ballPosition
            ballRot = f.ballOrientation
        } else if let snap = latestSnapshot {
            ballPos = snap.ballPosition
            ballRot = snap.ballOrientation
        } else {
            ballPos = Vec3(0.48, 0.24, BallState.radius)
            ballRot = .identity
        }

        let m = Mat4.trs(translation: ballPos, rotation: ballRot)
        var ballMat = simd_float4x4(
            SIMD4<Float>(m.m[0],  m.m[1],  m.m[2],  m.m[3]),
            SIMD4<Float>(m.m[4],  m.m[5],  m.m[6],  m.m[7]),
            SIMD4<Float>(m.m[8],  m.m[9],  m.m[10], m.m[11]),
            SIMD4<Float>(m.m[12], m.m[13], m.m[14], m.m[15])
        )
        encoder.setRenderPipelineState(staticLitPipeline)
        encoder.setVertexBuffer(sceneMeshes.ballMesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)
        encoder.setVertexBytes(&ballMat, length: MemoryLayout<simd_float4x4>.stride, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.ballMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.ballMesh.indexBuffer, indexBufferOffset: 0)
    }

    private func encodeDeformedGoalNets(encoder: MTLRenderCommandEncoder, frameUni: inout FrameUniformsGPU) {
        let pitch = activeEngine?.pitch ?? .regulation11v11
        encoder.setRenderPipelineState(goalNetPipeline)
        encoder.setDepthStencilState(depthStateReadOnly)
        encoder.setVertexBuffer(sceneMeshes.unitGoalNetMesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)

        for signX: Float in [-1.0, 1.0] {
            let netSim = (signX > 0) ? (activeEngine?.rightGoalNet ?? NetPatchSimulator()) : (activeEngine?.leftGoalNet ?? NetPatchSimulator())
            let d = netSim.displacements
            let model = simd_float4x4(
                SIMD4<Float>(signX, 0, 0, 0),
                SIMD4<Float>(0, 1, 0, 0),
                SIMD4<Float>(0, 0, 1, 0),
                SIMD4<Float>(signX * pitch.halfLength, 0, 0, 1)
            )
            var netUni = GoalNetUniformsGPU(
                modelMatrix: model,
                displacements: (
                    d[0],  d[1],  d[2],  d[3],  d[4],  d[5],  d[6],  d[7],  d[8],
                    d[9],  d[10], d[11], d[12], d[13], d[14], d[15], d[16], d[17],
                    d[18], d[19], d[20], d[21], d[22], d[23], d[24], d[25], d[26],
                    d[27], d[28], d[29], d[30], d[31], d[32], d[33], d[34], d[35],
                    d[36], d[37], d[38], d[39], d[40], d[41], d[42], d[43], d[44],
                    d[45], d[46], d[47], d[48], d[49], d[50], d[51], d[52], d[53]
                ),
                outwardSignX: signX
            )
            encoder.setVertexBytes(&netUni, length: MemoryLayout<GoalNetUniformsGPU>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.unitGoalNetMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.unitGoalNetMesh.indexBuffer, indexBufferOffset: 0)
        }
        encoder.setDepthStencilState(depthStateReadWrite)
    }

    private func encodeDebugMarkersAndWeatherParticles(
        encoder: MTLRenderCommandEncoder,
        frameUni: inout FrameUniformsGPU,
        dt: Float
    ) {
        encoder.setRenderPipelineState(staticLitPipeline)
        encoder.setVertexBuffer(sceneMeshes.markerCubeMesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&frameUni, length: MemoryLayout<FrameUniformsGPU>.stride, index: 1)

        // 1. Controlled Player Turf Cursor Ring + Cushion Turn Drill Reception Timing Ring!
        if let eng = activeEngine, let snap = latestSnapshot {
            let cursorIdx = eng.controlledAthleteIndex[0]
            if snap.athletes.indices.contains(cursorIdx) {
                let p = snap.athletes[cursorIdx].position
                var cursorMat = simd_float4x4(
                    SIMD4<Float>(0.92, 0, 0, 0),
                    SIMD4<Float>(0, 0.92, 0, 0),
                    SIMD4<Float>(0, 0, 0.015, 0),
                    SIMD4<Float>(p.x, p.y, 0.012, 1)
                )
                encoder.setVertexBytes(&cursorMat, length: MemoryLayout<simd_float4x4>.stride, index: 2)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.markerCubeMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.markerCubeMesh.indexBuffer, indexBufferOffset: 0)

                // Cushion Turn Drill Timing Aid Ring (strictly nil in real matches!)
                if let eta = eng.drillState.receptionTimingAidETA {
                    let ringRadius = max(0.35, min(2.6, eta * 2.4))
                    var ringMat = simd_float4x4(
                        SIMD4<Float>(ringRadius, 0, 0, 0),
                        SIMD4<Float>(0, ringRadius, 0, 0),
                        SIMD4<Float>(0, 0, 0.02, 0),
                        SIMD4<Float>(p.x, p.y, 0.022, 1)
                    )
                    encoder.setVertexBytes(&ringMat, length: MemoryLayout<simd_float4x4>.stride, index: 2)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.markerCubeMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.markerCubeMesh.indexBuffer, indexBufferOffset: 0)
                }
            }

            // 2. 3D Contact & Impulse Markers when Slow-Mo Debug Camera is active!
            if camera.mode == .slowMoDebugOrbit || eng.debugMarkersEnabled {
                let recent = eng.recentContactMarkers.suffix(camera.mode == .slowMoDebugOrbit ? 36 : 10)
                for m in recent {
                    let scale: Float = (m.kind == .plantedFootIK) ? 0.14 : 0.18
                    var mMat = simd_float4x4(
                        SIMD4<Float>(scale, 0, 0, 0),
                        SIMD4<Float>(0, scale, 0, 0),
                        SIMD4<Float>(0, 0, scale, 0),
                        SIMD4<Float>(m.position.x, m.position.y, max(0.06, m.position.z), 1)
                    )
                    encoder.setVertexBytes(&mMat, length: MemoryLayout<simd_float4x4>.stride, index: 2)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.markerCubeMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.markerCubeMesh.indexBuffer, indexBufferOffset: 0)
                }
            }
        }

        // 3. Pooled Rain Streaks around camera frustum when Overcast Rain is selected (Zero heap allocations!)
        let isRain = (activeEngine?.weather ?? settings.weather) == .overcastRain
        guard isRain else { return }
        let camCenter = SIMD3<Float>(camera.lookTarget.x, camera.lookTarget.y, 0)
        for idx in particlePool.indices {
            if particlePool[idx].lifeRemaining <= 0 {
                let rx = Float((idx * 37) % 28) - 14.0
                let ry = Float((idx * 53) % 20) - 10.0
                particlePool[idx].position = camCenter + SIMD3<Float>(rx, ry, 9.5 + Float(idx % 6))
                particlePool[idx].velocity = SIMD3<Float>(-1.8, -0.8, -19.5)
                particlePool[idx].lifeRemaining = 0.55
            } else {
                particlePool[idx].position += particlePool[idx].velocity * dt
                particlePool[idx].lifeRemaining -= dt
            }
            let p = particlePool[idx].position
            var pMat = simd_float4x4(
                SIMD4<Float>(0.018, 0, 0, 0),
                SIMD4<Float>(0, 0.018, 0, 0),
                SIMD4<Float>(0, 0, 0.42, 0),
                SIMD4<Float>(p.x, p.y, max(0.1, p.z), 1)
            )
            encoder.setVertexBytes(&pMat, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: sceneMeshes.markerCubeMesh.indexCount, indexType: .uint32, indexBuffer: sceneMeshes.markerCubeMesh.indexBuffer, indexBufferOffset: 0)
        }
    }
}
#endif
