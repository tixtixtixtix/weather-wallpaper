// Production 6-Way Baked Volumetric Cloud Renderer for Weather Wallpaper.
// Renders into the shared linear HDR .rgba16Float cloud target consumed by
// atmosphereEmission, atmosphereComposite, and meteorFragment in Atmosphere.metal.
//
// Back-to-front draw sequence inside one cloudPass render encoder:
//   1. bakedCirrusFragment      — High ice clouds (>8 km): wispy cirrus, fine ripples, translucent veil
//   2. bakedTowerFragment       — Portrait thermal-plume Cumulus Congestus & Developing Thunderstorm columns
//   3. bakedDeckFragment        — Continuous 3-layer perspective 6-way overcast / stratus / rain / snow / storm deck
//   4. bakedCloudSpriteFragment — Delicate blurred distant horizon ridges + airy, shredded fair-weather cumulus
#include <metal_stdlib>
using namespace metal;

struct BakedCloudUniforms {
    float4 viewport;       // width, height, fine seconds, aspect
    float4 atmosphere;     // daylight, twilight, scene.cloud, fog
    float4 weather;        // rain, snow, storm, wind
    float4 celestial;      // sunX, sunY, moonIllumination, windDirection
    float4 options;        // particleScale, lightningEnabled, fine wind, bloomEnabled
    float4 moon;           // moonX, moonY, moonVisibility, moonRotation
    float4 moonLight;      // moonLightDir.xyz, solarGlarePermission
    float4 lightning;      // originX, seed, envelope, reach
    float4 clock;          // coarse seconds, coarse wind, strikeProgress, bloomDownsample
    float4 clouds;         // effectiveCoverage, opticalDepth, wetness, cirrus
    float4 rendering;      // cloudSteps, cloudDownsample, mode, bodyRadius
    float4 morphology;     // baseHeight, depth, elementFrequency, sheetAmount
    float4 cloudStructure; // erosion, density, volumeCoverage, opaque
    float4 upperStyle;     // wisps, ripples, veil, unused
    float4 convection;     // towerMass, development (0.55 congestus..0.95 developing Cb), phaseRad, sway
    float4 towerMetrics;   // tower heights + inverses
};

constexpr sampler bakedAtlasSamp(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler bakedRepeatSamp(coord::normalized, address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));

static inline float bakedHash21(float2 p) {
    float3 v = fract(float3(p.xyx) * 0.1031);
    v += dot(v, v.yzx + 33.33);
    return fract((v.x + v.y) * v.z);
}

static inline float bakedBoundedPhase(float coarse, float fine, float rate) {
    return fract(coarse * rate) + fine * rate;
}

static inline float bakedHgPhase(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(0.02, 1.0 + g2 - 2.0 * g * cosTheta);
    return (1.0 - g2) / (denom * sqrt(denom));
}

static inline float3 bakedViewRay(float2 uv, constant BakedCloudUniforms &u) {
    return normalize(float3((uv.x - 0.5) * u.viewport.w * 1.45, (0.88 - uv.y) * 1.35, 1.35));
}

// Desktop/portrait screen-space delta (never wraps horizontally across screen!).
static inline float2 bakedScreenDelta(float2 target, float2 origin) {
    return float2(fract(target.x) - origin.x, target.y - origin.y);
}

// Exact quintic fade matching Atmosphere.metal's cloudBottomFade(y):
// zero slope/curvature at endpoints, identically 0.0 for y >= 0.84.
static inline float bakedBottomFade(float y) {
    float t = saturate((y - 0.62) / 0.22);
    return 1.0 - t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

// Continuous overcast/ceiling deck blend weight (0 = fair sky, 1 = continuous overcast/rain/storm).
static inline float bakedDeckWeight(constant BakedCloudUniforms &u) {
    float coverDeck = smoothstep(0.70, 0.90, u.cloudStructure.z);
    float sheetDeck = smoothstep(0.72, 0.95, u.morphology.w) * smoothstep(0.20, 0.55, u.cloudStructure.z);
    float wetDeck   = smoothstep(0.15, 0.55, u.clouds.z) * smoothstep(0.35, 0.70, u.cloudStructure.z);
    float opDeck    = u.cloudStructure.w * smoothstep(0.30, 0.65, u.cloudStructure.z);
    return saturate(max(max(coverDeck, sheetDeck), max(wetDeck, opDeck)));
}

static inline float bakedEval6Way(float3 posRGB, float3 negRGB, float3 L) {
    float3 p = max(L, 0.0);
    float3 n = max(-L, 0.0);
    return dot(posRGB, p * p) + dot(negRGB, n * n);
}

// Mirrors atmosphereComposite's exact linear sky & horizon colors so cloud aerial
// perspective blends invisibly into the main sky at all times of day & weather states.
static inline float3 bakedSkyColorAt(float2 uv, constant BakedCloudUniforms &u, thread float3 &outHorizon) {
    float day = u.atmosphere.x;
    float twilight = u.atmosphere.y;
    float overcast = smoothstep(0.50, 1.0, u.cloudStructure.z);

    float3 zenith  = mix(float3(0.0012, 0.0028, 0.010), float3(0.008, 0.13, 0.46), day);
    float3 horizon = mix(float3(0.012,  0.021,  0.048), float3(0.25,  0.53, 0.83), day);

    zenith  = mix(zenith,  mix(float3(0.008, 0.013, 0.025), float3(0.13, 0.20, 0.29), day), overcast);
    horizon = mix(horizon, mix(float3(0.023, 0.032, 0.049), float3(0.39, 0.47, 0.55), day), overcast);

    zenith  = mix(zenith,  float3(0.055, 0.041, 0.13), twilight * 0.80);
    horizon = mix(horizon, float3(1.05,  0.29,  0.11), twilight * (1.0 - overcast * 0.65));

    float golden = clamp(day * (1.0 - day) * 4.0, 0.0, 1.0) * (1.0 - twilight * 0.3);
    horizon += float3(0.30, 0.10, 0.015) * (golden * (1.0 - overcast * 0.6) * day);

    float blue = (1.0 - day) * twilight;
    zenith = mix(zenith, float3(0.020, 0.050, 0.120), blue * 0.45 * (1.0 - overcast * 0.5));

    float weatherDim = 1.0 - u.clouds.z * 0.16 - u.weather.z * 0.24;
    zenith  *= weatherDim;
    horizon *= weatherDim;
    outHorizon = horizon;

    return mix(zenith, horizon, pow(saturate(uv.y), 1.6));
}

// Maps WeatherWallpaper's cloudStructure.y (Ceiling shading slider) into airy 6-way contrast.
static inline float bakedShadeContrast(constant BakedCloudUniforms &u) {
    float norm = saturate((u.cloudStructure.y - 20.0) / 28.0);
    return mix(0.62, 1.18, norm);
}

struct BakedFullscreenVertex {
    float4 position [[position]];
    float2 uv;
};

vertex BakedFullscreenVertex bakedCloudFullscreenVertex(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0);
    return { float4(p, 0.0, 1.0), float2((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5) };
}

// -----------------------------------------------------------------------------
// Draw 1: High Ice Clouds (>8 km) — Cirrus, Cirrocumulus Ripples, Cirrostratus Veil
// -----------------------------------------------------------------------------

fragment float4 bakedCirrusFragment(BakedFullscreenVertex in [[stage_in]],
                                    constant BakedCloudUniforms &u [[buffer(0)]],
                                    texture2d<float> cirrusTex [[texture(0)]]) {
    float cirrusAmt = u.clouds.w;
    if (cirrusAmt <= 0.001) return float4(0.0);

    float2 uv = in.uv;
    float bottomFade = bakedBottomFade(uv.y);
    if (bottomFade <= 0.0001) return float4(0.0);

    float3 ray = bakedViewRay(uv, u);
    if (ray.y <= 0.015) return float4(0.0);

    float2 skyPlane = ray.xz / max(0.10, ray.y + 0.05);
    float drift = bakedBoundedPhase(u.clock.y, u.options.z, 0.0022)
                + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00028);
    float2 cuv = skyPlane * float2(0.085, 0.115) + float2(drift, drift * 0.14);

    float3 c1 = cirrusTex.sample(bakedRepeatSamp, cuv, bias(0.75)).rgb;
    float3 c2 = cirrusTex.sample(bakedRepeatSamp, cuv * 0.52 + float2(0.31, 0.67), bias(0.50)).rgb;

    float wispW   = u.upperStyle.x;
    float rippleW = u.upperStyle.y;
    float veilW   = u.upperStyle.z;
    float styleSum = wispW + rippleW + veilW;
    if (styleSum < 0.001) { wispW = 1.0; styleSum = 1.0; }
    wispW /= styleSum; rippleW /= styleSum; veilW /= styleSum;

    float macroWindow = smoothstep(0.22, 0.78, c2.b);
    float rawWisps = pow(saturate(c1.r), 1.28) * (0.40 + 0.60 * macroWindow);
    float wisps = smoothstep(0.025, 0.78, rawWisps);

    float ripples = 0.0;
    if (rippleW > 0.001) {
        float2 ruv = skyPlane * float2(0.145, 0.195) + float2(drift * 1.15 + 0.19, -drift * 0.12 + 0.43);
        float rA = cirrusTex.sample(bakedRepeatSamp, ruv, bias(0.15)).r;
        float rB = cirrusTex.sample(bakedRepeatSamp, ruv * 1.45 + float2(0.57, 0.21), bias(0.15)).b;
        ripples = smoothstep(0.10, 0.72, rA * (0.45 + 0.55 * rB)) * (0.42 + 0.58 * macroWindow);
    }

    float veil = smoothstep(0.08, 0.80, c1.b * 0.68 + c2.b * 0.32);

    float softBacking = smoothstep(0.16, 0.84, c1.b) * 0.22 * smoothstep(0.45, 0.85, cirrusAmt);
    float density = (wisps * 0.92 + softBacking) * wispW + ripples * rippleW * 0.86 + veil * veilW * 0.62;
    float distFade = exp(-length(skyPlane) * 0.082) * bottomFade;
    float alpha = saturate(density * cirrusAmt * distFade);
    if (alpha <= 0.0005) return float4(0.0);

    float day = u.atmosphere.x;
    float twilight = u.atmosphere.y;
    float moonlight = saturate(u.moon.z * u.celestial.z);

    float3 horizon;
    float3 localSky = bakedSkyColorAt(uv, u, horizon);

    float3 lightRay = bakedViewRay(day > 0.02 ? float2(fract(u.celestial.x), u.celestial.y) : u.moon.xy, u);
    float phase = 0.82 + 0.18 * bakedHgPhase(dot(ray, lightRay), 0.48);

    float3 nightIce = float3(0.028, 0.036, 0.052) * moonlight;
    float3 dayIce   = float3(1.58, 1.66, 1.78);
    float3 iceColor = mix(nightIce, dayIce, day);
    if (twilight > 0.001) {
        float sunProx = exp(-length(bakedScreenDelta(u.celestial.xy, uv) * float2(u.viewport.w, 1.0)) * 1.4);
        float3 twIce = mix(float3(0.58, 0.52, 0.72), float3(2.15, 1.18, 0.68), sunProx);
        iceColor = mix(iceColor, twIce, twilight * 0.85);
    }
    iceColor *= phase;

    float hMix = 1.0 - exp(-length(skyPlane) * 0.085);
    iceColor = mix(iceColor, mix(localSky, horizon, 0.42), hMix * 0.45);

    return float4(max(0.0, iceColor) * alpha, alpha);
}

// -----------------------------------------------------------------------------
// Draw 2: Portrait Thermal-Plume Towering Cumulus & Developing Thunderstorm
// -----------------------------------------------------------------------------

struct BakedTowerVertexOut {
    float4 position [[position]];
    float2 localUV;
    float2 screenUV;
    float  colIndex [[flat]];
    float4 meta [[flat]]; // depth, opacity, mirrored, development
};

vertex BakedTowerVertexOut bakedTowerVertex(uint vid [[vertex_id]],
                                            uint instance [[instance_id]],
                                            constant BakedCloudUniforms &u [[buffer(0)]]) {
    const float2 corners[6] = {
        float2(0,0), float2(1,0), float2(0,1),
        float2(0,1), float2(1,0), float2(1,1)
    };
    float towerMass = saturate(u.convection.x);
    if (towerMass < 0.002 || instance >= 3u) {
        return { float4(2.0, 2.0, 0.0, 1.0), 0.0, 0.0, 0.0, 0.0 };
    }

    float drift = bakedBoundedPhase(u.clock.y, u.options.z, 0.0014)
                + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00018);
    float sway = u.convection.w * 0.005;
    float dev = saturate(u.convection.y);
    float growth = 0.96 + 0.04 * sin(u.convection.z + float(instance) * 2.1);

    float2 center;
    float2 size;
    float depth, mirrored, col;

    if (instance == 0u) {
        center = float2(fract(0.22 + drift * 0.45 + sway * 0.6) * 1.24 - 0.12, 0.56);
        size = float2(0.54 * growth, 0.78);
        depth = 0.28; mirrored = 1.0; col = 3.0;
    } else if (instance == 1u) {
        center = float2(fract(0.60 + drift * 0.72 + sway) * 1.22 - 0.11, 0.50);
        size = float2(mix(0.84, 0.90, dev) * growth, 0.80);
        depth = 0.68; mirrored = 0.0; col = 2.0;
    } else {
        center = float2(fract(0.36 + drift * 0.60 + sway * 0.8) * 1.24 - 0.12, 0.58);
        size = float2(mix(0.72, 0.78, dev) * growth, 0.88);
        depth = 0.52; mirrored = 0.0; col = 1.0;
    }

    float aspectDenom = clamp(u.viewport.w, 0.85, 2.20);
    float2 screenSize = float2(size.x * size.y / aspectDenom, size.x);
    float2 local = corners[vid];
    float2 uv = center + (local - 0.5) * screenSize;
    float2 sampleLocal = float2(mix(local.x, 1.0 - local.x, mirrored), local.y);

    return {
        float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0),
        sampleLocal,
        uv,
        col,
        float4(depth, towerMass, mirrored, dev)
    };
}

fragment float4 bakedTowerFragment(BakedTowerVertexOut in [[stage_in]],
                                   constant BakedCloudUniforms &u [[buffer(0)]],
                                   texture2d<float> towerPos [[texture(0)]],
                                   texture2d<float> towerNeg [[texture(1)]]) {
    float bottomFade = bakedBottomFade(in.screenUV.y);
    if (bottomFade <= 0.0001) discard_fragment();

    float2 local = clamp(in.localUV, 0.003, 0.997);
    float2 atlasUV = float2((in.colIndex + local.x) * 0.25, local.y);

    float4 posSample = towerPos.sample(bakedAtlasSamp, atlasUV);
    float4 negSample = towerNeg.sample(bakedAtlasSamp, atlasUV);

    float rawAlpha = posSample.a;
    if (rawAlpha < 0.004) discard_fragment();

    float baseDissolve = (1.0 - smoothstep(0.54, 0.74, in.screenUV.y)) * bottomFade;
    float alpha = saturate(rawAlpha * in.meta.y) * baseDissolve;
    if (alpha < 0.002) discard_fragment();

    float3 posL = posSample.rgb;
    float3 negL = negSample.rgb;
    if (in.meta.z > 0.5) {
        float tmp = posL.x; posL.x = negL.x; negL.x = tmp;
    }
    float ao = negSample.a;

    float day = u.atmosphere.x;
    float twilight = u.atmosphere.y;
    float moonlight = saturate(u.moon.z * u.celestial.z);
    float dev = in.meta.w;
    float stormTint = smoothstep(0.60, 0.98, dev) * 0.45 + u.weather.z * 0.45;

    float3 horizon;
    float3 localSky = bakedSkyColorAt(in.screenUV, u, horizon);

    float2 lightUV = day > 0.02 ? float2(fract(u.celestial.x), u.celestial.y) : u.moon.xy;
    float2 rawDelta = bakedScreenDelta(lightUV, in.screenUV);
    float2 delta = float2(rawDelta.x * u.viewport.w, -rawDelta.y);
    float sunDist = length(delta);

    float zBias = mix(-0.14, 0.80, smoothstep(0.0, 0.65, sunDist));
    float3 L = normalize(float3(delta.x * 2.1, delta.y * 1.9 + 0.34 * day, zBias));
    float direct6 = bakedEval6Way(posL, negL, L);
    float multiScatterFill = (posL.g * 0.55 + posL.z * 0.45) * (0.48 * (1.0 - stormTint * 0.72));
    direct6 = max(direct6, multiScatterFill);

    float3 ray = bakedViewRay(in.screenUV, u);
    float3 lightRay = bakedViewRay(lightUV, u);
    float hgForward = bakedHgPhase(dot(ray, lightRay), 0.58);
    float backlit = saturate(-L.z);

    float3 daySunCol = float3(2.42, 2.38, 2.30);
    float3 twSunCol  = float3(2.75, 1.48, 0.90);
    float3 sunColor  = mix(twSunCol, daySunCol, smoothstep(0.18, 0.78, day) * (1.0 - twilight * 0.75));
    float3 directColor = mix(float3(0.075, 0.105, 0.17) * moonlight, sunColor, max(day, twilight * 0.85))
                       * (day * 1.05 + twilight * 0.78 + moonlight * (1.0 - day));

    float3 skyTopAmb = mix(float3(0.010, 0.017, 0.036) * (0.25 + moonlight * 0.85),
                           mix(float3(0.44, 0.60, 0.90), float3(0.24, 0.30, 0.40), stormTint), day);
    skyTopAmb = mix(skyTopAmb, float3(0.28, 0.30, 0.56), twilight * 0.85);
    float3 baseAmb = mix(float3(0.006, 0.011, 0.022) * (0.25 + moonlight * 0.6),
                         mix(float3(0.28, 0.38, 0.56), float3(0.14, 0.17, 0.23), stormTint), day);
    baseAmb = mix(baseAmb, float3(0.32, 0.26, 0.44), twilight * 0.80);

    float3 ambient = skyTopAmb * (0.24 + 0.76 * posL.g)
                   + baseAmb * (0.16 + 0.52 * negL.g)
                   + mix(skyTopAmb, baseAmb, 0.5) * (0.18 * ao);

    float contrast = bakedShadeContrast(u) * 1.12;
    float weatherDim = saturate(1.0 - u.clouds.z * 0.32 - stormTint * 0.48);
    float3 col = ambient * (0.52 * mix(1.0, 0.64, stormTint))
               + directColor * pow(saturate(direct6), contrast) * (0.98 + 0.22 * hgForward * 0.3) * weatherDim;

    float thinEdge = (1.0 - smoothstep(0.18, 0.94, rawAlpha)) * 0.75 + 0.25;
    col += directColor * (negL.b * backlit * thinEdge * saturate(hgForward * 0.30) * exp(-sunDist * 2.1)) * weatherDim;

    if (u.lightning.z > 0.001 && u.options.y > 0.5) {
        float2 boltOrigin = float2(u.lightning.x, 0.24);
        float2 bd = (boltOrigin - in.screenUV) * float2(u.viewport.w, 1.0);
        float att = exp(-dot(bd, bd) * 4.5) * u.lightning.z;
        float3 bL = normalize(float3(bd.x * 2.8, -bd.y * 2.8 - 0.35, 0.35));
        col += float3(0.78, 0.90, 1.45) * att * (0.25 + bakedEval6Way(posL, negL, bL) * 2.1);
    }

    float lowerMistyHaze = smoothstep(0.42, 0.92, local.y);
    float distHaze = mix(0.44, 0.08, in.meta.x);
    float totalHaze = saturate(distHaze * 0.55 + lowerMistyHaze * 0.76);
    float3 hazeColor = mix(localSky, horizon, 0.35);
    col = mix(col, hazeColor, totalHaze);

    return float4(max(0.0, col) * alpha, alpha);
}

// -----------------------------------------------------------------------------
// Draw 3: Continuous 3-Layer Perspective 6-Way Overcast / Rain / Snow / Storm Deck
//         Zero pasted potato cutouts! Seamless rolling stratocumulus & storm
//         streets receding naturally to the horizon with live 3D lightning relighting.
// -----------------------------------------------------------------------------

fragment float4 bakedDeckFragment(BakedFullscreenVertex in [[stage_in]],
                                  constant BakedCloudUniforms &u [[buffer(0)]],
                                  texture2d<float> deckPosTex [[texture(0)]],
                                  texture2d<float> deckNegTex [[texture(1)]]) {
    float deckW = bakedDeckWeight(u);
    if (deckW <= 0.001) return float4(0.0);

    float2 uv = in.uv;
    float bottomFade = bakedBottomFade(uv.y);
    if (bottomFade <= 0.0001) return float4(0.0);

    float3 ray = bakedViewRay(uv, u);
    if (ray.y <= 0.012) return float4(0.0);

    // 3 subtle perspective sky-plane strata give genuine depth parallax across the overcast sky
    float2 pMacro = ray.xz / max(0.085, ray.y + 0.035);
    float2 pMid   = ray.xz / max(0.105, ray.y + 0.055);
    float2 pNear  = ray.xz / max(0.130, ray.y + 0.080);

    float driftA = bakedBoundedPhase(u.clock.y, u.options.z, 0.0055)
                 + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00038);
    float driftB = bakedBoundedPhase(u.clock.y, u.options.z, 0.0085)
                 + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00060);
    float driftC = bakedBoundedPhase(u.clock.y, u.options.z, 0.0120)
                 + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00084);
    float ripplePhase = bakedBoundedPhase(u.clock.x, u.viewport.z, 0.0125) * (2.0 * M_PI_F);

    float2 uvMacro = pMacro * float2(0.095, 0.115) + float2(driftA, driftA * 0.14);
    float2 uvMid   = pMid   * float2(0.165, 0.195) + float2(driftB + 0.37, 0.23 - driftB * 0.10);
    float2 uvNear  = pNear  * float2(0.280, 0.310) + float2(driftC + 0.71, 0.59 + driftC * 0.08);
    uvMid += float2(sin(uvMid.y * 6.2831853 + ripplePhase),
                    cos(uvMid.x * 6.2831853 - ripplePhase)) * 0.008;

    float4 pA = deckPosTex.sample(bakedRepeatSamp, uvMacro);
    float4 nA = deckNegTex.sample(bakedRepeatSamp, uvMacro);
    float4 pB = deckPosTex.sample(bakedRepeatSamp, uvMid);
    float4 nB = deckNegTex.sample(bakedRepeatSamp, uvMid);
    float4 pC = deckPosTex.sample(bakedRepeatSamp, uvNear);
    float4 nC = deckNegTex.sample(bakedRepeatSamp, uvNear);

    float3 dPos = pA.rgb * 0.45 + pB.rgb * 0.37 + pC.rgb * 0.18;
    float3 dNeg = nA.rgb * 0.45 + nB.rgb * 0.37 + nC.rgb * 0.18;
    float  dAO  = nA.a   * 0.45 + nB.a   * 0.37 + nC.a   * 0.18;
    float  rawA = saturate(pA.a * 0.65 + pB.a * 0.55 + pC.a * 0.30);

    // Opaque rain/snow/thunderstorm ceilings reach full opacity (1.0) so distant
    // cirrus & towers behind them are completely concealed while keeping rolling billow relief.
    float opaqueBoost = saturate(u.cloudStructure.w + smoothstep(0.86, 0.96, u.cloudStructure.z) * 0.90);
    float deckAlpha = mix(saturate(rawA * deckW), 1.0, opaqueBoost * smoothstep(0.55, 0.92, deckW)) * bottomFade;
    if (deckAlpha <= 0.0005) return float4(0.0);

    float day = u.atmosphere.x;
    float twilight = u.atmosphere.y;
    float moonlight = saturate(u.moon.z * u.celestial.z);
    float snowFactor = saturate(u.weather.y * (1.0 - u.weather.z));

    float3 horizon;
    (void)bakedSkyColorAt(uv, u, horizon);

    float2 lightUV = day > 0.02 ? float2(fract(u.celestial.x), u.celestial.y) : u.moon.xy;
    float2 sunD = bakedScreenDelta(lightUV, uv) * float2(u.viewport.w, -1.0);
    float3 deckL = normalize(float3(sunD.x * 1.4, mix(0.85, 0.25, twilight), sunD.y * 1.4));
    float lit = bakedEval6Way(dPos, dNeg, deckL);

    float3 lightRay = bakedViewRay(lightUV, u);
    float phase = 0.80 + 0.20 * bakedHgPhase(dot(ray, lightRay), 0.44);

    float3 sunCol = mix(float3(2.45, 1.32, 0.78), float3(1.90, 1.88, 1.86), smoothstep(0.15, 0.72, day));
    float3 directCol = mix(float3(0.055, 0.075, 0.12) * moonlight, sunCol, max(day, twilight * 0.75))
                     * (day * 0.85 + twilight * 0.52 + moonlight * (1.0 - day));

    // Smooth stratus/altostratus has softer tonal relief; overcast/rain/storm rolls behind
    // the 22 velvety billowing storm clouds with luminous silver breaks shining through!
    float sheetSoft = smoothstep(0.84, 1.0, u.morphology.w) * (1.0 - u.weather.z * 0.65);
    float seamGlow = pow(saturate(dPos.g), 1.30);
    float shadeScale = mix(0.80, 1.25, saturate((u.cloudStructure.y - 20.0) / 28.0));
    float billowRelief = saturate((lit * 0.55 + dAO * 0.45 - 0.14) * 1.38);
    float reliefSpan = mix(0.46, 0.20, sheetSoft) * shadeScale;
    float bellyRelief = mix(0.90 - reliefSpan * 0.48, 1.12 + reliefSpan * 0.46, billowRelief);

    // Bright luminous silver-white sky breaks peeking between storm clouds + wintry snow ceiling
    float3 dayDeckBase = mix(float3(0.38, 0.46, 0.56), float3(0.76, 0.84, 0.93), seamGlow);
    dayDeckBase = mix(dayDeckBase, float3(0.66, 0.72, 0.80), snowFactor * 0.52);
    float3 ambientDeck = mix(float3(0.014, 0.022, 0.042) * (0.28 + moonlight * 0.88), dayDeckBase, day);
    // Clean cool plum-lavender twilight overcast (NEVER muddy brown!)
    float3 twOvercast = mix(float3(0.28, 0.26, 0.42), float3(0.72, 0.44, 0.44), seamGlow * 0.72);
    ambientDeck = mix(ambientDeck, twOvercast, twilight * 0.74);

    float stormDark = saturate(1.0 - u.clouds.z * 0.22 - u.weather.z * 0.36);
    float3 deckCol = ambientDeck * bellyRelief * stormDark
                   + directCol * (pow(saturate(lit), 1.15) * 0.34 * phase + seamGlow * 0.20) * (1.0 - u.weather.z * 0.56) * (1.0 - sheetSoft * 0.35);

    // Dramatic 3D 6-way lightning illumination rippling through the rolling storm billows!
    if (u.lightning.z > 0.001 && u.options.y > 0.5) {
        float2 boltDelta = (uv - float2(u.lightning.x, 0.24)) * float2(u.viewport.w, 1.0);
        float atten = exp(-dot(boltDelta, boltDelta) * 4.4) * u.lightning.z;
        float3 boltDir = normalize(float3(-boltDelta.x * 3.5, -0.70, -boltDelta.y * 3.5));
        float bolt6Way = bakedEval6Way(dPos, dNeg, boltDir);
        deckCol += float3(0.76, 0.89, 1.40) * atten * (0.30 + bolt6Way * 2.15);
    }

    float haze = 1.0 - exp(-length(pMacro) * 0.105);
    deckCol = mix(deckCol, horizon * 0.96, haze * 0.84);

    return float4(max(0.0, deckCol) * deckAlpha, deckAlpha);
}

// -----------------------------------------------------------------------------
// Draw 4: True 3D Sky-Plane Perspective Fair-Weather Clusters (36 sprites = 12 clusters)
//         AND Optimized 16-Sprite Soft-Margined Overcast / Rain / Snow / Storm Canopy!
//
//   P0: Real 3D sky-plane projection (worldX, H, worldZ) -> exact 1/Z scale taper,
//       exact perspective parallax, and Beer-Lambert exponential atmospheric haze.
//       Distant clouds stay OPAQUE and blend toward pale horizon sky color.
//   P1: Sky-tinted translucent shadow scatter (luminous blue undersides, zero grey
//       leakage), coherent 3D tangent-space sun vector, tight rim silver lining
//       suppressed on overcast/rain/snow.
//   P2: Zero-VRAM sunlit-top detail-edge crisping via shared noiseVolume (cures
//       3.6x Retina upscaling blur on close-up overhead crests while keeping bases soft).
//   P4: Overcast reduced from 22 huge domes to 16 soft-margined storm underbellies.
// -----------------------------------------------------------------------------

struct BakedSpriteInstance {
    float2 screenCenter;
    float2 screenSize;
    float2 tile;     // col 0..7, row 0..3
    float  worldZ;   // real 3D perspective distance (1.2 overhead .. 10.5 far horizon)
    float  opacity;
    float  mirrored;
    float  rotation;
    float  seed;
    float  overcast;
};

static inline BakedSpriteInstance bakedPlaceSprite(uint instance, constant BakedCloudUniforms &u) {
    BakedSpriteInstance c;
    c.rotation = 0.0;
    c.overcast = 0.0;
    c.worldZ = 2.0;

    float volCover = u.cloudStructure.z;
    if (volCover <= 0.02 || instance >= 36u) {
        c.opacity = 0.0; c.screenCenter = 0.0; c.screenSize = 0.0;
        c.tile = 0.0; c.mirrored = 0.0; c.seed = 0.0;
        return c;
    }

    float aspectDenom = clamp(u.viewport.w, 0.82, 2.25);
    float fi = float(instance);
    float r1 = bakedHash21(float2(fi, 13.7));
    float r2 = bakedHash21(float2(fi, 29.3));
    float r3 = bakedHash21(float2(fi, 53.1));
    float r4 = bakedHash21(float2(fi, 89.7));
    float r5 = bakedHash21(float2(fi, 127.3));
    c.seed = r1 * 19.0 + r2 * 37.0;

    float deckW = bakedDeckWeight(u);
    float overcastBlend = smoothstep(0.42, 0.72, deckW);

    // -------------------------------------------------------------------------
    // MODE A (P4): OPTIMIZED 18-SPRITE SOFT-MARGINED OVERCAST / RAIN / SNOW / STORM
    // Balanced R2 coverage across the full upper/mid sky with soft-topped Row 3
    // storm underbellies & diffuse overcast lighting (zero bright cutout rings!)
    // -------------------------------------------------------------------------
    if (overcastBlend > 0.5) {
        if (instance >= 18u) {
            c.opacity = 0.0; c.screenCenter = 0.0; c.screenSize = 0.0;
            c.tile = 0.0; c.mirrored = 0.0;
            return c;
        }
        float fIdx = float(instance);
        float depthNorm = mix(0.28, 0.96, (fIdx + 0.5) / 18.0);
        c.worldZ = mix(5.5, 1.45, depthNorm);
        c.overcast = overcastBlend;

        float driftScale = mix(0.45, 1.12, depthNorm);
        float drift = bakedBoundedPhase(u.clock.y, u.options.z, 0.0062 * driftScale)
                    + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00058 * driftScale);

        // Full-width R2 distribution across y = -0.04..0.50 (lush balanced canopy, zero empty gaps!)
        float x = fract(fIdx * 0.7548777 + 0.13 + r1 * 0.08 + drift) * 1.44 - 0.22;
        float y = -0.04 + fract(fIdx * 0.5698403 + 0.09) * 0.54 + (r2 - 0.5) * 0.04;

        // Soft-margined Row 3 storm underbellies + Row 0 banks + occasional wispy Row 1 storm scud
        uint family = (instance % 5u == 4u) ? 1u : ((instance % 3u == 0u) ? 0u : 3u);
        uint variant = (instance * 3u + uint(r3 * 8.0)) % 8u;

        float baseH = mix(0.32, 0.54, saturate(1.0 - y * 1.05)) * (0.92 + r3 * 0.22);
        float aspectMul = mix(1.75, 2.20, r4);
        c.rotation = (r5 - 0.5) * 0.08;

        float sheetSoft = smoothstep(0.86, 1.0, u.morphology.w) * (1.0 - u.weather.z * 0.70);
        float modeWeight = smoothstep(0.50, 0.76, overcastBlend);
        float snowLift = saturate(u.weather.y * (1.0 - u.weather.z));
        float baseOp = mix(0.54, 0.78, saturate(1.0 - y * 0.92)) * mix(1.0, 0.54, sheetSoft) * mix(1.0, 0.84, snowLift);

        c.tile = float2(float(variant), float(family));
        c.mirrored = (r2 > 0.5) ? 1.0 : 0.0;
        c.screenCenter = float2(x, y);
        c.screenSize = float2(baseH * aspectMul / aspectDenom, baseH);
        c.opacity = saturate(baseOp * modeWeight * smoothstep(0.18, 0.55, volCover));
        return c;
    }

    // -------------------------------------------------------------------------
    // MODE B (P0): TRUE 3D SKY-PLANE PERSPECTIVE PROJECTION — 12 COMPOUND CLUSTERS
    // Each of the 12 clusters (cluster = instance / 3, ordered far-to-near) owns:
    //   • member 0: Primary multi-archetype flat-bottomed cumulus body
    //   • member 1: Overlapping asymmetric companion shoulder (breaks single-stamp look!)
    //   • member 2: Smaller leeward wind-sheared breaking wisp (Row 1)
    // All projected from 3D world ceiling (worldX, H=1, worldZ) via exact 1/Z taper!
    // -------------------------------------------------------------------------
    float fairWeight = 1.0 - smoothstep(0.26, 0.52, overcastBlend);
    float lowerAltShift = saturate((1.45 - u.morphology.x) / 0.50) * 0.035;
    float cover = volCover;
    float towerHide = 1.0 - smoothstep(0.05, 0.35, u.convection.x);

    uint cluster = instance / 3u; // 0 = far horizon (Z=10.2) .. 11 = close overhead (Z=1.24)
    uint member  = instance % 3u; // 0 = core, 1 = shoulder lobe, 2 = breaking wisp

    float fc = float(cluster);
    float cr1 = bakedHash21(float2(fc, 17.3));
    float cr2 = bakedHash21(float2(fc, 43.9));
    float cr3 = bakedHash21(float2(fc, 71.1));

    // Exponentially spaced 3D distances from horizon (y~0.70) smoothly up to close overhead (y~0.04)!
    const float clusterZ[12] = {
        10.20, 8.20, 6.60, 5.30,
         4.25, 3.48, 2.88, 2.40,
         2.02, 1.72, 1.48, 1.32
    };
    // Curving perspective cloud lanes across the visible frustum (tightly framed on-screen;
    // frames the daytime sun at (0.72, 0.23) peeking right off cluster 10's glowing silver-lined edge!)
    const float clusterBaseX[12] = {
        0.16, 0.62, 0.86, 0.36,
        0.74, 0.14, 0.48, 0.88,
        0.22, 0.44, 0.58, 0.28
    };
    // Slight undulating cloud-base elevation variation so overhead canopy NEVER forms a flat ruler wall!
    const float clusterAlt[12] = {
        0.96, 1.02, 0.98, 1.04,
        0.95, 1.05, 0.96, 1.06,
        0.94, 1.08, 1.12, 1.02
    };

    float baseZ = clusterZ[cluster];
    // Member z-offsets keep compound shoulders slightly behind/in-front of their parent body
    float zOff = (member == 0u) ? 0.0 : ((member == 1u) ? -0.05 * baseZ : 0.04 * baseZ);
    float worldZ = max(1.12, baseZ + zOff);
    c.worldZ = worldZ;

    // Single physical world-space wind speed -> exact 1/baseZ perspective parallax!
    // Pass per-cluster rate directly into bakedBoundedPhase so hour-boundary clock splits stay 100% continuous!
    float clusterRate = 1.0 / (baseZ * 0.78);
    float screenDrift = bakedBoundedPhase(u.clock.y, u.options.z, 0.0085 * clusterRate)
                      + bakedBoundedPhase(u.clock.x, u.viewport.z, 0.00085 * clusterRate);
    // Tight 1.24 frustum wrap keeps nearly every active cluster visibly inside the viewport
    float clusterScreenX = fract(clusterBaseX[cluster] + screenDrift) * 1.24 - 0.12;

    // Exact 3D sky-plane vertical projection (matches bakedViewRay horizon at y~0.80!)
    float H = clusterAlt[cluster];
    float clusterScreenY = 0.795 - (H / baseZ) * 0.93 + lowerAltShift * saturate(2.5 / baseZ);

    // Exact 1/Z perspective height scaling (world height ~0.68..0.82 -> 0.07 at horizon .. 0.60 overhead!)
    float clusterWorldH = mix(0.76, 0.66, cr1) * (0.92 + cr2 * 0.16);
    float coreScreenH = clusterWorldH / worldZ;

    // Compound member offsets & tile choices
    float sideDir = (cr3 > 0.5) ? 1.0 : -1.0;
    float baseH = coreScreenH;
    float aspectMul = 1.42;
    float x = clusterScreenX;
    float y = clusterScreenY;
    uint family = (baseZ > 3.1) ? 2u : 0u;
    uint variant = (cluster * 3u + uint(cr1 * 8.0)) % 8u;
    bool isFractus = false;
    bool isFar = (baseZ > 4.6);

    if (member == 0u) {
        // Primary flat-bottomed cumulus body (Rows 0 & 2 diverse 4-archetype silhouettes)
        aspectMul = mix(1.36, 1.62, r4) * mix(1.0, 1.18, saturate((baseZ - 3.5) / 6.5));
        c.rotation = (r5 - 0.5) * 0.04;
    } else if (member == 1u) {
        // Overlapping asymmetrical companion shoulder / secondary turret!
        family = (baseZ > 3.8) ? 2u : 0u;
        variant = (cluster * 5u + 3u) % 8u;
        baseH = coreScreenH * (0.68 + r3 * 0.18);
        aspectMul = mix(1.32, 1.58, r4);
        float coreScreenW = coreScreenH * 1.48 / aspectDenom;
        x = clusterScreenX + sideDir * coreScreenW * (0.34 + r1 * 0.16);
        y = clusterScreenY + (r2 - 0.35) * coreScreenH * 0.16;
        c.rotation = (r5 - 0.5) * 0.07;
    } else {
        // Feathery wind-sheared breaking wisp peeling off the leeward flank (Row 1)!
        isFractus = true;
        family = 1u;
        variant = (cluster * 7u + 1u) % 8u;
        baseH = coreScreenH * (0.48 + r3 * 0.18);
        aspectMul = 1.52 + r4 * 0.32;
        float coreScreenW = coreScreenH * 1.48 / aspectDenom;
        x = clusterScreenX - sideDir * coreScreenW * (0.44 + r1 * 0.22);
        y = clusterScreenY + (r2 - 0.45) * coreScreenH * 0.28;
        c.rotation = (r5 - 0.5) * 0.18;
    }

    // Coverage activation: primary bodies spawn first, companion shoulders & wisps fill in smoothly!
    float clusterRank = fract(fc * 0.381966 + 0.07);
    float memberDelay = (member == 0u) ? 0.0 : ((member == 1u) ? 0.09 : 0.14);
    float spawnAt = clusterRank * 0.44 + memberDelay + 0.03;
    float act = smoothstep(spawnAt, spawnAt + 0.22, cover);

    // Only fade far horizon clusters (Z >= 4.25, y >= 0.56) when Towering Cumulus rises from the horizon
    // so foreground/upper clouds (y < 0.35) remain 100% unchanged!
    if (cluster < 5u) {
        act *= towerHide;
    }

    // Keep distant & mid clouds SOLID/OPAQUE (zero ghostly alpha fade!) — haze handles distance blending!
    float finalOpacity = saturate(act);
    if (!isFractus) {
        baseH *= mix(0.72, 1.0, smoothstep(0.0, 0.55, finalOpacity));
        finalOpacity = smoothstep(0.03, 0.16, finalOpacity) * (isFar ? 0.94 : 1.0);
    } else {
        baseH *= mix(0.78, 1.0, smoothstep(0.0, 0.55, finalOpacity));
        finalOpacity = smoothstep(0.04, 0.20, finalOpacity) * 0.88;
    }
    finalOpacity *= fairWeight;

    c.tile = float2(float(variant), float(family));
    c.mirrored = (r2 > 0.5) ? 1.0 : 0.0;
    c.screenCenter = float2(x, y);
    c.screenSize = float2(baseH * aspectMul / aspectDenom, baseH);
    c.opacity = finalOpacity;
    return c;
}

struct BakedSpriteVertexOut {
    float4 position [[position]];
    float2 localUV;
    float2 screenUV;
    float2 tile [[flat]];
    float4 meta [[flat]];   // worldZ, opacity, mirrored, seed
    float2 extra [[flat]];  // rotation, overcastBlend
};

vertex BakedSpriteVertexOut bakedCloudSpriteVertex(uint vid [[vertex_id]],
                                                   uint instance [[instance_id]],
                                                   constant BakedCloudUniforms &u [[buffer(0)]]) {
    const float2 corners[6] = {
        float2(0,0), float2(1,0), float2(0,1),
        float2(0,1), float2(1,0), float2(1,1)
    };
    BakedSpriteInstance c = bakedPlaceSprite(instance, u);
    if (c.opacity < 0.004) {
        return { float4(2.0, 2.0, 0.0, 1.0), 0.0, 0.0, 0.0, 0.0, 0.0 };
    }
    // Frustum-cull completely off-screen sprites in vertex shader (saves fragment bandwidth)
    if (c.screenCenter.x + c.screenSize.x * 0.65 < 0.0 || c.screenCenter.x - c.screenSize.x * 0.65 > 1.0) {
        return { float4(2.0, 2.0, 0.0, 1.0), 0.0, 0.0, 0.0, 0.0, 0.0 };
    }
    float2 local = corners[vid];
    float2 centered = (local - 0.5) * float2(c.screenSize.x * u.viewport.w, c.screenSize.y);
    float cr = cos(c.rotation), sr = sin(c.rotation);
    float2 rotated = float2(centered.x * cr - centered.y * sr, centered.x * sr + centered.y * cr);
    float2 uv = c.screenCenter + float2(rotated.x / u.viewport.w, rotated.y);
    float2 sampleLocal = float2(mix(local.x, 1.0 - local.x, c.mirrored), local.y);
    return {
        float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0),
        sampleLocal,
        uv,
        c.tile,
        float4(c.worldZ, c.opacity, c.mirrored, c.seed),
        float2(c.rotation, c.overcast)
    };
}

fragment float4 bakedCloudSpriteFragment(BakedSpriteVertexOut in [[stage_in]],
                                         constant BakedCloudUniforms &u [[buffer(0)]],
                                         texture2d<float> posAtlas [[texture(0)]],
                                         texture2d<float> negAtlas [[texture(1)]],
                                         texture3d<float> detailNoise [[texture(2)]]) {
    float bottomFade = bakedBottomFade(in.screenUV.y);
    if (bottomFade <= 0.0001) discard_fragment();

    float2 local = in.localUV;
    float edgeMask = smoothstep(0.03, 0.22, min(min(local.x, 1.0 - local.x), min(local.y, 1.0 - local.y)));
    float morphT = bakedBoundedPhase(u.clock.x, u.viewport.z, 0.035) * (2.0 * M_PI_F) + in.meta.w;
    float2 morph = float2(sin(local.y * 7.5 + morphT) + 0.5 * cos(local.x * 9.0 - morphT * 0.7),
                          cos(local.x * 6.8 - morphT * 0.85) + 0.5 * sin(local.y * 8.2 + morphT * 0.6)) * (0.0034 * edgeMask);
    float2 tileLocal = clamp(local + morph, 0.004, 0.996);
    float2 atlasUV = (in.tile + tileLocal) * float2(0.125, 0.25);

    float worldZ = max(1.0, in.meta.x);
    float overcastAmt = in.extra.y;
    // Exact Beer-Lambert exponential atmospheric haze from real 3D worldZ!
    float aerial = saturate((1.0 - exp(-max(0.0, worldZ - 1.05) * 0.24)) * (1.0 - overcastAmt * 0.62));

    // ZERO mip-blur on close/mid clouds; only a whisper (0.25) beyond Z > 7.0
    float distBlur = smoothstep(5.5, 10.5, worldZ) * (1.0 - overcastAmt) * 0.25;
    float4 posSample = posAtlas.sample(bakedAtlasSamp, atlasUV, bias(distBlur));
    float4 negSample = negAtlas.sample(bakedAtlasSamp, atlasUV, bias(distBlur));

    float rawAlpha = posSample.a;
    if (rawAlpha < 0.004) discard_fragment();

    float3 posL = posSample.rgb;
    float3 negL = negSample.rgb;
    if (in.meta.z > 0.5) {
        float tmp = posL.x; posL.x = negL.x; negL.x = tmp;
    }
    float ao = negSample.a;

    float day = u.atmosphere.x;
    float twilight = u.atmosphere.y;
    float moonlight = saturate(u.moon.z * u.celestial.z);
    float snowFactor = saturate(u.weather.y * (1.0 - u.weather.z));

    float3 horizon;
    float3 localSky = bakedSkyColorAt(in.screenUV, u, horizon);

    // -------------------------------------------------------------------------
    // P1: Coherent 3D Tangent-Space Sun Vector (fixes top-down bias & mirror sign!)
    //   • Near sun (cosTheta -> 1): true backlighting (L.z -> -0.95) -> cool
    //     translucent backlit core + blazing tight Mie silver-lined outer rim
    //   • Far from sun: true lateral side-lighting across the entire 3D sky!
    // -------------------------------------------------------------------------
    float2 lightUV = day > 0.02 ? float2(fract(u.celestial.x), u.celestial.y) : u.moon.xy;
    float3 ray = bakedViewRay(in.screenUV, u);
    float3 lightRay = bakedViewRay(lightUV, u);
    float cosTheta = dot(ray, lightRay);

    float3 rightVec = normalize(cross(float3(0.0, 1.0, 0.0), ray));
    float3 upVec = cross(ray, rightVec);
    float lx = dot(lightRay, rightVec);
    float ly = dot(lightRay, upVec);
    float lz = mix(0.42, -0.95, smoothstep(0.58, 0.985, cosTheta));

    float rot = in.meta.z > 0.5 ? -in.extra.x : in.extra.x;
    float cr = cos(rot), sr = sin(rot);
    float2 rotL = float2(lx * cr - ly * sr, lx * sr + ly * cr);
    float3 fairL = normalize(float3(rotL.x * 2.5, rotL.y * 1.55 + 0.04 * day, lz));
    // Overcast/rain/snow skies diffuse sunlight from above rather than backlit point-source silhouettes
    // (eliminating dark-core + bright-white perimeter cutout halos on overlapping storm sprites!)
    float3 overcastL = normalize(float3(rotL.x * 0.45, 0.82, 0.52));
    float3 L = normalize(mix(fairL, overcastL, overcastAmt));
    float direct6Way = bakedEval6Way(posL, negL, L);

    // -------------------------------------------------------------------------
    // P2: Zero-VRAM Sunlit-Top Detail-Edge Crisping (cures 3.6x Retina upscaling blur!)
    // Sharpen ONLY the convective upper silhouette ridges (high +Y / low -Y exposure,
    // strictly sun-direction invariant!) on magnified close-up clouds via shared noiseVolume,
    // keeping undersides & leeward wisps soft and feathery!
    // -------------------------------------------------------------------------
    float topCrispMask = smoothstep(0.38, 0.78, posL.g)
                       * smoothstep(0.78, 0.36, negL.g)
                       * smoothstep(4.2, 1.35, worldZ)
                       * (1.0 - overcastAmt);
    if (topCrispMask > 0.01 && rawAlpha > 0.02 && rawAlpha < 0.98) {
        float2 dUV = tileLocal * 2.6 + float2(in.tile.x * 0.37, in.tile.y * 0.53);
        float detail = detailNoise.sample(bakedRepeatSamp, float3(dUV, fract(in.meta.w * 0.13))).r;
        float carved = smoothstep(0.16 + (detail - 0.5) * 0.34, 0.56 + (detail - 0.5) * 0.24, rawAlpha);
        rawAlpha = mix(rawAlpha, carved, topCrispMask * 0.84);
    }

    // Overcast storm billows fade cleanly into the lower deck before y = 0.60 so combined
    // opacity respects bakedBottomFade; distant fair clouds stay solid until dock fade!
    float spriteFade = overcastAmt > 0.05
        ? bottomFade * (1.0 - smoothstep(0.50, 0.595, in.screenUV.y))
        : pow(bottomFade, 1.35);
    float alpha = saturate(rawAlpha * in.meta.y) * spriteFade;
    if (alpha < 0.002) discard_fragment();

    // Creamy white daylight & warm rose-gold twilight direct sunlight
    float3 daySunCol = float3(2.42, 2.38, 2.32);
    float3 twSunCol  = float3(2.90, 1.48, 0.78);
    float3 sunColor  = mix(twSunCol, daySunCol, smoothstep(0.18, 0.78, day) * (1.0 - twilight * 0.78));
    float3 directColor = mix(float3(0.080, 0.112, 0.185) * moonlight, sunColor, max(day, twilight * 0.85))
                       * (day * 1.04 + twilight * 0.82 + moonlight * (1.0 - day));

    // P1: Sky-tinted luminous water-vapor shadows (strong bounced blue sky light, ZERO grey stone!)
    float3 fairSkyTop = mix(localSky * 1.45, float3(0.46, 0.70, 1.08), 0.48);
    float3 overcastSkyTop = mix(float3(0.32, 0.39, 0.49), float3(0.55, 0.62, 0.72), snowFactor * 0.55);
    float3 skyTopAmb = mix(float3(0.012, 0.020, 0.044) * (0.28 + moonlight * 0.85),
                           mix(fairSkyTop, overcastSkyTop, overcastAmt * 0.86), day);
    skyTopAmb = mix(skyTopAmb, float3(0.28, 0.32, 0.60), twilight * 0.86);

    float3 fairGround = mix(localSky * 0.82, float3(0.20, 0.40, 0.74), 0.52);
    float3 overcastGround = mix(float3(0.20, 0.25, 0.32), float3(0.42, 0.48, 0.56), snowFactor * 0.52);
    float3 groundBounce = mix(float3(0.008, 0.013, 0.026) * (0.25 + moonlight * 0.6),
                              mix(fairGround, overcastGround, max(overcastAmt * 0.86, u.clouds.z * 0.65)), day);
    float sunProximity = smoothstep(0.20, 0.95, cosTheta);
    float3 twBounce = mix(float3(0.26, 0.26, 0.48), float3(1.10, 0.52, 0.36), sunProximity);
    groundBounce = mix(groundBounce, twBounce, twilight * 0.88);

    // Route internal multi-scatter through sky-tinted translucent bounce instead of neutral white!
    float3 ambient = skyTopAmb * (0.18 + 0.64 * posL.g)
                   + groundBounce * (0.22 + 0.54 * negL.g)
                   + mix(groundBounce, skyTopAmb, 0.55) * (0.20 * ao + 0.22 * direct6Way * (1.0 - overcastAmt * 0.60));

    // Distance compresses internal shadow contrast naturally (far clouds lose contrast before color-merging!)
    float baseContrast = bakedShadeContrast(u) * mix(1.06, 0.88, overcastAmt);
    float distContrast = mix(baseContrast, 0.45, aerial * 0.82);
    // Clean single-scatter threshold keeps neutral-white direct light OUT of shadowed undersides!
    float directSun = pow(saturate((direct6Way - 0.15) / 0.85), distContrast * 1.12);

    float hgSoft = bakedHgPhase(cosTheta, 0.56);
    float weatherDim = saturate(1.0 - u.clouds.z * 0.32 - u.weather.z * 0.40);
    float ambGain = mix(0.48, 0.66, overcastAmt) * mix(1.0, 0.78, u.clouds.z) * mix(1.0, 0.66, u.weather.z);
    float3 cloudLight = ambient * ambGain
                      + directColor * directSun * (1.02 + 0.20 * hgSoft * 0.28) * weatherDim * mix(1.0, 0.50, overcastAmt);

    // P1: Tight forward-scattered Mie silver lining clinging strictly to thin sunlit rims near the sun,
    // suppressed on overcast/rain/snow so overlapping storm clouds NEVER show glowing cutout halos!
    float hgTight = bakedHgPhase(cosTheta, 0.76);
    float thinRim = smoothstep(0.95, 0.10, rawAlpha); // zero interior floor!
    float nearSunMask = smoothstep(0.72, 0.985, cosTheta);
    float silverLining = saturate(negL.b * 0.85 + direct6Way * 0.22) * thinRim * nearSunMask
                       * saturate(hgTight * 0.16) * (1.0 - overcastAmt * 0.94);
    cloudLight += directColor * silverLining * (2.65 * weatherDim);

    // Subtle canopy unity gradient (hue-preserving — doesn't turn bottoms grey)
    float canopyShade = mix(1.04, 0.94, smoothstep(0.0, 0.50, in.screenUV.y));
    cloudLight *= canopyShade;

    // Dramatic 3D 6-way lightning illumination rippling across storm billows!
    if (u.lightning.z > 0.001 && u.options.y > 0.5) {
        float2 boltDelta = (float2(u.lightning.x, 0.24) - in.screenUV) * float2(u.viewport.w, 1.0);
        float bAtten = exp(-dot(boltDelta, boltDelta) * 4.2) * u.lightning.z;
        float3 boltL = normalize(float3(boltDelta.x * 2.8, -boltDelta.y * 2.8 - 0.35, 0.35));
        float b6 = bakedEval6Way(posL, negL, boltL);
        cloudLight += float3(0.78, 0.90, 1.45) * bAtten * (0.28 + b6 * 2.25);
    }

    // P0: Exact Beer-Lambert atmospheric haze shifts distant opaque clouds into pale horizon color!
    float3 horizonScatter = mix(localSky, horizon, 0.65) * mix(1.03, 1.0, twilight);
    cloudLight = mix(cloudLight, horizonScatter, aerial * mix(0.88, 0.45, overcastAmt));

    return float4(max(0.0, cloudLight) * alpha, alpha);
}
