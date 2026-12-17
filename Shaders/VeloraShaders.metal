#include <metal_stdlib>
using namespace metal;

// MARK: - Shared CPU/GPU Uniform Structures

struct FrameUniforms {
    float4x4 viewProjMatrix;
    float4   cameraWorldPos;        // xyz = pos, w = timeSeconds
    float4   floodlightDir;         // xyz = normalized light dir, w = rainIntensity (0..1)
    float4   floodlightColor;       // rgb = light color, w = crowdExcitement (0..1)
    float4   ambientSkyColor;       // rgb = sky fill, w = pitchHalfLength (52.5)
    float4   ambientTurfColor;      // rgb = turf bounce, w = pitchHalfWidth (34.0)
    float4   ballWorldShadow;       // xyz = ball pos, w = ballRadius (0.11)
    float4   athleteShadowPositions[24]; // xy = world ground pos, z = foot/jump height, w = active (1 or 0)
};

// Material regions on rigged athlete mesh
constant uint MAT_SKIN            = 0;
constant uint MAT_SHIRT_PRIMARY   = 1;
constant uint MAT_SHIRT_SECONDARY = 2;
constant uint MAT_SHORTS          = 3;
constant uint MAT_SOCKS           = 4;
constant uint MAT_BOOTS           = 5;
constant uint MAT_HAIR            = 6;
constant uint MAT_FACE_DETAIL     = 7;

struct SkinnedVertexIn {
    float3  position       [[attribute(0)]];
    float3  normal         [[attribute(1)]];
    float2  uv             [[attribute(2)]];
    ushort4 boneIndices    [[attribute(3)]];
    float4  boneWeights    [[attribute(4)]];
    uint    materialRegion [[attribute(5)]];
};

struct AthleteUniforms {
    float4x4 boneMatrices[19];
    float4   skinColor;
    float4   shirtPrimaryColor;
    float4   shirtSecondaryColor;
    float4   shortsColor;
    float4   socksColor;
    float4   bootColor;
    float4   hairColor;
    uint4    kitMeta; // x = patternStyle (0..5), y = shirtNumber, z = isControlledCursor, w = lodTier
};

struct SkinnedVertexOut {
    float4 clipPos        [[position]];
    float3 worldPos;
    float3 worldNormal;
    float2 uv;
    uint   materialRegion [[flat]];
};

// MARK: - 1. 4-Bone GPU Vertex Skinning & Semi-Realistic Athlete Material Shader

vertex SkinnedVertexOut athleteSkinnedVertex(
    SkinnedVertexIn in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant AthleteUniforms& athlete [[buffer(2)]]
) {
    float4 localPos = float4(in.position, 1.0);
    float3 localNrm = in.normal;

    float4 skinnedPos = float4(0.0);
    float3 skinnedNrm = float3(0.0);

    for (uint i = 0; i < 4; ++i) {
        float w = in.boneWeights[i];
        if (w > 0.0001) {
            uint bIdx = min(uint(in.boneIndices[i]), 18u);
            float4x4 bm = athlete.boneMatrices[bIdx];
            skinnedPos += (bm * localPos) * w;
            float3x3 rotMat = float3x3(bm[0].xyz, bm[1].xyz, bm[2].xyz);
            skinnedNrm += (rotMat * localNrm) * w;
        }
    }

    SkinnedVertexOut out;
    out.worldPos = skinnedPos.xyz;
    out.worldNormal = normalize(skinnedNrm + float3(0.0, 0.0, 1e-5));
    out.uv = in.uv;
    out.materialRegion = in.materialRegion;
    out.clipPos = frame.viewProjMatrix * float4(out.worldPos, 1.0);
    return out;
}

static float evaluateKitPatternMask(uint pattern, float2 uv) {
    switch (pattern) {
        case 1: // verticalStripes
            return step(0.5, fract(uv.x * 5.0));
        case 2: // diagonalSash
            return smoothstep(0.08, 0.06, abs((uv.x + uv.y) - 1.0));
        case 3: // chestBand
            return (uv.y > 0.46 && uv.y < 0.66) ? 1.0 : 0.0;
        case 4: // halves
            return step(0.5, uv.x);
        case 5: // pinstripes
            return step(0.88, fract(uv.x * 11.0));
        default: // solid
            return 0.0;
    }
}

fragment float4 athleteFragment(
    SkinnedVertexOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant AthleteUniforms& athlete [[buffer(2)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 V = normalize(frame.cameraWorldPos.xyz - in.worldPos);
    float3 L = normalize(frame.floodlightDir.xyz);
    float3 H = normalize(L + V);

    float3 albedo = athlete.shirtPrimaryColor.rgb;
    float roughness = 0.72;
    float specStrength = 0.08;
    float wrapSubsurface = 0.0;

    if (in.materialRegion == MAT_SKIN) {
        albedo = athlete.skinColor.rgb;
        // Restrained natural skin highlight & warm wrap lighting
        roughness = mix(0.56, 0.38, frame.floodlightDir.w);
        specStrength = 0.11;
        wrapSubsurface = 0.18;
    } else if (in.materialRegion == MAT_SHIRT_PRIMARY || in.materialRegion == MAT_SHIRT_SECONDARY) {
        float patMask = evaluateKitPatternMask(athlete.kitMeta.x, in.uv);
        if (in.materialRegion == MAT_SHIRT_SECONDARY) patMask = 1.0;
        albedo = mix(athlete.shirtPrimaryColor.rgb, athlete.shirtSecondaryColor.rgb, patMask);

        // Subtle procedural cloth micro-weave normal perturbation
        if (athlete.kitMeta.w == 0) {
            float weaveU = sin(in.uv.x * 240.0) * 0.035;
            float weaveV = cos(in.uv.y * 240.0) * 0.035;
            N = normalize(N + float3(weaveU, weaveV, 0.0));
        }
        roughness = 0.84;
        specStrength = 0.04;
    } else if (in.materialRegion == MAT_SHORTS) {
        albedo = athlete.shortsColor.rgb;
        roughness = 0.82;
        specStrength = 0.04;
    } else if (in.materialRegion == MAT_SOCKS) {
        albedo = athlete.socksColor.rgb;
        roughness = 0.85;
        specStrength = 0.03;
    } else if (in.materialRegion == MAT_BOOTS) {
        albedo = athlete.bootColor.rgb;
        roughness = 0.28;
        specStrength = 0.32;
    } else if (in.materialRegion == MAT_HAIR) {
        albedo = athlete.hairColor.rgb;
        roughness = 0.65;
        specStrength = 0.12;
    } else if (in.materialRegion == MAT_FACE_DETAIL) {
        albedo = float3(0.09, 0.08, 0.08);
        roughness = 0.35;
        specStrength = 0.18;
    }

    // Dual-hemisphere stadium baked ambient (sky + green turf bounce) + primary & opposing floodlights
    float hemi = N.z * 0.5 + 0.5;
    float3 ambient = mix(frame.ambientTurfColor.rgb, frame.ambientSkyColor.rgb, hemi);

    float NdotL1 = max(0.0, (dot(N, L) + wrapSubsurface) / (1.0 + wrapSubsurface));
    float3 L2 = normalize(float3(-L.x, -L.y, L.z * 0.85)); // Opposite stand floodlights
    float NdotL2 = max(0.0, dot(N, L2)) * 0.42;

    float shininess = max(4.0, (2.0 / max(0.04, roughness * roughness)) - 2.0);
    float spec = pow(max(0.0, dot(N, H)), shininess) * specStrength;
    // Rim stadium backlight for broadcast silhouette separation against dark stands
    float fresnelRim = pow(1.0 - max(0.0, dot(N, V)), 3.5) * 0.14;

    float groundAO = smoothstep(0.0, 0.38, in.worldPos.z) * 0.35 + 0.65;
    float3 lit = albedo * (ambient * 0.62 + frame.floodlightColor.rgb * (NdotL1 * 0.85 + NdotL2)) * groundAO
               + frame.floodlightColor.rgb * (spec + fresnelRim);

    return float4(lit, 1.0);
}

// MARK: - 2. Stadium Pitch Grass, Regulation SDF Markings & Contact Shadows Shader

struct StaticMeshVertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float4 color    [[attribute(2)]];
    float2 uv       [[attribute(3)]];
};

struct StaticMeshVertexOut {
    float4 clipPos [[position]];
    float3 worldPos;
    float3 worldNormal;
    float4 color;
    float2 uv;
};

vertex StaticMeshVertexOut staticWorldVertex(
    StaticMeshVertexIn in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant float4x4& modelMatrix [[buffer(2)]]
) {
    StaticMeshVertexOut out;
    float4 wp = modelMatrix * float4(in.position, 1.0);
    out.worldPos = wp.xyz;
    float3x3 nMat = float3x3(modelMatrix[0].xyz, modelMatrix[1].xyz, modelMatrix[2].xyz);
    out.worldNormal = normalize(nMat * in.normal + float3(0, 0, 1e-5));
    out.color = in.color;
    out.uv = in.uv;
    out.clipPos = frame.viewProjMatrix * wp;
    return out;
}

static float pitchLineSDF(float2 p, float halfL, float halfW) {
    float d = 1e5;
    // Outer touchlines & goal lines
    float2 boxDist = abs(p) - float2(halfL, halfW);
    float outerBorder = abs(max(boxDist.x, boxDist.y));
    if (abs(p.x) <= halfL + 0.25 && abs(p.y) <= halfW + 0.25) {
        d = min(d, outerBorder);
    }
    // Halfway line
    if (abs(p.y) <= halfW) {
        d = min(d, abs(p.x));
    }
    // Center circle (9.15 m) & center spot
    d = min(d, abs(length(p) - 9.15));
    d = min(d, max(0.0, length(p) - 0.14));

    // Both ends: Penalty Area (16.5 x 40.32 m), Goal Area (5.5 x 18.32 m), Penalty Spot (11.0 m) & Arc (9.15 m)
    float apx = abs(p.x);
    float apy = abs(p.y);

    if (halfL > 40.0) {
        // 16.5m box front line & side lines
        if (apy <= 20.16) d = min(d, abs(apx - (halfL - 16.5)));
        if (apx >= (halfL - 16.5) && apx <= halfL) d = min(d, abs(apy - 20.16));

        // 5.5m goal area
        if (apy <= 9.16) d = min(d, abs(apx - (halfL - 5.5)));
        if (apx >= (halfL - 5.5) && apx <= halfL) d = min(d, abs(apy - 9.16));

        // Penalty spot & D-arc outside penalty box
        float2 penSpot = float2(halfL - 11.0, 0.0);
        float2 localP = float2(apx, apy);
        d = min(d, max(0.0, length(localP - penSpot) - 0.12));
        if (apx < (halfL - 16.5)) {
            d = min(d, abs(length(localP - penSpot) - 9.15));
        }

        // Corner 1m quarter-circles
        float2 corner = float2(halfL, halfW);
        if (apx <= halfL && apy <= halfW) {
            d = min(d, abs(length(localP - corner) - 1.0));
        }
    }
    return d;
}

fragment float4 pitchTurfFragment(
    StaticMeshVertexOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    float2 p = in.worldPos.xy;
    float halfL = frame.ambientSkyColor.w;
    float halfW = frame.ambientTurfColor.w;

    // Alternating 5.25 m mowed stadium grass stripes (longitudinal + subtle cross-cut)
    float stripeX = smoothstep(-0.08, 0.08, sin((p.x / 5.25) * 3.14159265));
    float stripeY = smoothstep(-0.15, 0.15, sin((p.y / 5.66) * 3.14159265));
    float3 deepGrass  = float3(0.082, 0.255, 0.115);
    float3 brightGrass = float3(0.122, 0.335, 0.148);
    float3 turfColor = mix(deepGrass, brightGrass, stripeX * 0.78 + stripeY * 0.22);

    // High-frequency procedural grass blade micro-texture (fades smoothly with distance to prevent aliasing)
    float camDist = length(frame.cameraWorldPos.xyz - in.worldPos);
    float microFade = 1.0 - smoothstep(14.0, 52.0, camDist);
    float grain = fract(sin(dot(floor(p * 26.0), float2(12.9898, 78.233))) * 43758.5453);
    turfColor *= (1.0 + (grain - 0.5) * 0.12 * microFade);

    // Crisp anti-aliased white chalk pitch lines (0.06m half-width = 12 cm FIFA line width)
    float sdf = pitchLineSDF(p, halfL, halfW);
    float aa = max(0.015, fwidth(sdf));
    float lineMask = 1.0 - smoothstep(0.06 - aa, 0.06 + aa, sdf);
    float3 chalkWhite = float3(0.94, 0.93, 0.90);
    turfColor = mix(turfColor, chalkWhite, lineMask * 0.92);

    // Soft Projected Contact Shadows (Ball + 22 Athletes — fast analytical AO on A12 GPU!)
    float shadowFactor = 1.0;
    float2 bDelta = p - frame.ballWorldShadow.xy;
    float bHeight = max(0.0, frame.ballWorldShadow.z - frame.ballWorldShadow.w);
    float bRadius = 0.15 + bHeight * 0.16;
    float bAtten = exp(-dot(bDelta, bDelta) / (bRadius * bRadius)) * (0.58 / (1.0 + bHeight * 0.9));
    shadowFactor *= (1.0 - bAtten);

    for (uint i = 0; i < 22; ++i) {
        float4 aShadow = frame.athleteShadowPositions[i];
        if (aShadow.w > 0.5) {
            float2 d = p - aShadow.xy;
            // Slightly elongated floodlight dual-lobe contact shadow
            float distSq = dot(d, d);
            if (distSq < 1.85) {
                float s = exp(-distSq / 0.24) * (0.48 / (1.0 + aShadow.z * 0.8));
                shadowFactor *= (1.0 - s);
            }
        }
    }

    // Baked stadium floodlight pool vignette (brightest across playing rectangle, falling off toward outer apron)
    float2 normP = p / float2(max(1.0, halfL + 8.0), max(1.0, halfW + 8.0));
    float stadiumPool = 1.05 - 0.22 * clamp(dot(normP, normP), 0.0, 1.4);

    // Wet rain pitch specular sheen
    float3 V = normalize(frame.cameraWorldPos.xyz - in.worldPos);
    float3 L = normalize(frame.floodlightDir.xyz);
    float3 H = normalize(L + V);
    float rainSpec = pow(max(0.0, H.z), 42.0) * 0.24 * frame.floodlightDir.w;

    float3 finalRGB = turfColor * (frame.floodlightColor.rgb * 0.84 + frame.ambientSkyColor.rgb * 0.28)
                    * shadowFactor * stadiumPool + frame.floodlightColor.rgb * rainSpec;
    return float4(finalRGB, 1.0);
}

fragment float4 staticLitFragment(
    StaticMeshVertexOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 L = normalize(frame.floodlightDir.xyz);
    float ndotl = max(0.18, dot(N, L) * 0.65 + 0.35);
    // Support emissive floodlight panels via alpha > 1.5 convention or bright color
    if (in.color.a < 0.99) {
        return in.color;
    }
    float3 lit = in.color.rgb * (frame.ambientSkyColor.rgb * 0.45 + frame.floodlightColor.rgb * ndotl);
    return float4(lit, 1.0);
}

// MARK: - 3. GPU-Instanced Stadium Crowd & Animated Stands Shader

struct CrowdInstanceData {
    float4 positionAndPhase; // xyz = seat base pos, w = random anim phase
    float4 clubColor;        // rgb = supporter scarf/shirt color, w = scale
};

vertex StaticMeshVertexOut instancedCrowdVertex(
    StaticMeshVertexIn in [[stage_in]],
    uint instanceID [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant CrowdInstanceData* instances [[buffer(2)]]
) {
    CrowdInstanceData inst = instances[instanceID];
    float t = frame.cameraWorldPos.w;
    float excitement = frame.floodlightColor.w;
    float bounceFreq = mix(2.2, 6.8, excitement);
    float bounceAmp  = mix(0.03, 0.24, excitement);
    float jumpZ = max(0.0, sin(t * bounceFreq + inst.positionAndPhase.w)) * bounceAmp;

    float3 worldPos = inst.positionAndPhase.xyz + in.position * inst.clubColor.w + float3(0.0, 0.0, jumpZ);
    StaticMeshVertexOut out;
    out.worldPos = worldPos;
    out.worldNormal = in.normal;
    out.color = float4(inst.clubColor.rgb * in.color.rgb, 1.0);
    out.uv = in.uv;
    out.clipPos = frame.viewProjMatrix * float4(worldPos, 1.0);
    return out;
}

// MARK: - 4. Local Deformed Goal-Net Shader (Samples 9x6 NetPatchSimulator Displacements)

struct GoalNetUniforms {
    float4x4 modelMatrix;
    float    displacements[54]; // 9 cols x 6 rows
    float    outwardSignX;      // +1 for right goal, -1 for left goal
};

vertex StaticMeshVertexOut goalNetDeformedVertex(
    StaticMeshVertexIn in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant GoalNetUniforms& netUni [[buffer(2)]]
) {
    float4 wp = netUni.modelMatrix * float4(in.position, 1.0);
    // Back net vertices carry uv in [0,1]x[0,1] and color.a > 0.5
    if (in.color.a > 0.5) {
        float u = clamp(in.uv.x, 0.0, 1.0) * 8.0;
        float v = clamp(in.uv.y, 0.0, 1.0) * 5.0;
        uint c0 = min(8u, uint(floor(u)));
        uint c1 = min(8u, c0 + 1u);
        uint r0 = min(5u, uint(floor(v)));
        uint r1 = min(5u, r0 + 1u);
        float fu = fract(u);
        float fv = fract(v);

        float d00 = netUni.displacements[r0 * 9u + c0];
        float d10 = netUni.displacements[r0 * 9u + c1];
        float d01 = netUni.displacements[r1 * 9u + c0];
        float d11 = netUni.displacements[r1 * 9u + c1];
        float disp = mix(mix(d00, d10, fu), mix(d01, d11, fu), fv);
        wp.x += netUni.outwardSignX * disp;
    }

    StaticMeshVertexOut out;
    out.worldPos = wp.xyz;
    out.worldNormal = in.normal;
    out.color = in.color;
    out.uv = in.uv;
    out.clipPos = frame.viewProjMatrix * wp;
    return out;
}

fragment float4 goalNetFragment(
    StaticMeshVertexOut in [[stage_in]]
) {
    // Crisp diamond/hexagonal stadium goal-net mesh pattern
    float2 grid = abs(fract(in.uv * float2(38.0, 14.0)) - 0.5);
    float cord = min(grid.x, grid.y);
    float alpha = (1.0 - smoothstep(0.05, 0.11, cord)) * 0.78;
    if (alpha < 0.05) {
        discard_fragment();
    }
    return float4(0.92, 0.94, 0.96, alpha);
}

// MARK: - 5. Dynamic Resolution Contrast-Adaptive Sharpening Upscale Pass (1280x592 -> Native Retina)

struct FullscreenQuadOut {
    float4 clipPos [[position]];
    float2 uv;
};

vertex FullscreenQuadOut upscaleQuadVertex(uint vid [[vertex_id]]) {
    const float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    const float2 uvs[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    FullscreenQuadOut out;
    out.clipPos = float4(positions[vid], 0.0, 1.0);
    out.uv = uvs[vid];
    return out;
}

fragment float4 upscaleSharpenFragment(
    FullscreenQuadOut in [[stage_in]],
    texture2d<float> sceneTex [[texture(0)]]
) {
    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = 1.0 / float2(sceneTex.get_width(), sceneTex.get_height());

    float3 c  = sceneTex.sample(linSampler, in.uv).rgb;
    float3 n  = sceneTex.sample(linSampler, in.uv + float2(0.0, -texel.y)).rgb;
    float3 s  = sceneTex.sample(linSampler, in.uv + float2(0.0,  texel.y)).rgb;
    float3 e  = sceneTex.sample(linSampler, in.uv + float2( texel.x, 0.0)).rgb;
    float3 w  = sceneTex.sample(linSampler, in.uv + float2(-texel.x, 0.0)).rgb;

    // Lightweight A12-friendly edge-aware unsharp contrast boost (0.22 weight) + subtle ACES filmic tone curve
    float3 avg = (n + s + e + w) * 0.25;
    float3 sharpened = max(float3(0.0), c + (c - avg) * 0.24);
    float3 mapped = (sharpened * (2.51 * sharpened + 0.03)) / (sharpened * (2.43 * sharpened + 0.59) + 0.14);
    return float4(clamp(mapped, 0.0, 1.0), 1.0);
}
