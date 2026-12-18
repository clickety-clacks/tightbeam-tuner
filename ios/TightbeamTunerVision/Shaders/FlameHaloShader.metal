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

/// Signed distance to a convex polygon given in order around its outline.
inline float sdConvexPolygon(float2 p, thread const float2 *v, int count) {
    float d = dot(p - v[0], p - v[0]);
    float s = 1.0;
    for (int i = 0, j = count - 1; i < count; j = i, i++) {
        float2 e = v[j] - v[i];
        float2 w = p - v[i];
        float2 b = w - e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
        d = min(d, dot(b, b));
        bool3 c = bool3(p.y >= v[i].y, p.y < v[j].y, e.x * w.y > e.y * w.x);
        if (all(c) || all(!c)) { s *= -1.0; }
    }
    return s * sqrt(d);
}

/// Signed distance to a pointer flag filling `halfSize`: rounded at its right end, with a
/// triangular point `pointLength` long at its left end. Mirror `p.x` for a flag pointing right.
inline float sdPointerFlag(float2 p, float2 halfSize, float pointLength) {
    float w = halfSize.x;
    float h = halfSize.y;
    float roundCenter = max(w - h, -w + pointLength);
    float shoulder = min(-w + pointLength, roundCenter);
    float2 body[5] = {
        float2(-w, 0.0), float2(shoulder, -h), float2(roundCenter, -h),
        float2(roundCenter, h), float2(shoulder, h)
    };
    float roundEnd = length(p - float2(roundCenter, 0.0)) - h;
    return min(sdConvexPolygon(p, body, 5), roundEnd);
}

/// Where a point lies around the window's outline, measured from the middle of the bottom edge
/// (`0`) up either side to the middle of the top edge (`1`). In SwiftUI coordinates +Y is down.
inline float outlineFraction(float2 p, float2 innerHalf) {
    float w = innerHalf.x;
    float h = innerHalf.y;
    float2 a = abs(p);
    float alongOutline;
    if (w - a.x < h - a.y) {
        // Nearest a side edge: along the bottom half-edge, then up the side.
        alongOutline = w + (h - clamp(p.y, -h, h));
    } else if (p.y > 0.0) {
        alongOutline = min(a.x, w);
    } else {
        alongOutline = w + 2.0 * h + (w - min(a.x, w));
    }
    return alongOutline / (2.0 * w + 2.0 * h);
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
    float ignition,
    float noiseScale,
    float flowSpeed,
    float flagDirection = 0.0,
    float pointLength = 0.0
) {
    if (intensity <= 0.001 || size.x <= 1.0 || size.y <= 1.0 || haloWidth <= 0.5) {
        return half4(0.0);
    }

    float2 halfSize = size * 0.5;
    float2 p = position - halfSize;

    // Inner boundary sits inset by haloWidth so upward-licking tongues stay unclipped.
    float2 innerHalf = max(halfSize - float2(haloWidth), float2(2.0));
    float innerRadius = min(cornerRadius, min(innerHalf.x, innerHalf.y));
    // A pointer flag (`flagDirection` -1 points left, 1 right) or a rounded box.
    float2 flagPoint = float2(-flagDirection * p.x, p.y);
    float sd = flagDirection != 0.0
        ? sdPointerFlag(flagPoint, innerHalf, pointLength)
        : sdRoundedBox(p, innerHalf, innerRadius);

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
    if (flagDirection != 0.0) {
        // The flag's outline is not a box: take the outward direction from its distance field.
        const float e = 0.5;
        float2 gradient = float2(
            sdPointerFlag(flagPoint + float2(e, 0.0), innerHalf, pointLength)
                - sdPointerFlag(flagPoint - float2(e, 0.0), innerHalf, pointLength),
            sdPointerFlag(flagPoint + float2(0.0, e), innerHalf, pointLength)
                - sdPointerFlag(flagPoint - float2(0.0, e), innerHalf, pointLength)
        );
        gradient.x *= -flagDirection;
        float gradientLength = length(gradient);
        if (gradientLength > 1e-4) { normalDir = gradient / gradientLength; }
    }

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

    // Catching fire: the flame takes hold at the middle of the bottom edge and runs up both sides
    // to meet at the top, with a bright, ragged front where it is spreading.
    float ignitionFlare = 0.0;
    if (ignition < 0.999) {
        float ragged = (valueNoise(p * 0.045 + float2(0.0, time * 2.1)) - 0.5) * 0.06;
        float along = outlineFraction(p, innerHalf) + ragged;
        float softness = 0.07;
        float front = ignition * (1.0 + 2.0 * softness) - softness;
        float lit = 1.0 - smoothstep(front - softness, front, along);
        float distanceBehindFront = (front - along) / 0.045;
        ignitionFlare = exp(-distanceBehindFront * distanceBehindFront) * (1.0 - smoothstep(0.85, 1.0, ignition));
        rawDensity = rawDensity * lit + (outerFlame * 1.3 + rimGlow) * ignitionFlare * innerMask * flicker;
    }

    float alpha = clamp(rawDensity * intensity, 0.0, 1.0);

    if (alpha <= 0.001) {
        return half4(0.0);
    }

    // Heat is hottest near the inner border and inside bright tongue cores.
    float heat = clamp(
        (1.0 - outerProgress) * 0.62 + rimGlow * 0.55 + (flameTongues - 0.35) * 0.48 + ignitionFlare * 0.45,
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
/// - `ignition`: how far the flame has spread around the outline as the window catches fire,
///   from `0.0` (just lit at the middle of the bottom edge) to `1.0` (all the way round).
[[ stitchable ]] half4 flameHaloRect(
    float2 position,
    half4 currentColor,
    float2 size,
    float cornerRadius,
    float haloWidth,
    float time,
    float intensity,
    float mode,
    float ignition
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
        ignition,
        0.024,
        1.15
    );
}

/// Animated multi-octave Metal flame halo around an off-screen indicator's pointer flag.
/// - `direction`: `-1` for a flag pointing left, `1` for one pointing right.
/// - `pointLength`: how far the flag's triangular point reaches, in points.
/// - `mode`: `0.0` for `.working` (yellow/amber) through `1.0` for `.answered` (emerald/green).
[[ stitchable ]] half4 flameHaloPointerFlag(
    float2 position,
    half4 currentColor,
    float2 size,
    float direction,
    float pointLength,
    float haloWidth,
    float time,
    float intensity,
    float mode
) {
    (void)currentColor;
    return evaluateFlameHalo(
        position,
        size,
        0.0,
        haloWidth,
        time,
        intensity,
        mode,
        1.0,
        0.052,
        1.45,
        direction,
        pointLength
    );
}
