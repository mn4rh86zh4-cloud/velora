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
constant uint MAT_HEAD            = 8;  // whole head: face, ears, hairline, hairstyle & beard are shaded procedurally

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
    uint4    faceMeta; // x = hairStyle (0..7, HairStyleType order), y = facial hair (0 none, 1 stubble, 2 beard), z = seed, w = 0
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

// MARK: - Procedural Head (face features, ears, hairline, 8 hairstyles, facial hair)
// Head UV: u = angle around the head (0 = facing forward), v = 0 at the chin up to 1 at the crown.
// Every feature edge is anti-aliased with fwidth so faces do not shimmer at gameplay distance.

static float veloraHash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float veloraValueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = veloraHash21(i);
    float b = veloraHash21(i + float2(1.0, 0.0));
    float c = veloraHash21(i + float2(0.0, 1.0));
    float d = veloraHash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

/// 1 inside the ellipse, 0 outside, with a one-pixel soft edge.
static float veloraEllipse(float2 p, float2 center, float2 radius) {
    float d = length((p - center) / radius) - 1.0;
    float aa = max(fwidth(d), 0.001);
    return 1.0 - smoothstep(-aa, aa, d);
}

/// Hairline height in v as `a` goes from the forehead (0) past the temples and ears to the nape (0.5).
static float veloraHairline(float a, float front, float side, float back) {
    float toSide = smoothstep(0.05, 0.20, a);
    float toBack = smoothstep(0.28, 0.46, a);
    return mix(mix(front, side, toSide), back, toBack);
}

struct HeadShade {
    float3 albedo;
    float  roughness;
    float  specStrength;
    float  wrap;
};

static HeadShade shadeProceduralHead(float2 uv, constant AthleteUniforms& athlete) {
    float fu = uv.x > 0.5 ? uv.x - 1.0 : uv.x;
    float a = fabs(fu);
    float v = uv.y;
    float2 p = float2(fu, v);
    float2 pm = float2(a, v); // mirrored, so one definition draws both eyes, brows, ears
    uint style = athlete.faceMeta.x;
    uint facialHair = athlete.faceMeta.y;
    float seed = float(athlete.faceMeta.z) * 0.137;
    bool detailed = athlete.kitMeta.w < 2u;
    float3 skin = athlete.skinColor.rgb;
    float3 hairCol = athlete.hairColor.rgb;

    // Skin: soft tonal variation, warm cheeks, eye sockets
    float3 col = skin;
    if (detailed) {
        col *= 1.0 + (veloraValueNoise(p * float2(70.0, 40.0) + seed) - 0.5) * 0.05;
    }
    col *= mix(float3(1.0), float3(1.05, 0.97, 0.95), veloraEllipse(pm, float2(0.085, 0.42), float2(0.05, 0.08)));
    col *= mix(1.0, 0.80, veloraEllipse(pm, float2(0.052, 0.565), float2(0.038, 0.045)) * 0.85);

    // Ears
    float ear = veloraEllipse(pm, float2(0.25, 0.50), float2(0.035, 0.085));
    col = mix(col, col * float3(0.92, 0.82, 0.80), ear * 0.6);
    col *= mix(1.0, 0.7, veloraEllipse(pm, float2(0.25, 0.50), float2(0.014, 0.04)) * ear);

    // Nose: bridge highlight and nostrils
    col *= 1.0 + 0.06 * veloraEllipse(p, float2(0.0, 0.48), float2(0.012, 0.09));
    col *= mix(1.0, 0.45, veloraEllipse(pm, float2(0.014, 0.395), float2(0.008, 0.006)));

    // Lips and mouth line
    float lips = veloraEllipse(p, float2(0.0, 0.30), float2(0.036, 0.014));
    col = mix(col, skin * float3(0.80, 0.56, 0.54), lips * 0.85);
    col *= mix(1.0, 0.55, veloraEllipse(p, float2(0.0, 0.302), float2(0.032, 0.0035)));

    // Facial hair: stubble or a full beard along the jaw, with a moustache
    if (facialHair > 0u) {
        float jaw = (1.0 - smoothstep(0.40, 0.46, v)) * (1.0 - smoothstep(0.20, 0.27, a));
        float moustache = veloraEllipse(p, float2(0.0, 0.336), float2(0.040, 0.012));
        float region = max(jaw * (1.0 - lips), moustache);
        float grain = detailed ? veloraValueNoise(p * float2(260.0, 160.0) + seed) : 0.5;
        float amount = (facialHair == 1u ? 0.32 : 0.82) * region * (0.7 + 0.6 * grain);
        col = mix(col, hairCol * 0.85, saturate(amount));
    }

    // Eyes: sclera, iris and the upper lid line
    float eyeWhite = veloraEllipse(pm, float2(0.052, 0.552), float2(0.021, 0.0105));
    float iris = veloraEllipse(pm, float2(0.050, 0.552), float2(0.0095, 0.0105));
    float lid = veloraEllipse(pm, float2(0.052, 0.560), float2(0.023, 0.0045));
    col = mix(col, float3(0.80, 0.78, 0.74), eyeWhite);
    col = mix(col, float3(0.16, 0.10, 0.06), iris * eyeWhite);
    col = mix(col, skin * 0.35, lid * 0.8);

    // Brows, drooping slightly at the outer ends
    float2 browP = float2(a, v + 6.0 * (a - 0.055) * (a - 0.055));
    float brow = veloraEllipse(browP, float2(0.055, 0.618), float2(0.033, 0.0075));
    col = mix(col, hairCol * 0.75, brow * 0.9);

    // Hairstyle: hairline shape and density per style (HairStyleType order)
    float front = 0.70, side = 0.57, back = 0.32, density = 1.0;
    if (style == 0u) {          // buzz
        front = 0.735; side = 0.60; back = 0.40; density = 0.55;
    } else if (style == 1u) {   // fade: full on top, fading to skin over the ears
        front = 0.72; side = 0.60; back = 0.42;
        density = mix(1.0, 0.15 + 0.85 * smoothstep(0.60, 0.82, v), smoothstep(0.10, 0.18, a));
    } else if (style == 2u) {   // curls
        front = 0.68; side = 0.55; back = 0.30;
    } else if (style == 3u) {   // locs reaching the neck
        front = 0.69; side = 0.40; back = 0.04;
    } else if (style == 4u) {   // textured crop
        front = 0.70; side = 0.585; back = 0.36;
    } else if (style == 5u) {   // swept waves
        front = 0.715; side = 0.565; back = 0.30;
    } else if (style == 6u) {   // headband
        front = 0.70; side = 0.56; back = 0.30;
    } else {                    // top knot with short sides
        front = 0.72; side = 0.60; back = 0.42;
        density = mix(1.0, 0.6, smoothstep(0.12, 0.2, a) * (1.0 - smoothstep(0.80, 0.88, v)));
    }
    float hairline = veloraHairline(a, front, side, back);
    float edge = max(fwidth(v), 0.004);
    float coverage = smoothstep(hairline - edge, hairline + edge, v);
    if (style != 3u) {
        coverage *= 1.0 - ear * 0.9; // short styles keep the ears visible
    }

    float n1 = detailed ? veloraValueNoise(float2(fu * 140.0, v * 34.0) + seed) : 0.5;
    float strands = n1;
    if (style == 2u) {
        strands = smoothstep(0.25, 0.75, detailed ? veloraValueNoise(p * float2(180.0, 110.0) + seed) : 0.5);
    } else if (style == 3u) {
        strands = 0.5 + 0.5 * sin(fu * 6.2832 * 22.0 + n1 * 2.0);
    } else if (style == 5u || style == 6u) {
        strands = 0.5 + 0.5 * sin(v * 90.0 + fu * 50.0 + n1 * 3.0);
    }
    float hairMask = saturate(coverage * density);
    col = mix(col, hairCol * (0.70 + 0.50 * strands), hairMask);

    if (style == 6u) {
        float band = 1.0 - smoothstep(0.022 - edge, 0.022 + edge, fabs(v - 0.745));
        col = mix(col, athlete.shirtSecondaryColor.rgb, band);
        hairMask *= 1.0 - band;
    }
    if (style == 7u) {
        col *= mix(1.0, 0.82, veloraEllipse(p, float2(0.0, 0.93), float2(0.09, 0.05))); // knot shadow on the crown
    }

    HeadShade outShade;
    outShade.albedo = col;
    outShade.roughness = mix(0.52, 0.62, hairMask);
    outShade.specStrength = mix(0.11, 0.08 + 0.12 * strands, hairMask);
    outShade.wrap = mix(0.18, 0.02, hairMask);
    return outShade;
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

    if (in.materialRegion == MAT_HEAD) {
        HeadShade head = shadeProceduralHead(in.uv, athlete);
        albedo = head.albedo;
        roughness = head.roughness;
        specStrength = head.specStrength;
        wrapSubsurface = head.wrap;
    } else if (in.materialRegion == MAT_SKIN) {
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
    // Warm light scattering through skin where the wrap term reaches past the terminator
    float3 subsurface = albedo * float3(0.20, 0.07, 0.05) * wrapSubsurface * saturate(dot(N, L) + 0.6);
    float3 lit = albedo * (ambient * 0.62 + frame.floodlightColor.rgb * (NdotL1 * 0.85 + NdotL2)) * groundAO
               + frame.floodlightColor.rgb * (spec + fresnelRim + subsurface);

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

/// Perimeter LED boards: 8 m panels that cycle between original Velora graphics (scrolling chevrons, a copper wave,
/// club-colour blocks and a pulsing ring logo). Only the pitch-facing side glows; the back stays dark.
static float3 veloraLEDBoard(float3 worldPos, float3 N, float t, float3 clubTint) {
    float along = fabs(N.x) > 0.5 ? worldPos.y : worldPos.x;
    float h = saturate((worldPos.z - 0.08) / 0.92);
    float panel = floor(along / 8.0);
    float local = fract(along / 8.0);
    float scene = fract((panel + floor(t / 6.0)) * 0.25) * 4.0;
    float3 copper = float3(1.00, 0.55, 0.26);
    float3 teal = float3(0.10, 0.80, 0.78);
    float3 col;
    if (scene < 1.0) {
        float chevron = step(0.5, fract(local * 6.0 - fabs(h - 0.5) * 1.6 - t * 0.8));
        col = mix(float3(0.03, 0.06, 0.14), copper, chevron * 0.9);
    } else if (scene < 2.0) {
        float wave = smoothstep(0.06, 0.0, fabs(h - 0.5 - 0.28 * sin(local * 12.566 + t * 2.0)));
        col = mix(float3(0.02, 0.10, 0.16), teal, wave) + copper * 0.15 * h;
    } else if (scene < 3.0) {
        float blocks = step(0.5, fract(local * 3.0 + t * 0.25));
        col = mix(clubTint * 0.9 + 0.05, float3(0.95), blocks * step(0.3, h) * step(h, 0.7));
    } else {
        float ring = smoothstep(0.05, 0.0, fabs(length(float2((local - 0.5) * 8.0, (h - 0.5) * 1.6)) - (0.55 + 0.1 * sin(t * 3.0))));
        col = mix(float3(0.04, 0.04, 0.08), copper, ring) + teal * 0.08;
    }
    float pixelGrid = 0.85 + 0.15 * step(0.25, fract(along * 18.0)) * step(0.25, fract(worldPos.z * 18.0));
    float facesPitch = step(0.5, fabs(N.x) + fabs(N.y)); // side faces only; the top rail stays matte
    return col * pixelGrid * (0.15 + 1.05 * facesPitch);
}

fragment float4 staticLitFragment(
    StaticMeshVertexOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 L = normalize(frame.floodlightDir.xyz);
    float ndotl = max(0.18, dot(N, L) * 0.65 + 0.35);
    // Alpha 0.50 marks the perimeter LED boards: animated, emissive panels with original Velora graphics
    if (fabs(in.color.a - 0.5) < 0.02) {
        return float4(veloraLEDBoard(in.worldPos, N, frame.cameraWorldPos.w, in.color.rgb), 1.0);
    }
    // Emissive panels (floodlights, markers) carry alpha < 0.99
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

constant float3 kCrowdSkinTones[6] = {
    float3(0.96, 0.80, 0.69), float3(0.87, 0.67, 0.52), float3(0.72, 0.52, 0.38),
    float3(0.55, 0.38, 0.26), float3(0.40, 0.27, 0.18), float3(0.28, 0.19, 0.13)
};
constant float3 kCrowdHairTones[5] = {
    float3(0.06, 0.05, 0.05), float3(0.22, 0.14, 0.08), float3(0.55, 0.40, 0.22),
    float3(0.62, 0.60, 0.58), float3(0.12, 0.09, 0.07)
};

static float veloraHash11(float n) {
    return fract(sin(n * 12.9898 + 78.233) * 43758.5453);
}

/// Crowd mesh parts are tagged in uv.x: 0 torso, 1 head, 2 hair, 3 left arm, 4 right arm, 5 scarf, 6 legs.
/// uv.y on arm vertices is 0 at the shoulder and 1 at the hand.
vertex StaticMeshVertexOut instancedCrowdVertex(
    StaticMeshVertexIn in [[stage_in]],
    uint instanceID [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant CrowdInstanceData* instances [[buffer(2)]]
) {
    CrowdInstanceData inst = instances[instanceID];
    float t = frame.cameraWorldPos.w;
    float excitement = frame.floodlightColor.w;
    float phase = inst.positionAndPhase.w;
    float id = float(instanceID);
    float h1 = veloraHash11(id);
    float h2 = veloraHash11(id + 17.0);
    float h3 = veloraHash11(id + 41.0);
    float h4 = veloraHash11(id + 73.0);
    uint part = uint(in.uv.x + 0.5);

    // Face the pitch: sideline stands face +/-Y, goal-end stands face +/-X
    float2 base = inst.positionAndPhase.xy;
    bool endStand = (fabs(base.x) - frame.ambientSkyColor.w) > (fabs(base.y) - frame.ambientTurfColor.w);
    float2 facing = endStand ? float2(-sign(base.x), 0.0) : float2(0.0, -sign(base.y));
    float2 rowDir = float2(-facing.y, facing.x);

    // Arms: waving and clapping rise with excitement; scarf holders keep theirs up
    bool scarfHolder = h1 < 0.18;
    float wave = 0.55 + 0.45 * sin(t * mix(2.0, 5.5, excitement) + phase);
    float raise = scarfHolder ? (0.88 + 0.08 * sin(t * 2.6 + phase)) : smoothstep(0.30, 0.95, excitement) * wave * step(0.25, h2);
    float3 local = in.position;
    float3 nrm = in.normal;
    if (part == 3u || part == 4u) {
        float sideSign = part == 3u ? -1.0 : 1.0;
        float3 pivot = float3(sideSign * 0.25, 0.0, 0.52);
        float3 rel = local - pivot;
        float phi = raise * 2.75 * (-sideSign);
        float c = cos(phi), sn = sin(phi);
        local = pivot + float3(rel.x * c + rel.z * sn, rel.y, -rel.x * sn + rel.z * c);
        nrm = float3(nrm.x * c + nrm.z * sn, nrm.y, -nrm.x * sn + nrm.z * c);
    } else if (part == 5u) {
        if (!scarfHolder) {
            local = float3(0.0, 0.0, 0.5); // collapsed: no scarf
        } else {
            local.x *= mix(0.55, 1.0, raise);
            local.z += raise * 0.48;
        }
    }

    float jumpZ = max(0.0, sin(t * mix(2.2, 6.8, excitement) + phase)) * mix(0.02, 0.22, excitement);
    float scale = inst.clubColor.w;
    float3 rotated = float3(rowDir * local.x + facing * -local.y, local.z) * scale;
    float3 worldPos = inst.positionAndPhase.xyz + rotated + float3(0.0, 0.0, jumpZ);

    // Clothing: club colour for most, some neutral jackets; varied skin and hair
    float3 club = inst.clubColor.rgb;
    float3 jacket = h3 < 0.22 ? mix(float3(0.85, 0.86, 0.88), float3(0.10, 0.11, 0.13), step(0.11, h3)) : club;
    float3 col;
    if (part == 1u) {
        col = kCrowdSkinTones[min(uint(h4 * 6.0), 5u)];
    } else if (part == 2u) {
        col = h2 > 0.85 ? club : kCrowdHairTones[min(uint(h3 * 5.0), 4u)]; // some wear a club cap
    } else if (part == 5u) {
        col = h4 < 0.5 ? club : float3(0.94);
    } else if (part == 6u) {
        col = mix(float3(0.07, 0.08, 0.11), float3(0.16, 0.20, 0.30), h2); // dark trousers / denim
    } else {
        col = jacket;
    }

    StaticMeshVertexOut out;
    out.worldPos = worldPos;
    out.worldNormal = float3(rowDir * nrm.x + facing * -nrm.y, nrm.z);
    out.color = float4(col, 1.0);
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
