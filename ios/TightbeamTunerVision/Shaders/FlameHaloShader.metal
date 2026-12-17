#include <metal_stdlib>
using namespace metal;

namespace {

inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);

    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float fbmFlame(float2 p) {
    float value = 0.0;
    float amplitude = 0.52;
    const float2x2 rot = float2x2(0.80, -0.60, 0.60, 0.80);

    for (int i = 0; i < 4; ++i) {
        value += amplitude * valueNoise(p);
        p = rot * p * 2.06 + float2(17.1, 31.7);
        amplitude *= 0.5;
    }
    return value;
}

inline float sdRoundedBox(float2 p, float2 halfSize, float radius) {
    float r = clamp(radius, 0.0, min(halfSize.x, halfSize.y));
    float2 q = abs(p) - (halfSize - float2(r));
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

inline half3 flamePalette(float heat, float mode) {
    float h = clamp(heat, 0.0, 1.0);

    // Working state (mode < 0.5): deep amber -> molten gold -> incandescent white-yellow core.
    float3 warmOuter = float3(0.95, 0.34, 0.03);
    float3 warmMid   = float3(1.00, 0.72, 0.10);
    float3 warmCore  = float3(1.00, 0.97, 0.78);
    float3 workingColor = mix(warmOuter, warmMid, smoothstep(0.08, 0.58, h));
    workingColor = mix(workingColor, warmCore, smoothstep(0.55, 0.96, h));

    // Answered state (mode >= 0.5): deep emerald -> vibrant jade -> bright mint core.
    float3 coolOuter = float3(0.03, 0.55, 0.24);
    float3 coolMid   = float3(0.14, 0.92, 0.48);
    float3 coolCore  = float3(0.78, 1.00, 0.89);
    float3 answeredColor = mix(coolOuter, coolMid, smoothstep(0.08, 0.58, h));
    answeredColor = mix(answeredColor, coolCore, smoothstep(0.55, 0.96, h));

    float blend = smoothstep(0.0, 1.0, mode);
    return half3(mix(workingColor, answeredColor, blend));
}

inline half4 evaluateFlameHalo(
    float2 position,
    float2 size,
    float cornerRadius,
    float haloWidth,
    float time,
    float intensity,
    float mode,
    float noiseScale,
    float flowSpeed
) {
    if (intensity <= 0.001 || size.x <= 1.0 || size.y <= 1.0 || haloWidth <= 0.5) {
        return half4(0.0);
    }

    float2 halfSize = size * 0.5;
    float2 p = position - halfSize;

    // Inner boundary sits inset by haloWidth so upward-licking tongues stay unclipped.
    float2 innerHalf = max(halfSize - float2(haloWidth), float2(2.0));
    float innerRadius = min(cornerRadius, min(innerHalf.x, innerHalf.y));
    float sd = sdRoundedBox(p, innerHalf, innerRadius);

    // Distance outside the border normalized to [0, 1] across the halo band.
    float band = max(haloWidth, 1.0);
    float normDist = sd / band;

    // Early out deep inside the window or past the outer halo boundary.
    if (normDist < -0.28 || normDist > 1.05) {
        return half4(0.0);
    }

    // Approximate outward unit normal from the rounded box for organic directional curl.
    float2 clamped = clamp(p, -innerHalf, innerHalf);
    float2 outward = p - clamped;
    float outLen = length(outward);
    float2 normalDir = outLen > 1e-4 ? (outward / outLen) : normalize(p + float2(1e-4));

    // Upward buoyancy: in SwiftUI coordinates, -Y is upward on screen.
    // Flames lick slightly higher along the top edge and curl upward along the sides.
    float upwardBias = clamp(-normalDir.y * 0.5 + 0.5, 0.0, 1.0);

    // Domain-warped upward-rising multi-octave flame turbulence.
    float2 sampleCoord = p * noiseScale;
    float2 warp = float2(
        fbmFlame(sampleCoord * 0.75 + float2(0.0, time * flowSpeed * 0.75)) - 0.5,
        fbmFlame(sampleCoord * 0.75 + float2(9.3, time * flowSpeed * 0.95)) - 0.5
    );

    float2 risingCoord = sampleCoord + warp * 1.15 + float2(0.0, time * flowSpeed * 1.65);
    float primaryTurbulence = fbmFlame(risingCoord);

    float2 tongueCoord = float2(sampleCoord.x * 1.65, sampleCoord.y * 0.95)
        + float2(warp.x * 0.8, time * flowSpeed * 2.45);
    float flameTongues = fbmFlame(tongueCoord);

    float flicker = 0.88 + 0.12 * sin(time * 5.2 + primaryTurbulence * 6.2831);
    float combinedNoise = primaryTurbulence * 0.58 + flameTongues * 0.42;

    // Reach of each tongue varies organically around the perimeter and biases slightly upward.
    float tongueReach = mix(0.42, 0.96, combinedNoise) * mix(0.84, 1.08, upwardBias);
    tongueReach = min(tongueReach, 0.98);

    // Outer flame envelope falls off to zero well before normDist == 1.0 (no hard edge).
    float outerProgress = clamp(normDist / max(tongueReach, 0.15), 0.0, 1.0);
    float outerFlame = pow(1.0 - outerProgress, 1.75) * smoothstep(1.0, 0.82, normDist);

    // Sculpt sharper wispy flame tips from the combined turbulence.
    float tongueMask = smoothstep(0.24, 0.78, combinedNoise + (1.0 - outerProgress) * 0.42);
    float bodyFlame = outerFlame * mix(0.45, 1.25, tongueMask);

    // Tight incandescent rim hugging the window edge (smoothly spanning sd == 0).
    float rimGlow = exp(-abs(normDist) * 8.5) * (0.78 + 0.22 * flameTongues);

    // Soft ambient bloom beneath the licking flames.
    float ambientBloom = exp(-max(normDist, 0.0) * 3.1) * 0.36 * smoothstep(1.0, 0.72, normDist);

    // Smooth fade inside the window so content stays crisp and unwashed.
    float innerMask = smoothstep(-0.24, 0.02, normDist);

    float rawDensity = (bodyFlame * 0.95 + rimGlow * 0.82 + ambientBloom) * innerMask * flicker;
    float alpha = clamp(rawDensity * intensity, 0.0, 1.0);

    if (alpha <= 0.001) {
        return half4(0.0);
    }

    // Heat is hottest near the inner border and inside bright tongue cores.
    float heat = clamp(
        (1.0 - outerProgress) * 0.62 + rimGlow * 0.55 + (flameTongues - 0.35) * 0.48,
        0.0,
        1.0
    );

    half3 rgb = flamePalette(heat, mode);

    // Subtle HDR-like core boost while remaining cleanly premultiplied.
    half boost = half(1.0 + 0.28 * rimGlow * intensity);
    half3 premult = clamp(rgb * boost, half3(0.0), half3(1.35)) * half(alpha);
    return half4(premult, half(alpha));
}

} // namespace

/// Animated multi-octave Metal flame halo around a rounded rectangle window border.
/// - `mode`: `0.0` for `.working` (yellow/amber) through `1.0` for `.answered` (emerald/green).
[[ stitchable ]] half4 flameHaloRect(
    float2 position,
    half4 currentColor,
    float2 size,
    float cornerRadius,
    float haloWidth,
    float time,
    float intensity,
    float mode
) {
    (void)currentColor;
    return evaluateFlameHalo(
        position,
        size,
        cornerRadius,
        haloWidth,
        time,
        intensity,
        mode,
        0.024,
        1.15
    );
}

/// Animated multi-octave Metal flame halo around a capsule or circular indicator pill.
/// - `mode`: `0.0` for `.working` (yellow/amber) through `1.0` for `.answered` (emerald/green).
[[ stitchable ]] half4 flameHaloCapsule(
    float2 position,
    half4 currentColor,
    float2 size,
    float haloWidth,
    float time,
    float intensity,
    float mode
) {
    (void)currentColor;
    float2 innerHalf = max(size * 0.5 - float2(haloWidth), float2(2.0));
    float capsuleRadius = min(innerHalf.x, innerHalf.y);
    return evaluateFlameHalo(
        position,
        size,
        capsuleRadius,
        haloWidth,
        time,
        intensity,
        mode,
        0.052,
        1.45
    );
}
