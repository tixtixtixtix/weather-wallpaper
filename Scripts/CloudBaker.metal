// Offline high-precision 6-way volumetric cloud lightmap baker.
// Incorporates verified professional cloud VFX techniques:
//   1. Cohesive panoramic upper-sky cumulus banks & ragged flanking shoulders (4096x2048, 32 tiles)
//   2. Dedicated Thermal-Plume Towering Cumulus (Cumulus Congestus) tall portrait 6-way atlas (2048x1024, 4x 512x1024)
//   3. Seamless 6-way overcast/storm deck (1024x1024) + silky feathery cirrus strip (2048x1024)
#include <metal_stdlib>
using namespace metal;

// -----------------------------------------------------------------------------
// Periodic 3D & 2D Noise Primitives
// -----------------------------------------------------------------------------

float3 hash33(float3 p) {
    p = fract(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

float hash31(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}

float3 wrapCell(float3 c, float period) {
    return fmod(fmod(c, period) + period, period);
}

float periodicPerlin(float3 p, float period) {
    float3 i = floor(p);
    float3 f = fract(p);
    float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float res = 0.0;
    for (int z = 0; z < 2; ++z) {
        for (int y = 0; y < 2; ++y) {
            for (int x = 0; x < 2; ++x) {
                float3 o = float3(x, y, z);
                float3 g = normalize(hash33(wrapCell(i + o, period)) * 2.0 - 1.0 + 1e-4);
                float3 d = f - o;
                float w = (x ? u.x : 1.0 - u.x) * (y ? u.y : 1.0 - u.y) * (z ? u.z : 1.0 - u.z);
                res += dot(g, d) * w;
            }
        }
    }
    return saturate(res * 0.90 + 0.5);
}

float periodicWorley(float3 p, float period) {
    float3 i = floor(p);
    float3 f = fract(p);
    float minD2 = 4.0;
    for (int z = -1; z <= 1; ++z) {
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                float3 o = float3(x, y, z);
                float3 cell = wrapCell(i + o, period);
                float3 pt = hash33(cell);
                float3 diff = o + pt - f;
                minD2 = min(minD2, dot(diff, diff));
            }
        }
    }
    return saturate(1.0 - minD2 * 0.88);
}

float perlinFbm(float3 uvw, float baseFreq) {
    float sum = 0.0, amp = 0.5, norm = 0.0;
    float freq = baseFreq;
    for (int i = 0; i < 4; ++i) {
        sum += periodicPerlin(uvw * freq, freq) * amp;
        norm += amp;
        freq *= 2.0;
        amp *= 0.5;
    }
    return sum / norm;
}

float remap(float v, float lo, float hi, float nlo, float nhi) {
    return nlo + (saturate((v - lo) / max(1e-5, hi - lo))) * (nhi - nlo);
}

// 128^3 3D Cauliflower Billow Volume
kernel void generateShapeVolume(texture3d<float, access::write> out [[texture(0)]],
                                uint3 gid [[thread_position_in_grid]]) {
    uint3 dim = uint3(out.get_width(), out.get_height(), out.get_depth());
    if (any(gid >= dim)) return;
    float3 uvw = (float3(gid) + 0.5) / float3(dim);

    float p4  = perlinFbm(uvw, 4.0);
    float w4  = periodicWorley(uvw * 4.0, 4.0);
    float w8  = periodicWorley(uvw * 8.0, 8.0);
    float w16 = periodicWorley(uvw * 16.0, 16.0);
    float w32 = periodicWorley(uvw * 32.0, 32.0);
    float p8  = periodicPerlin(uvw * 8.0, 8.0);
    float p16 = periodicPerlin(uvw * 16.0, 16.0);

    float r = saturate(w4 * 0.52 + p4 * 0.36 + w8 * 0.12);
    float g = saturate(w8 * 0.68 + w16 * 0.22 + p8 * 0.10);
    float b = saturate(w16 * 0.64 + w32 * 0.28 + p16 * 0.08);
    float a = saturate(w32 * 0.55 + periodicPerlin(uvw * 32.0, 32.0) * 0.45);
    out.write(float4(r, g, b, a), gid);
}

// 64^3 Gentle Low-Frequency Macro Curl + lacy FBM
kernel void generateCurlVolume(texture3d<float, access::write> out [[texture(0)]],
                               uint3 gid [[thread_position_in_grid]]) {
    uint3 dim = uint3(out.get_width(), out.get_height(), out.get_depth());
    if (any(gid >= dim)) return;
    float3 uvw = (float3(gid) + 0.5) / float3(dim);

    const float eps = 1.0 / 64.0;
    const float freq = 3.0;

    auto psi = [&](float3 q) -> float3 {
        float x = periodicPerlin(q * freq, freq) * 0.78
                + periodicPerlin(q * freq * 2.0 + float3(1.7, 2.3, 0.9), freq * 2.0) * 0.22;
        float y = periodicPerlin(q * freq + float3(3.1, 1.4, 2.8), freq) * 0.78
                + periodicPerlin(q * freq * 2.0 + float3(0.5, 4.1, 1.3), freq * 2.0) * 0.22;
        float z = periodicPerlin(q * freq + float3(2.2, 3.7, 0.6), freq) * 0.78
                + periodicPerlin(q * freq * 2.0 + float3(3.9, 0.8, 2.7), freq * 2.0) * 0.22;
        return float3(x, y, z);
    };

    float3 dx = (psi(uvw + float3(eps, 0, 0)) - psi(uvw - float3(eps, 0, 0))) / (2.0 * eps);
    float3 dy = (psi(uvw + float3(0, eps, 0)) - psi(uvw - float3(0, eps, 0))) / (2.0 * eps);
    float3 dz = (psi(uvw + float3(0, 0, eps)) - psi(uvw - float3(0, 0, eps))) / (2.0 * eps);

    float3 curl = float3(dy.z - dz.y, dz.x - dx.z, dx.y - dy.x) * 0.14;
    float lacy = periodicPerlin(uvw * 6.0, 6.0) * 0.45
               + periodicPerlin(uvw * 12.0, 12.0) * 0.35
               + periodicPerlin(uvw * 24.0, 24.0) * 0.20;
    out.write(float4(curl, lacy), gid);
}

constexpr sampler volSamp(coord::normalized, address::repeat, filter::linear);

float smin(float a, float b, float k) {
    float h = saturate(0.5 + 0.5 * (b - a) / k);
    return mix(b, a, h) - k * h * (1.0 - h);
}

float smax(float a, float b, float k) {
    return -smin(-a, -b, k);
}

float sdEllipsoid(float3 p, float3 c, float3 r) {
    float3 q = (p - c) / r;
    float k0 = length(q);
    float k1 = length(q / r);
    return k0 * (k0 - 1.0) / max(k1, 1e-4);
}

float sdCapsule(float3 p, float3 a, float3 b, float ra, float rb) {
    float3 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / max(1e-5, dot(ba, ba)));
    return length(pa - ba * h) - mix(ra, rb, h);
}

float multiScatterLight(float opticalDepth) {
    // Soft, velvety multi-scattering curve: rich 3D volume and creamy luminous
    // vaporous interiors without dark charcoal mud or harsh crunchy crevices.
    float lum = exp(-opticalDepth * 1.28) * 0.48
              + exp(-opticalDepth * 0.38) * 0.34
              + exp(-opticalDepth * 0.10) * 0.18;
    return saturate(lum);
}

// -----------------------------------------------------------------------------
// 1. Diverse Multi-Archetype 6-Way Cloud Atlas (4096x2048, 8x4 = 32 tiles)
//    P3 Audit Fix:
//      • Breaks the single-turret "cupcake" template with 4 distinct archetypes
//        across Rows 0 & 2 + genuinely detached leeward breaking wisps
//      • True asymmetric edge extinction: dense razor-crisp convective upper
//        tops (`edgeSoft = 0.018`) vs. lower-density feathery dissolving bases
//        and leeward flanks (`22-30px` soft gradient)
//      • Row 1: Elongated wind-sheared ragged fractus wisps (zero centered ovals)
//      • Row 3: Soft-margined undulating stratocumulus & storm underbellies
//        (eliminates hard overlapping saucer rims in overcast/rain/snow/storm)
// -----------------------------------------------------------------------------

float sampleHeroCloud(float3 p, uint family, uint variant,
                      texture3d<float> shapeVol, texture3d<float> curlVol) {
    float seed = float(family * 8 + variant) * 23.17 + 7.43;
    float3 r0 = hash33(float3(seed, 1.3, 7.1));
    float3 r1 = hash33(float3(seed, 5.7, 2.9));
    float3 r2 = hash33(float3(seed, 9.2, 6.4));

    float windSign = (variant % 2 == 0 ? 1.0 : -1.0);
    float shearDir = windSign * (0.14 + r0.y * 0.22);
    float hNorm = saturate((p.y + 0.62) / 1.56);
    float3 q = p;
    q.x -= shearDir * hNorm * hNorm;

    // Leeward side (downwind) softens & shears into wispy fragments; windward top stays crisp!
    float leeward = smoothstep(-0.18, 0.85, q.x * windSign);

    float d = 10.0;
    float baseY = -0.44;
    bool useFlatBase = true;
    bool isStormBelly = false;
    float dispMacro = 0.36;
    float dispCauli = 0.27;
    float dispFine  = 0.13;
    float dispMicro = 0.062;
    float macroWarp = 0.14;
    float crispTop  = 0.019;
    float softEdge  = 0.165;
    float lacyErode = 0.18;
    float densGain  = 22.0;

    if (family == 0) {
        // ROW 0: 4 Distinct Fair-Weather Cumulus Archetypes (2 variants each) + detached leeward wisps!
        uint archetype = variant / 2u;
        baseY = -0.46 + (r0.z - 0.5) * 0.08;

        if (archetype == 0u) {
            // Archetype A: Wide twin-peaked flat-base bank with dramatic saddle & breaking wisp
            d = smin(d, sdCapsule(q, float3(-1.02, baseY + 0.14, 0.0), float3(0.88, baseY + 0.12, 0.0), 0.24, 0.18), 0.16);
            d = smin(d, sdCapsule(q, float3(-windSign * 0.54, baseY + 0.22, 0.04),
                                  float3(-windSign * 0.48, baseY + 0.78 + r0.y * 0.16, 0.02), 0.38, 0.30), 0.15);
            d = smin(d, sdEllipsoid(q, float3(-windSign * 0.46, baseY + 0.84 + r0.y * 0.16, 0.0), float3(0.35, 0.34, 0.34)), 0.14);
            d = smin(d, sdEllipsoid(q, float3(windSign * 0.46, baseY + 0.52 + r1.y * 0.18, -0.04), float3(0.38, 0.36, 0.34)), 0.15);
            d = smin(d, sdEllipsoid(q, float3(0.0, baseY + 0.28 + r2.y * 0.12, 0.10), float3(0.32, 0.22, 0.28)), 0.16);
        } else if (archetype == 1u) {
            // Archetype B: Steep windward cauliflower tower tapering into long wind-sheared leeward plume
            float towerX = -windSign * (0.48 + r0.x * 0.18);
            d = smin(d, sdCapsule(q, float3(towerX, baseY + 0.20, 0.0),
                                  float3(towerX + windSign * 0.14, baseY + 0.90 + r0.y * 0.12, 0.0), 0.42, 0.32), 0.15);
            d = smin(d, sdEllipsoid(q, float3(towerX + windSign * 0.12, baseY + 0.96, 0.02), float3(0.36, 0.35, 0.36)), 0.14);
            d = smin(d, sdCapsule(q, float3(towerX, baseY + 0.18, 0.0),
                                  float3(windSign * 0.88, baseY + 0.26 + r1.y * 0.14, 0.04), 0.32, 0.14), 0.16);
            d = smin(d, sdEllipsoid(q, float3(windSign * 0.16, baseY + 0.44 + r2.y * 0.16, 0.08), float3(0.34, 0.28, 0.32)), 0.15);
        } else if (archetype == 2u) {
            // Archetype C: Stepped 3-turret rising convective ridge (diagonal staircase silhouette!)
            d = smin(d, sdCapsule(q, float3(-0.98, baseY + 0.14, 0.0), float3(0.92, baseY + 0.14, 0.0), 0.22, 0.20), 0.16);
            for (int i = 0; i < 3; ++i) {
                float fi = float(i);
                float3 ri = hash33(float3(seed + 4.1, fi * 5.7, 13.2));
                float cx = -windSign * (0.64 - fi * 0.56) + (ri.x - 0.5) * 0.14;
                float ch = mix(0.86, 0.38, fi / 2.0) + (ri.y - 0.5) * 0.12;
                float rad = mix(0.36, 0.24, fi / 2.0);
                d = smin(d, sdCapsule(q, float3(cx, baseY + 0.16, 0.0), float3(cx, baseY + ch, (ri.z - 0.5) * 0.14),
                                      rad * 1.1, rad * 0.88), 0.14);
            }
        } else {
            // Archetype D: Broad porous broken cumulus cluster with concave sky-bay & flanking sub-turrets
            d = smin(d, sdEllipsoid(q, float3(-windSign * 0.58, baseY + 0.40, 0.02), float3(0.46, 0.42, 0.40)), 0.14);
            d = smin(d, sdEllipsoid(q, float3(windSign * 0.24, baseY + 0.58 + r0.y * 0.18, -0.04), float3(0.42, 0.44, 0.38)), 0.15);
            d = smin(d, sdEllipsoid(q, float3(-windSign * 0.12, baseY + 0.22, 0.08), float3(0.36, 0.20, 0.30)), 0.14);
            d = smin(d, sdEllipsoid(q, float3(windSign * 0.72, baseY + 0.28 + r1.y * 0.14, 0.06), float3(0.28, 0.22, 0.26)), 0.12);
        }

        // Genuinely detached breaking wisps off the leeward flank (well inside padX!)
        float wisp1 = sdEllipsoid(q, float3(windSign * (0.96 + r1.x * 0.14), baseY + 0.48 + r1.y * 0.24, 0.04),
                                  float3(0.18, 0.11, 0.14));
        float wisp2 = sdEllipsoid(q, float3(-windSign * (0.98 + r2.x * 0.10), baseY + 0.22 + r2.y * 0.22, -0.04),
                                  float3(0.16, 0.10, 0.14));
        d = min(d, min(wisp1, wisp2));
        dispMacro = 0.36; dispCauli = 0.28; dispFine = 0.14; dispMicro = 0.064;
        macroWarp = 0.15; crispTop = 0.019; softEdge = 0.175; lacyErode = 0.18; densGain = 22.5;

    } else if (family == 1) {
        // ROW 1: Elongated Wind-Sheared Ragged Fractus Wisps & Shreds (ZERO centered oval blobs!)
        // Tilted, wind-stretched ribbons carved deeply by full-range Perlin FBM so edges dissolve cleanly.
        float3 sq = q;
        sq.y -= sq.x * windSign * (0.14 + r0.x * 0.14); // diagonal wind-shear tilt
        float3 envCenter = float3((r0.x - 0.5) * 0.24, (r0.y - 0.5) * 0.10, 0.0);
        float3 envRadius = float3(1.26, 0.42, 0.50);
        float3 rel = (sq - envCenter) / envRadius;
        float rad2 = dot(rel, rel);
        if (rad2 >= 1.15) return 0.0;
        float radialEnv = smoothstep(1.12, 0.12, rad2);

        float3 noiseOffset = float3(r0.x * 6.7, r1.y * 5.9, r2.z * 7.3);
        float3 curlA = curlVol.sample(volSamp, sq * 0.22 + noiseOffset).xyz;
        float3 w = sq + curlA * float3(0.55, 0.26, 0.24);
        w.x *= 0.68; // stretch features horizontally along the wind!

        float pMacroA = curlVol.sample(volSamp, w * 0.24 + noiseOffset * 0.41).a;
        float pMacroB = curlVol.sample(volSamp, w * 0.52 + noiseOffset * 0.89).a;
        float macroNoise = remap(pMacroA * 0.62 + pMacroB * 0.38, 0.41, 0.61, 0.0, 1.0);

        float4 nA = shapeVol.sample(volSamp, w * 0.46 + noiseOffset * 0.5);
        float4 nB = shapeVol.sample(volSamp, w * 1.05 + noiseOffset * 1.1);
        float  lacy = remap(curlVol.sample(volSamp, w * 0.78 + noiseOffset * 1.9).a, 0.38, 0.62, 0.0, 1.0);

        float billow = remap(nA.r * 0.52 + nB.g * 0.48, 0.54, 0.86, 0.0, 1.0);
        float field = radialEnv * (macroNoise * 0.82 + billow * 0.18)
                    + (billow - 0.50) * 0.18
                    - (1.0 - lacy) * 0.26 * (0.60 + 0.60 * leeward)
                    - 0.32;

        float feather = mix(0.08, 0.22, leeward * 0.60 + (1.0 - hNorm) * 0.40);
        float dens = smoothstep(-feather, feather * 1.75, field);
        if (dens <= 0.001) return 0.0;
        dens *= (0.60 + 0.48 * billow);
        float padX = 1.0 - smoothstep(1.24, 1.50, abs(p.x));
        float padY = 1.0 - smoothstep(0.92, 1.16, abs(p.y));
        float padZ = 1.0 - smoothstep(0.82, 1.12, abs(p.z));
        return dens * padX * padY * padZ * 8.2;

    } else if (family == 2) {
        // ROW 2: Receding Flat-Bottomed Cumulus Humilis & Mediocris (4 distinct silhouettes across 8 cols!)
        uint archetype = variant / 2u;
        useFlatBase = true;
        baseY = -0.42 + (r0.z - 0.5) * 0.08;

        if (archetype == 0u) {
            // Single skewed off-center humilis crown + low trailing apron
            float px = -windSign * (0.38 + r0.x * 0.24);
            d = smin(d, sdCapsule(q, float3(-0.92, baseY + 0.10, 0.0), float3(0.86, baseY + 0.08, 0.0), 0.17, 0.11), 0.13);
            d = smin(d, sdCapsule(q, float3(px, baseY + 0.16, 0.0), float3(px + windSign * 0.08, baseY + 0.60 + r0.y * 0.20, 0.0), 0.30, 0.22), 0.13);
            d = smin(d, sdEllipsoid(q, float3(px + windSign * 0.38, baseY + 0.28 + r1.y * 0.14, 0.04), float3(0.28, 0.22, 0.24)), 0.13);
        } else if (archetype == 1u) {
            // Uneven twin-peaked mediocris with open sky dip in the middle
            d = smin(d, sdCapsule(q, float3(-0.98, baseY + 0.10, 0.0), float3(0.94, baseY + 0.10, 0.0), 0.16, 0.15), 0.13);
            d = smin(d, sdEllipsoid(q, float3(-0.56, baseY + 0.44 + r0.y * 0.22, 0.02), float3(0.32, 0.34, 0.30)), 0.13);
            d = smin(d, sdEllipsoid(q, float3(0.46, baseY + 0.34 + r1.y * 0.26, -0.02), float3(0.34, 0.30, 0.30)), 0.13);
            d = smin(d, sdEllipsoid(q, float3(-0.04, baseY + 0.20, 0.06), float3(0.24, 0.16, 0.22)), 0.12);
        } else if (archetype == 2u) {
            // 3-peaked receding cumulus street chain (reads as distant cloud row, NEVER a pancake!)
            d = smin(d, sdCapsule(q, float3(-1.08, baseY + 0.10, 0.0), float3(1.06, baseY + 0.09, 0.0), 0.15, 0.13), 0.12);
            for (int i = 0; i < 3; ++i) {
                float fi = float(i);
                float3 ri = hash33(float3(seed + 8.9, fi * 4.7, 17.3));
                float cx = (fi - 1.0) * 0.74 + (ri.x - 0.5) * 0.18;
                float cy = baseY + 0.28 + ri.y * 0.34;
                d = smin(d, sdEllipsoid(q, float3(cx, cy, (ri.z - 0.5) * 0.18),
                                        float3(0.24 + ri.x * 0.10, 0.24 + ri.y * 0.14, 0.24)), 0.12);
            }
        } else {
            // Broad asymmetrical billowing mediocris with wispy evaporating flank
            d = smin(d, sdCapsule(q, float3(-0.88, baseY + 0.12, 0.0), float3(0.76, baseY + 0.10, 0.0), 0.20, 0.14), 0.14);
            d = smin(d, sdEllipsoid(q, float3(windSign * 0.16, baseY + 0.50 + r0.y * 0.18, 0.0), float3(0.42, 0.38, 0.36)), 0.15);
            d = smin(d, sdEllipsoid(q, float3(-windSign * 0.44, baseY + 0.30 + r1.y * 0.14, 0.05), float3(0.32, 0.24, 0.28)), 0.14);
        }
        // Detached side pufflet for organic silhouettes even at medium distance
        float sideWisp = sdEllipsoid(q, float3(windSign * (0.98 + r2.x * 0.12), baseY + 0.34 + r2.y * 0.24, 0.04),
                                     float3(0.16, 0.10, 0.13));
        d = min(d, sideWisp);
        dispMacro = 0.34; dispCauli = 0.26; dispFine = 0.13; dispMicro = 0.060;
        macroWarp = 0.15; crispTop = 0.020; softEdge = 0.165; lacyErode = 0.18; densGain = 20.5;

    } else {
        // ROW 3: Broad Undulating Soft-Margined Stratocumulus & Storm Underbellies
        // Specifically crafted to overlap seamlessly in Overcast/Rain/Snow/Thunderstorm
        // WITHOUT hard dome rims or paper-cutout silhouettes!
        isStormBelly = true;
        useFlatBase = false;
        d = smin(d, sdEllipsoid(q, float3((r0.x - 0.5) * 0.16, -0.02, 0.0), float3(1.12, 0.52, 0.58)), 0.24);
        for (int i = 0; i < 7; ++i) {
            float fi = float(i);
            float t = (fi + 0.5) / 7.0 * 2.0 - 1.0;
            float3 ri = hash33(float3(seed + 11.1, fi * 3.1, 8.8));
            float cx = t * 0.94 + (ri.x - 0.5) * 0.24;
            float cy = (ri.y - 0.46) * 0.62;
            float cz = (ri.z - 0.5) * 0.42;
            float rx = 0.36 + ri.x * 0.22;
            float ry = 0.26 + ri.y * 0.20;
            d = smin(d, sdEllipsoid(q, float3(cx, cy, cz), float3(rx, ry, rx * 0.80)), 0.22);
        }
        dispMacro = 0.42; dispCauli = 0.24; dispFine = 0.11; dispMicro = 0.045;
        macroWarp = 0.22; crispTop = 0.105; softEdge = 0.190; lacyErode = 0.20; densGain = 12.5;
    }

    float3 noiseOffset = float3(r0.x * 4.3, r1.y * 5.1, r2.z * 3.7);
    if (useFlatBase) {
        float baseWave = shapeVol.sample(volSamp, p * 0.34 + noiseOffset).r;
        float flatCut = (baseY + (baseWave - 0.5) * 0.14) - q.y;
        d = smax(d, flatCut, 0.12);
    }

    if (d > 0.64) return 0.0;

    float3 curlMacro = curlVol.sample(volSamp, q * 0.22 + noiseOffset).xyz;
    float3 shearWarp = curlMacro * (macroWarp * (0.78 + leeward * 0.98));
    shearWarp.x *= (1.0 + leeward * 0.55);
    float3 warped = q + shearWarp;

    float4 nA = shapeVol.sample(volSamp, warped * 0.32 + noiseOffset * 0.5);
    float4 nB = shapeVol.sample(volSamp, warped * 0.68 + noiseOffset * 1.1);
    float4 nC = shapeVol.sample(volSamp, warped * 1.38 + noiseOffset * 1.7);
    float4 nD = shapeVol.sample(volSamp, warped * 2.55 + noiseOffset * 2.3);
    float  lacy = curlVol.sample(volSamp, warped * 1.05 + noiseOffset * 2.1).a;

    // True asymmetric crispness: razor-crisp convective upper crests vs. feathery undersides & leeward flanks!
    float upperCrisp = isStormBelly
        ? 0.22
        : smoothstep(0.28, 0.74, hNorm) * (1.0 - leeward * 0.48);

    float displaced = d;
    displaced -= (nA.r - 0.45) * dispMacro;
    displaced -= (nB.g - 0.48) * dispCauli * (0.62 + 0.62 * upperCrisp);
    displaced -= (nC.b - 0.50) * dispFine * (0.48 + 0.72 * upperCrisp);
    displaced -= (nD.b - 0.52) * dispMicro * upperCrisp;
    float thinMargin = smoothstep(-0.20, 0.20, displaced);
    displaced += (1.0 - lacy) * lacyErode * (0.42 + 1.10 * thinMargin) * mix(1.55, 0.18, upperCrisp);

    float localSoft = mix(softEdge, crispTop, upperCrisp);
    float dens = smoothstep(localSoft, -localSoft * 1.45, displaced);
    if (dens <= 0.001) return 0.0;

    // Asymmetric optical extinction: bases & leeward skirts stay genuinely feathery/soft (lower tau),
    // while bright sunlit convective crests stay dense & razor-crisp like real boiling vapor!
    float asymExtinction = isStormBelly ? 1.0 : mix(0.32, 1.0, upperCrisp);
    dens *= (0.68 + 0.46 * nB.g) * (0.82 + 0.26 * nC.b) * asymExtinction;

    float padX = 1.0 - smoothstep(1.26, 1.50, abs(p.x));
    float padY = 1.0 - smoothstep(0.96, 1.16, abs(p.y));
    float padZ = 1.0 - smoothstep(0.86, 1.12, abs(p.z));
    return dens * padX * padY * padZ * densGain;
}

float traceHeroShadow(float3 p, float3 dir, uint family, uint variant,
                      texture3d<float> shapeVol, texture3d<float> curlVol) {
    float tau = 0.0;
    const int STEPS = 24;
    float t = 0.012, dt = 0.017;
    for (int i = 0; i < STEPS; ++i) {
        float3 sp = p + dir * (t + dt * 0.5);
        if (abs(sp.x) > 1.54 || abs(sp.y) > 1.18 || abs(sp.z) > 1.16) break;
        tau += sampleHeroCloud(sp, family, variant, shapeVol, curlVol) * dt;
        t += dt;
        dt *= 1.13;
        if (tau > 18.0) break;
    }
    return tau;
}

kernel void bakeHeroClouds6Way(texture2d<float, access::write> posOut [[texture(0)]],
                               texture2d<float, access::write> negOut [[texture(1)]],
                               texture3d<float> shapeVol [[texture(2)]],
                               texture3d<float> curlVol [[texture(3)]],
                               constant uint &rowOffset [[buffer(0)]],
                               uint2 gidIn [[thread_position_in_grid]]) {
    uint2 gid = uint2(gidIn.x, gidIn.y + rowOffset);
    uint W = posOut.get_width(), H = posOut.get_height();
    if (gid.x >= W || gid.y >= H) return;

    uint tileSize = 512;
    uint2 tile = gid / tileSize;
    uint variant = tile.x;
    uint family  = tile.y;
    float2 uv = (float2(gid % tileSize) + 0.5) / float(tileSize);
    float2 xy = float2((uv.x - 0.5) * 3.10, (0.5 - uv.y) * 2.40);

    const int STEPS = 148;
    const float zStart = 1.16, zEnd = -1.16;
    const float stepZ = (zStart - zEnd) / float(STEPS);
    float jitter = hash31(float3(float2(gid), float(family * 8 + variant)));

    float transmittance = 1.0;
    float3 accumPos = 0.0, accumNeg = 0.0;
    float accumAO = 0.0, totalTau = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float z = zStart - (float(i) + jitter) * stepZ;
        float3 p = float3(xy.x, xy.y, z);
        float dens = sampleHeroCloud(p, family, variant, shapeVol, curlVol);
        if (dens < 0.002) continue;

        float stepTau = dens * stepZ * 1.55;
        totalTau += stepTau;
        float stepAlpha = 1.0 - exp(-stepTau);
        float weight = transmittance * stepAlpha;

        if (weight > 0.0005) {
            float tauPX = traceHeroShadow(p, float3( 1, 0, 0), family, variant, shapeVol, curlVol);
            float tauNX = traceHeroShadow(p, float3(-1, 0, 0), family, variant, shapeVol, curlVol);
            float tauPY = traceHeroShadow(p, float3( 0, 1, 0), family, variant, shapeVol, curlVol);
            float tauNY = traceHeroShadow(p, float3( 0,-1, 0), family, variant, shapeVol, curlVol);
            float tauPZ = traceHeroShadow(p, float3( 0, 0, 1), family, variant, shapeVol, curlVol);
            float tauNZ = traceHeroShadow(p, float3( 0, 0,-1), family, variant, shapeVol, curlVol);

            float3 lightPos = float3(multiScatterLight(tauPX), multiScatterLight(tauPY), multiScatterLight(tauPZ));
            float3 lightNeg = float3(multiScatterLight(tauNX), multiScatterLight(tauNY), multiScatterLight(tauNZ));
            float powder = 1.0 - 0.14 * exp(-totalTau * 2.6);
            lightPos *= mix(1.0, powder, 0.30);
            lightNeg.xy *= mix(1.0, powder, 0.30);
            lightNeg.z = saturate(multiScatterLight(tauNZ * 0.78) * (0.68 + 0.55 * exp(-totalTau * 0.85)));

            float ao = saturate((lightPos.x + lightPos.y + lightPos.z + lightNeg.x + lightNeg.y + lightNeg.z) / 6.0);
            accumPos += weight * lightPos;
            accumNeg += weight * lightNeg;
            accumAO  += weight * ao;
        }
        transmittance *= (1.0 - stepAlpha);
        if (transmittance < 0.003) break;
    }

    float alpha = saturate(1.0 - transmittance);
    float cleanAlpha = alpha * smoothstep(0.002, 0.018, alpha);
    posOut.write(float4(alpha > 0.001 ? saturate(accumPos / alpha) : float3(0.0), cleanAlpha), gid);
    negOut.write(float4(alpha > 0.001 ? saturate(accumNeg / alpha) : float3(0.0), alpha > 0.001 ? saturate(accumAO / alpha) : 0.0), gid);
}

// -----------------------------------------------------------------------------
// 2. DEDICATED Thermal-Plume Towering Cumulus (Cumulus Congestus) 6-Way Atlas!
//    2048x1024 = 4 Tall Portrait Mountains @ 512x1024 each (1:2 tall aspect!).
//    Directly models rising buoyant thermal-plume turrets with RAZOR-CRISP, dense,
//    hard-edged boiling cauliflower domes & deep shadow crevices (Photos #6-#10!).
// -----------------------------------------------------------------------------

float sampleTowerCongestus(float3 p, uint variant,
                           texture3d<float> shapeVol, texture3d<float> curlVol) {
    // Portrait bounding box: p.x in [-1.55, 1.55], p.y in [-2.10, 2.10], p.z in [-1.25, 1.25]
    float seed = float(variant) * 31.41 + 11.7;
    float3 r0 = hash33(float3(seed, 2.1, 8.7));
    float3 r1 = hash33(float3(seed, 6.4, 3.3));

    float hNorm = saturate((p.y + 1.80) / 3.45);
    float leanDir = (variant % 2 == 0 ? 1.0 : -1.0) * (0.16 + r0.x * 0.14);
    float3 q = p;
    q.x -= leanDir * pow(hNorm, 1.8) * 0.55;

    float d = 10.0;

    // Variant archetypes matching the user's 5 Towering Cumulus reference photos!
    if (variant == 0) {
        // Monumental twin-turret soaring column (inspired by Photo #6: tall dominant right head + bold left shoulder!)
        d = smin(d, sdEllipsoid(q, float3(0.0, -1.25, 0.0), float3(1.18, 0.62, 0.72)), 0.22);
        // Massive left rising secondary thermal turret
        d = smin(d, sdCapsule(q, float3(-0.48, -1.10, 0.08), float3(-0.36, 0.35, 0.06), 0.56, 0.44), 0.18);
        d = smin(d, sdEllipsoid(q, float3(-0.32, 0.48, 0.06), float3(0.46, 0.46, 0.44)), 0.16);
        // Dominant towering right buoyant thermal head punching way up!
        d = smin(d, sdCapsule(q, float3(0.32, -1.05, -0.04), float3(0.38, 1.18, -0.02), 0.60, 0.48), 0.18);
        d = smin(d, sdEllipsoid(q, float3(0.36, 1.38, 0.0), float3(0.48, 0.48, 0.46)), 0.15);
        // Stacked boiling thermal sub-bubbles erupting up the flank!
        d = smin(d, sdEllipsoid(q, float3(0.68, 0.65, 0.12), float3(0.42, 0.40, 0.38)), 0.16);
        d = smin(d, sdEllipsoid(q, float3(-0.02, 0.02, 0.24), float3(0.48, 0.44, 0.42)), 0.16);
    } else if (variant == 1) {
        // Colossal cauliflower mountain / mega-dome (inspired by Photo #9 & #8!)
        d = smin(d, sdEllipsoid(q, float3(0.0, -1.15, 0.0), float3(1.24, 0.68, 0.78)), 0.22);
        // Broad boiling mid-massif of clustered domes
        d = smin(d, sdEllipsoid(q, float3(-0.56, -0.25, 0.10), float3(0.60, 0.58, 0.54)), 0.18);
        d = smin(d, sdEllipsoid(q, float3( 0.52, -0.35, 0.06), float3(0.62, 0.56, 0.52)), 0.18);
        d = smin(d, sdEllipsoid(q, float3( 0.04,  0.22, 0.18), float3(0.68, 0.64, 0.58)), 0.18);
        // Soaring central/offset crisp cauliflower crown
        d = smin(d, sdEllipsoid(q, float3( 0.12,  1.02, 0.04), float3(0.56, 0.60, 0.52)), 0.16);
        d = smin(d, sdEllipsoid(q, float3(-0.34,  0.66, 0.12), float3(0.48, 0.48, 0.44)), 0.16);
        d = smin(d, sdEllipsoid(q, float3( 0.54,  0.54, -0.06), float3(0.44, 0.46, 0.42)), 0.16);
    } else if (variant == 2) {
        // Dramatic slender rising thermal chimney / turkey-tower (inspired by Photo #7!)
        d = smin(d, sdEllipsoid(q, float3(0.0, -1.28, 0.0), float3(1.10, 0.58, 0.68)), 0.22);
        d = smin(d, sdEllipsoid(q, float3(-0.62, -0.78, 0.08), float3(0.50, 0.42, 0.44)), 0.18);
        d = smin(d, sdEllipsoid(q, float3( 0.58, -0.82, -0.06), float3(0.48, 0.40, 0.42)), 0.18);
        // Tall sculpted rising thermal neck & blooming mushrooming crown
        d = smin(d, sdCapsule(q, float3(0.02, -0.95, 0.0), float3(0.10, 1.05, 0.04), 0.54, 0.36), 0.18);
        d = smin(d, sdEllipsoid(q, float3(-0.22, 0.72, 0.12), float3(0.48, 0.40, 0.42)), 0.16);
        d = smin(d, sdEllipsoid(q, float3( 0.24, 1.24, 0.02), float3(0.46, 0.48, 0.44)), 0.15);
        d = smin(d, sdEllipsoid(q, float3( 0.34, 0.20, 0.18), float3(0.40, 0.38, 0.38)), 0.16);
    } else {
        // Massive stepped convective diagonal peak (inspired by Photo #10!)
        d = smin(d, sdEllipsoid(q, float3(0.0, -1.20, 0.0), float3(1.22, 0.64, 0.74)), 0.22);
        d = smin(d, sdEllipsoid(q, float3(-0.64, -0.42, 0.08), float3(0.58, 0.56, 0.52)), 0.18);
        d = smin(d, sdEllipsoid(q, float3(-0.18,  0.42, 0.14), float3(0.62, 0.64, 0.56)), 0.18);
        d = smin(d, sdEllipsoid(q, float3(-0.12,  1.18, 0.04), float3(0.52, 0.56, 0.48)), 0.16);
        d = smin(d, sdEllipsoid(q, float3( 0.48,  0.18, 0.06), float3(0.52, 0.48, 0.46)), 0.18);
        d = smin(d, sdEllipsoid(q, float3( 0.82, -0.45, -0.05), float3(0.44, 0.40, 0.40)), 0.16);
    }

    // 7 additional varied thermal bubbles bubbling along the column for organic irregularity
    for (int i = 0; i < 7; ++i) {
        float fi = float(i);
        float ht = fi / 6.0;
        float3 ri = hash33(float3(seed + 19.7, fi * 4.1, 7.3));
        float cx = (ri.x - 0.5) * mix(1.20, 0.52, ht);
        float cy = -1.05 + ht * 2.25 + (ri.y - 0.5) * 0.24;
        float cz = (ri.z - 0.5) * 0.58;
        float rad = mix(0.42, 0.26, ht) * (0.85 + ri.x * 0.30);
        d = smin(d, sdEllipsoid(q, float3(cx, cy, cz), float3(rad, rad * 0.96, rad * 0.90)), 0.14);
    }

    // Soft misty horizon apron cutoff near the very bottom of the tall portrait tile
    float baseFade = smoothstep(-1.98, -1.25, p.y);
    if (d > 0.65 || baseFade <= 0.001) return 0.0;

    float3 noiseOffset = float3(r0.x * 5.3, r1.y * 4.7, r0.z * 3.9);
    // VERY light macro warp so thermal bubbles keep crisp round cauliflower silhouettes!
    float3 curl = curlVol.sample(volSamp, q * 0.20 + noiseOffset).xyz;
    float3 w = q + curl * 0.11;

    // 4-OCTAVE HARD-EDGED CAULIFLOWER SCULPTING (Matches Photo #9's crisp boiling knuckles!)
    float4 nA = shapeVol.sample(volSamp, w * 0.30 + noiseOffset * 0.5); // huge primary thermal domes
    float4 nB = shapeVol.sample(volSamp, w * 0.64 + noiseOffset * 1.1); // bold cauliflower lobes
    float4 nC = shapeVol.sample(volSamp, w * 1.32 + noiseOffset * 1.7); // tight crisp florets
    float4 nD = shapeVol.sample(volSamp, w * 2.45 + noiseOffset * 2.3); // fine crisp broccoli texture!

    float upperCrisp = smoothstep(0.18, 0.72, hNorm);
    float displaced = d;
    displaced -= (nA.r - 0.45) * 0.36;
    displaced -= (nB.g - 0.48) * 0.28 * (0.78 + 0.45 * upperCrisp);
    displaced -= (nC.b - 0.50) * 0.15 * (0.75 + 0.50 * upperCrisp);
    displaced -= (nD.b - 0.52) * 0.065 * upperCrisp;

    // RAZOR-SHARP opaque boundary on upper convective towers (0.024!!), soft misty dissolution at base!
    float edgeSoft = mix(0.14, 0.024, upperCrisp);
    float dens = smoothstep(edgeSoft, -edgeSoft * 1.4, displaced);
    if (dens <= 0.001) return 0.0;

    dens *= (0.72 + 0.45 * nB.g) * baseFade;

    float padX = 1.0 - smoothstep(1.26, 1.52, abs(p.x));
    float padY = 1.0 - smoothstep(1.75, 2.05, abs(p.y));
    float padZ = 1.0 - smoothstep(0.95, 1.22, abs(p.z));
    return dens * padX * padY * padZ * 22.0; // High optical extinction -> crisp hard cumulus edge!
}

float traceTowerShadow(float3 p, float3 dir, uint variant,
                       texture3d<float> shapeVol, texture3d<float> curlVol) {
    float tau = 0.0;
    const int STEPS = 28;
    float t = 0.010, dt = 0.015; // Ultra-fine initial steps carve dramatic shadows in cauliflower valleys!
    for (int i = 0; i < STEPS; ++i) {
        float3 sp = p + dir * (t + dt * 0.5);
        if (abs(sp.x) > 1.56 || abs(sp.y) > 2.08 || abs(sp.z) > 1.24) break;
        tau += sampleTowerCongestus(sp, variant, shapeVol, curlVol) * dt;
        t += dt;
        dt *= 1.14;
        if (tau > 22.0) break;
    }
    return tau;
}

kernel void bakeTowers6Way(texture2d<float, access::write> posOut [[texture(0)]],
                           texture2d<float, access::write> negOut [[texture(1)]],
                           texture3d<float> shapeVol [[texture(2)]],
                           texture3d<float> curlVol [[texture(3)]],
                           constant uint &colIndex [[buffer(0)]],
                           uint2 gidIn [[thread_position_in_grid]]) {
    uint2 gid = uint2(gidIn.x + colIndex * 512, gidIn.y);
    uint W = posOut.get_width(), H = posOut.get_height();
    if (gid.x >= W || gid.y >= H) return;

    float2 uv = (float2(gidIn) + 0.5) / float2(512.0, 1024.0);
    float2 xy = float2((uv.x - 0.5) * 3.10, (0.5 - uv.y) * 4.20);

    const int STEPS = 164;
    const float zStart = 1.22, zEnd = -1.22;
    const float stepZ = (zStart - zEnd) / float(STEPS);
    float jitter = hash31(float3(float2(gid), float(colIndex) + 91.3));

    float transmittance = 1.0;
    float3 accumPos = 0.0, accumNeg = 0.0;
    float accumAO = 0.0, totalTau = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float z = zStart - (float(i) + jitter) * stepZ;
        float3 p = float3(xy.x, xy.y, z);
        float dens = sampleTowerCongestus(p, colIndex, shapeVol, curlVol);
        if (dens < 0.002) continue;

        float stepTau = dens * stepZ * 1.70;
        totalTau += stepTau;
        float stepAlpha = 1.0 - exp(-stepTau);
        float weight = transmittance * stepAlpha;

        if (weight > 0.0005) {
            float tauPX = traceTowerShadow(p, float3( 1, 0, 0), colIndex, shapeVol, curlVol);
            float tauNX = traceTowerShadow(p, float3(-1, 0, 0), colIndex, shapeVol, curlVol);
            float tauPY = traceTowerShadow(p, float3( 0, 1, 0), colIndex, shapeVol, curlVol);
            float tauNY = traceTowerShadow(p, float3( 0,-1, 0), colIndex, shapeVol, curlVol);
            float tauPZ = traceTowerShadow(p, float3( 0, 0, 1), colIndex, shapeVol, curlVol);
            float tauNZ = traceTowerShadow(p, float3( 0, 0,-1), colIndex, shapeVol, curlVol);

            float3 lightPos = float3(multiScatterLight(tauPX), multiScatterLight(tauPY), multiScatterLight(tauPZ));
            float3 lightNeg = float3(multiScatterLight(tauNX), multiScatterLight(tauNY), multiScatterLight(tauNZ));
            // Higher directional sculpting contrast on towering cauliflower flanks (Photo #9!)
            lightPos = pow(saturate(lightPos), float3(1.12));
            lightNeg.xy = pow(saturate(lightNeg.xy), float2(1.12));
            lightNeg.z = saturate(multiScatterLight(tauNZ * 0.80) * (0.62 + 0.55 * exp(-totalTau * 0.90)));

            float ao = saturate((lightPos.x + lightPos.y + lightPos.z + lightNeg.x + lightNeg.y + lightNeg.z) / 6.0);
            accumPos += weight * lightPos;
            accumNeg += weight * lightNeg;
            accumAO  += weight * ao;
        }
        transmittance *= (1.0 - stepAlpha);
        if (transmittance < 0.002) break;
    }

    float alpha = saturate(1.0 - transmittance);
    float cleanAlpha = alpha * smoothstep(0.002, 0.015, alpha);
    posOut.write(float4(alpha > 0.001 ? saturate(accumPos / alpha) : float3(0.0), cleanAlpha), gid);
    negOut.write(float4(alpha > 0.001 ? saturate(accumNeg / alpha) : float3(0.0), alpha > 0.001 ? saturate(accumAO / alpha) : 0.0), gid);
}

// -----------------------------------------------------------------------------
// 3. Seamless 6-Way Overcast Deck (1024x1024) & Silky Cirrus Strip (2048x1024)
// -----------------------------------------------------------------------------

float sampleDeckDensity(float3 uvw, texture3d<float> shapeVol, texture3d<float> curlVol) {
    float h = uvw.z;
    if (h <= 0.0 || h >= 1.0) return 0.0;
    // Soft luminous-seam rolling overcast ceiling (pairs seamlessly behind billowing storm clouds!)
    float3 curl = curlVol.sample(volSamp, float3(uvw.xy * 1.0, h * 0.5)).xyz;
    float3 q = float3(uvw.xy + curl.xy * 0.042, h * 0.48 + curl.z * 0.038);
    float4 macro = shapeVol.sample(volSamp, float3(q.xy * 1.0, q.z + 0.17));
    float4 med   = shapeVol.sample(volSamp, float3(q.xy * 2.0, q.z * 1.4 + 0.43));
    float  fine  = shapeVol.sample(volSamp, float3(q.xy * 4.0, q.z * 1.8 + 0.61)).b;
    float bellyDrop = (macro.r * 0.55 + med.g * 0.45) * 0.42;
    float baseEdge = smoothstep(0.40 - bellyDrop, 0.56 - bellyDrop, h);
    float topEdge  = 1.0 - smoothstep(0.64, 0.95, h);
    float field = macro.r * 0.44 + med.g * 0.32 + med.b * 0.15 + fine * 0.09;
    return remap(field, 0.26, 0.80, 0.0, 1.0) * baseEdge * topEdge * 5.2;
}

float traceDeckShadow(float3 p, float3 dir, texture3d<float> shapeVol, texture3d<float> curlVol) {
    float tau = 0.0;
    float t = 0.012, dt = 0.020;
    for (int i = 0; i < 20; ++i) {
        float3 sp = p + dir * (t + dt * 0.5);
        if (sp.z <= 0.0 || sp.z >= 1.0) break;
        tau += sampleDeckDensity(float3(fract(sp.xy), sp.z), shapeVol, curlVol) * dt * 1.35;
        t += dt; dt *= 1.12;
        if (tau > 10.0) break;
    }
    return tau;
}

kernel void bakeOvercastDeck6Way(texture2d<float, access::write> posOut [[texture(0)]],
                                 texture2d<float, access::write> negOut [[texture(1)]],
                                 texture3d<float> shapeVol [[texture(2)]],
                                 texture3d<float> curlVol [[texture(3)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    uint W = posOut.get_width(), H = posOut.get_height();
    if (gid.x >= W || gid.y >= H) return;
    float2 uv = (float2(gid) + 0.5) / float2(W, H);
    const int STEPS = 88;
    const float dz = 1.0 / float(STEPS);
    float jitter = hash31(float3(float2(gid), 77.3));
    float transmittance = 1.0;
    float3 accumPos = 0.0, accumNeg = 0.0;
    float accumAO = 0.0;
    for (int i = 0; i < STEPS; ++i) {
        float z = (float(i) + jitter) * dz;
        float3 p = float3(uv, z);
        float dens = sampleDeckDensity(p, shapeVol, curlVol);
        if (dens < 0.002) continue;
        float stepTau = dens * dz * 2.8;
        float stepAlpha = 1.0 - exp(-stepTau);
        float weight = transmittance * stepAlpha;
        if (weight > 0.0005) {
            float tauPX = traceDeckShadow(p, float3( 0.65, 0.0,  0.35), shapeVol, curlVol);
            float tauNX = traceDeckShadow(p, float3(-0.65, 0.0,  0.35), shapeVol, curlVol);
            float tauPY = traceDeckShadow(p, float3( 0.0,  0.0,  1.0 ), shapeVol, curlVol);
            float tauNY = traceDeckShadow(p, float3( 0.0,  0.0, -1.0 ), shapeVol, curlVol);
            float tauPZ = traceDeckShadow(p, float3( 0.0,  0.65, 0.35), shapeVol, curlVol);
            float tauNZ = traceDeckShadow(p, float3( 0.0, -0.65, 0.35), shapeVol, curlVol);
            float3 lPos = float3(multiScatterLight(tauPX), multiScatterLight(tauPY), multiScatterLight(tauPZ));
            float3 lNeg = float3(multiScatterLight(tauNX), multiScatterLight(tauNY), multiScatterLight(tauNZ));
            accumPos += weight * lPos;
            accumNeg += weight * lNeg;
            accumAO  += weight * saturate(lPos.y * 0.55 + lNeg.y * 0.45);
        }
        transmittance *= (1.0 - stepAlpha);
        if (transmittance < 0.003) break;
    }
    float alpha = saturate(1.0 - transmittance);
    posOut.write(float4(alpha > 0.001 ? saturate(accumPos / alpha) : float3(0.5), alpha), gid);
    negOut.write(float4(alpha > 0.001 ? saturate(accumNeg / alpha) : float3(0.5), alpha > 0.001 ? saturate(accumAO / alpha) : 0.5), gid);
}

kernel void bakeCirrusStrip(texture2d<float, access::write> out [[texture(0)]],
                            texture3d<float> shapeVol [[texture(1)]],
                            texture3d<float> curlVol [[texture(2)]],
                            uint2 gid [[thread_position_in_grid]]) {
    uint W = out.get_width(), H = out.get_height();
    if (gid.x >= W || gid.y >= H) return;
    float2 uv = (float2(gid) + 0.5) / float2(W, H);
    float3 sweep = curlVol.sample(volSamp, float3(uv * float2(1.0, 2.0), 0.28)).xyz;
    float2 diag  = float2(uv.x, uv.y + uv.x * 1.0);
    float2 plumeUV = diag * float2(1.0, 4.0) + float2(sweep.x * 0.16, sweep.y * 0.42);
    float2 fiberUV = diag * float2(1.0, 12.0) + float2(sweep.x * 0.22, sweep.y * 0.65);
    float broadPlume = smoothstep(0.36, 0.78, curlVol.sample(volSamp, float3(plumeUV, 0.22)).a);
    float softSilk   = curlVol.sample(volSamp, float3(fiberUV, 0.62)).a;
    float microWisp  = shapeVol.sample(volSamp, float3(fiberUV * float2(2.0, 2.0), 0.41)).a;
    float wispyEnvelope = smoothstep(0.32, 0.76, curlVol.sample(volSamp, float3(uv * float2(2.0, 2.0) + sweep.xy * 0.12, 0.71)).a);
    float cirrus = saturate(wispyEnvelope * (broadPlume * 0.58 + smoothstep(0.34, 0.80, softSilk * 0.72 + microWisp * 0.28) * 0.62));
    float veil = saturate(smoothstep(0.24, 0.80,
        curlVol.sample(volSamp, float3(diag * float2(1.0, 3.0) + sweep.xy * 0.10, 0.48)).a));
    out.write(float4(cirrus, 0.0, veil, 1.0), gid);
}

// -----------------------------------------------------------------------------
// Alpha Edge Dilation (generic tile size via buffer(0): 512x512 or 512x1024!)
// -----------------------------------------------------------------------------

kernel void dilateSpriteEdges(texture2d<float, access::read> posIn [[texture(0)]],
                              texture2d<float, access::read> negIn [[texture(1)]],
                              texture2d<float, access::write> posOut [[texture(2)]],
                              texture2d<float, access::write> negOut [[texture(3)]],
                              constant uint2 &tileDim [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    uint W = posIn.get_width(), H = posIn.get_height();
    if (gid.x >= W || gid.y >= H) return;
    float4 p = posIn.read(gid);
    float4 n = negIn.read(gid);
    if (p.a > 0.008) {
        posOut.write(p, gid);
        negOut.write(n, gid);
        return;
    }
    uint2 tileMin = (gid / tileDim) * tileDim;
    uint2 tileMax = tileMin + tileDim - 1;
    float3 sumPos = 0.0, sumNeg = 0.0;
    float sumAO = 0.0, sumW = 0.0;
    for (int dy = -6; dy <= 6; ++dy) {
        for (int dx = -6; dx <= 6; ++dx) {
            if (dx == 0 && dy == 0) continue;
            int2 q = int2(gid) + int2(dx, dy);
            if (q.x < int(tileMin.x) || q.y < int(tileMin.y) ||
                q.x > int(tileMax.x) || q.y > int(tileMax.y)) continue;
            float4 sp = posIn.read(uint2(q));
            if (sp.a > 0.015) {
                float4 sn = negIn.read(uint2(q));
                float w = sp.a / float(dx * dx + dy * dy);
                sumPos += sp.rgb * w;
                sumNeg += sn.rgb * w;
                sumAO  += sn.a * w;
                sumW   += w;
            }
        }
    }
    if (sumW > 0.0) {
        posOut.write(float4(sumPos / sumW, p.a), gid);
        negOut.write(float4(sumNeg / sumW, sumAO / sumW), gid);
    } else {
        posOut.write(float4(float3(0.85), p.a), gid);
        negOut.write(float4(float3(0.75), 0.78), gid);
    }
}
