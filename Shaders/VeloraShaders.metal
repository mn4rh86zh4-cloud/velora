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
    float3 localPos = in.position;
    float3 localNrm = in.normal;

    // Per-style 3D volumetric hair sculpting in head-bone local space (zero extra draw calls or mesh buffers!)
    if (in.materialRegion == MAT_HAIR) {
        uint style = athlete.faceMeta.x;
        float u = in.uv.x;
        float vCap = in.uv.y;
        float fu = u > 0.5 ? u - 1.0 : u;
        float a = fabs(fu);
        float seed = float(athlete.faceMeta.z) * 0.137;

        float3 outDir = normalize(float3(localPos.x + 0.08, localPos.y, (localPos.z - 0.54) * 1.45) + float3(0.0, 0.0, 1e-5));
        // Scale local Z displacement by 0.40 because head-bone Z (~0.246 m) is 2.5x head-bone XY (~0.098 m)!
        float3 scaledOut = float3(outDir.x, outDir.y, outDir.z * 0.40);
        float rimMask = smoothstep(0.0, 0.24, vCap);
        float topMask = smoothstep(0.28, 0.72, vCap);
        float sideMask = smoothstep(0.10, 0.28, a) * (1.0 - topMask);
        float backMask = smoothstep(0.24, 0.44, a);

        float radialLift = 0.0;
        if (style == 0u) {          // buzz: crisp close-cropped skull hug
            radialLift = -0.032 * rimMask;
        } else if (style == 1u) {   // fade: close-tapered sides, sculpted athletic top crop
            radialLift = -0.032 * sideMask + 0.115 * topMask * rimMask;
        } else if (style == 2u) {   // curls: full rounded curly crown with organic 3D relief
            float curlBump = sin(u * 6.2832 * 11.0 + vCap * 13.0 + seed) * cos(u * 6.2832 * 7.0 - vCap * 9.0);
            radialLift = (0.14 + 0.045 * curlBump) * rimMask;
        } else if (style == 3u) {   // locs: fluted dreadlocks draping down back and sides
            float locFlute = sin(u * 6.2832 * 18.0 + seed);
            radialLift = (0.12 + 0.038 * locFlute) * rimMask;
            localPos.z -= 0.12 * (backMask * 0.85 + sideMask * 0.40) * (1.0 - vCap);
        } else if (style == 4u) {   // textured crop: fuller top + forward athletic fringe
            float fringe = (1.0 - smoothstep(0.0, 0.16, a)) * smoothstep(0.04, 0.36, vCap) * (1.0 - smoothstep(0.45, 0.75, vCap));
            radialLift = 0.105 * topMask * rimMask - 0.025 * sideMask + 0.065 * fringe;
        } else if (style == 5u) {   // swept waves: swept-back crest over crown
            float wave = sin(vCap * 16.0 + fu * 18.0 + seed);
            radialLift = (0.115 * (0.62 + 0.50 * topMask) + 0.024 * wave) * rimMask;
            localPos.x -= 0.05 * topMask * rimMask;
        } else if (style == 6u) {   // headband: fuller flowing hair cinched cleanly at the headband line
            float cinchD = (vCap - 0.26) / 0.075;
            float cinch = exp(-(cinchD * cinchD));
            radialLift = (0.125 - 0.075 * cinch) * rimMask;
        } else {                    // top knot: close sides + compact rounded bun at upper-back crown (no conehead spire!)
            float2 bunDelta = float2((0.5 - a) * 3.0, (vCap - 0.62) * 4.2);
            float bun = exp(-dot(bunDelta, bunDelta) * 5.0);
            radialLift = -0.030 * sideMask + 0.035 * topMask * rimMask + 0.15 * bun;
            localPos.x -= 0.08 * bun;
        }
        localPos += scaledOut * radialLift;
    }

    float4 localPos4 = float4(localPos, 1.0);
    float4 skinnedPos = float4(0.0);
    float3 skinnedNrm = float3(0.0);

    for (uint i = 0; i < 4; ++i) {
        float w = in.boneWeights[i];
        if (w > 0.0001) {
            uint bIdx = min(uint(in.boneIndices[i]), 18u);
            float4x4 bm = athlete.boneMatrices[bIdx];
            skinnedPos += (bm * localPos4) * w;
            // Exact inverse-transpose for orthogonal non-uniformly scaled bone matrices (preserves sculpted normals!)
            float3 c0 = bm[0].xyz;
            float3 c1 = bm[1].xyz;
            float3 c2 = bm[2].xyz;
            float3x3 invTransRot = float3x3(
                c0 / max(1e-6, dot(c0, c0)),
                c1 / max(1e-6, dot(c1, c1)),
                c2 / max(1e-6, dot(c2, c2))
            );
            skinnedNrm += (invTransRot * localNrm) * w;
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
    float2 pm = float2(a, v); // mirrored across face centerline
    uint style = athlete.faceMeta.x;
    uint facialHair = athlete.faceMeta.y;
    float seed = float(athlete.faceMeta.z) * 0.137;
    bool detailed = athlete.kitMeta.w < 2u;
    float3 skin = athlete.skinColor.rgb;
    float3 hairCol = athlete.hairColor.rgb;

    // Skin base: subtle pore variation, natural cheek warmth, orbital shadow & under-jaw shading
    float3 col = skin;
    if (detailed) {
        col *= 1.0 + (veloraValueNoise(p * float2(75.0, 48.0) + seed) - 0.5) * 0.045;
    }
    // Warm cheekbones & subtle nasolabial definition
    col *= mix(float3(1.0), float3(1.05, 0.96, 0.94), veloraEllipse(pm, float2(0.095, 0.39), float2(0.055, 0.075)));
    // Soft orbital eye-socket depth around v = 0.50
    col *= mix(1.0, 0.84, veloraEllipse(pm, float2(0.058, 0.508), float2(0.040, 0.042)) * 0.85);
    // Subtle chin cleft / under-lip shading
    col *= mix(1.0, 0.86, veloraEllipse(p, float2(0.0, 0.188), float2(0.028, 0.018)));

    // Ears at v = 0.455, |fu| = 0.25
    float ear = veloraEllipse(pm, float2(0.25, 0.455), float2(0.038, 0.088));
    col = mix(col, col * float3(0.92, 0.82, 0.79), ear * 0.55);
    col *= mix(1.0, 0.68, veloraEllipse(pm, float2(0.25, 0.455), float2(0.016, 0.042)) * ear);

    // Nose: crisp dorsal bridge highlight, underside shadow & defined nostrils aligned to 3D nose tip (v = 0.362)
    col *= 1.0 + 0.08 * veloraEllipse(p, float2(0.0, 0.435), float2(0.014, 0.075));
    col *= mix(1.0, 0.82, veloraEllipse(p, float2(0.0, 0.328), float2(0.024, 0.014)));
    col *= mix(1.0, 0.38, veloraEllipse(pm, float2(0.0155, 0.348), float2(0.0095, 0.0075)));

    // Mouth & Lips aligned to sculpted lip cushion at v = 0.228
    float skinLuma = dot(skin, float3(0.299, 0.587, 0.114));
    float3 lipTone = mix(skin * float3(0.76, 0.55, 0.52), skin * float3(0.84, 0.54, 0.54), smoothstep(0.25, 0.75, skinLuma));
    float upperLip = veloraEllipse(p, float2(0.0, 0.236), float2(0.040, 0.011));
    float lowerLip = veloraEllipse(p, float2(0.0, 0.219), float2(0.036, 0.012));
    float lips = saturate(max(upperLip, lowerLip));
    col = mix(col, lipTone, lips * 0.90);
    // Crisp mouth parting line & subtle corner dimples
    col *= mix(1.0, 0.42, veloraEllipse(p, float2(0.0, 0.228), float2(0.039, 0.0042)));

    // Facial hair: stubble or trimmed athletic beard along jaw & chin + moustache (v = 0.268)
    if (facialHair > 0u) {
        float jaw = (1.0 - smoothstep(0.32, 0.38, v)) * (1.0 - smoothstep(0.18, 0.24, a));
        float moustache = veloraEllipse(p, float2(0.0, 0.268), float2(0.046, 0.014));
        float region = max(jaw * (1.0 - lips), moustache);
        float grain = detailed ? veloraValueNoise(p * float2(240.0, 150.0) + seed) : 0.5;
        float amount = (facialHair == 1u ? 0.34 : 0.84) * region * (0.72 + 0.56 * grain);
        col = mix(col, hairCol * 0.82, saturate(amount));
    }

    // Readable, expressive Eyes at anatomical mid-head (v = 0.500, |fu| = 0.058)
    float eyeWhite = veloraEllipse(pm, float2(0.058, 0.500), float2(0.0255, 0.0142));
    float iris = veloraEllipse(pm, float2(0.056, 0.500), float2(0.0120, 0.0132));
    float pupil = veloraEllipse(pm, float2(0.056, 0.500), float2(0.0058, 0.0068));
    // Per-player natural iris tint (dark espresso, warm hazel, deep slate)
    float irisRoll = fract(seed * 3.17);
    float3 irisCol = irisRoll < 0.65 ? float3(0.14, 0.08, 0.05) : (irisRoll < 0.88 ? float3(0.24, 0.16, 0.08) : float3(0.14, 0.20, 0.24));
    float catchlight = detailed ? veloraEllipse(pm, float2(0.051, 0.505), float2(0.0042, 0.0042)) : 0.0;
    float upperLash = veloraEllipse(pm, float2(0.058, 0.511), float2(0.0275, 0.0052));
    float lowerLid  = veloraEllipse(pm, float2(0.058, 0.487), float2(0.023, 0.0032));

    col = mix(col, float3(0.88, 0.86, 0.83), eyeWhite);
    col = mix(col, irisCol, iris * eyeWhite);
    col = mix(col, float3(0.04, 0.03, 0.03), pupil * eyeWhite);
    col = mix(col, float3(0.98, 0.97, 0.95), catchlight * eyeWhite * 0.85);
    col = mix(col, skin * 0.28, upperLash * 0.90);
    col = mix(col, skin * 0.72, lowerLid * 0.45);

    // Expressive arched Eyebrows (v = 0.568)
    float2 browP = float2(a, v + 5.2 * (a - 0.060) * (a - 0.060));
    float brow = veloraEllipse(browP, float2(0.061, 0.568), float2(0.037, 0.0102));
    col = mix(col, hairCol * 0.72, brow * 0.92);

    // Subtle scalp under-fade & sideburns directly beneath the 3D hair cap so hairline blends organically into skin
    float hairline = veloraHairline(a, 0.66, 0.54, 0.26);
    float edge = max(fwidth(v), 0.005);
    float scalpCover = smoothstep(hairline - edge * 2.5, hairline + edge * 2.5, v);
    if (style != 3u) {
        scalpCover *= 1.0 - ear * 0.92;
    }
    float fadeStrength = (style == 1u || style == 7u) ? mix(0.75, 0.30, smoothstep(0.10, 0.20, a)) : 0.72;
    float hairMask = saturate(scalpCover * fadeStrength);
    col = mix(col, hairCol * 0.82, hairMask);

    HeadShade outShade;
    outShade.albedo = col;
    outShade.roughness = mix(0.50, 0.62, hairMask);
    outShade.specStrength = mix(0.11, 0.08, hairMask);
    outShade.wrap = mix(0.20, 0.04, hairMask);
    return outShade;
}

static HeadShade shade3DHairCap(float2 uv, constant AthleteUniforms& athlete) {
    float fu = uv.x > 0.5 ? uv.x - 1.0 : uv.x;
    float vCap = uv.y;
    uint style = athlete.faceMeta.x;
    float seed = float(athlete.faceMeta.z) * 0.137;
    bool detailed = athlete.kitMeta.w < 2u;
    float3 hairCol = athlete.hairColor.rgb;

    float n1 = detailed ? veloraValueNoise(float2(fu * 130.0, vCap * 26.0) + seed) : 0.5;
    float strands = n1;
    if (style == 2u) {          // curls
        strands = smoothstep(0.22, 0.78, detailed ? veloraValueNoise(float2(fu * 150.0, vCap * 90.0) + seed) : 0.5);
    } else if (style == 3u) {   // locs
        strands = 0.5 + 0.5 * sin(uv.x * 6.2832 * 18.0 + n1 * 1.6);
    } else if (style == 5u || style == 6u) { // waves / headband flow
        strands = 0.5 + 0.5 * sin(vCap * 55.0 + fu * 42.0 + n1 * 2.4);
    } else if (style == 0u || style == 1u) { // buzz / fade grain
        strands = 0.35 + 0.65 * (detailed ? veloraValueNoise(float2(fu * 220.0, vCap * 110.0) + seed) : 0.5);
    }

    // Subtle root-to-crown depth so the 3D hair cap reads with volume instead of flat color
    float rootAO = 0.76 + 0.24 * smoothstep(0.0, 0.35, vCap);
    float3 col = hairCol * (0.68 + 0.48 * strands) * rootAO;
    float roughness = 0.56;
    float specStrength = 0.10 + 0.14 * strands;

    // Athletic headband in club secondary color on style 6
    if (style == 6u) {
        float edge = max(fwidth(vCap), 0.006);
        float band = 1.0 - smoothstep(0.075 - edge, 0.075 + edge, fabs(vCap - 0.26));
        col = mix(col, athlete.shirtSecondaryColor.rgb, band);
        roughness = mix(roughness, 0.80, band);
        specStrength = mix(specStrength, 0.05, band);
    }

    HeadShade out;
    out.albedo = col;
    out.roughness = roughness;
    out.specStrength = specStrength;
    out.wrap = 0.05;
    return out;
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
        HeadShade hair = shade3DHairCap(in.uv, athlete);
        albedo = hair.albedo;
        roughness = hair.roughness;
        specStrength = hair.specStrength;
        wrapSubsurface = hair.wrap;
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
