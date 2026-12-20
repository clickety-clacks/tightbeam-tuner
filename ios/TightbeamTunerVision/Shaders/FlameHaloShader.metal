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

/// Signed distance to a circle drawn out to a sharp point at `tip`.
inline float sdPoint(float2 p, float2 root, float radius, float2 tip) {
    float2 axis = tip - root;
    float reach = length(axis);
    axis /= max(reach, 1e-4);
    p -= root;
    float2 q = float2(abs(p.x * axis.y - p.y * axis.x), dot(p, axis));
    float b = min(radius / max(reach, 1e-4), 1.0);
    float a = sqrt(1.0 - b * b);
    float along = dot(q, float2(-b, a));
    if (along < 0.0) { return length(q) - radius; }
    if (along > a * reach) { return length(q - float2(0.0, reach)); }
    return dot(q, float2(a, b)) - radius;
}

/// A pointer flag: a body of `bodyHalf` with round ends, and a point going out of it to `tip` from a
/// circle in it. Everything is in points from the body's center, with +Y down.
struct PointerFlag {
    float2 bodyHalf;
    float2 root;
    float radius;
    float2 tip;

    float distance(float2 p) const {
        return min(sdRoundedBox(p, bodyHalf, min(bodyHalf.x, bodyHalf.y)), sdPoint(p, root, radius, tip));
    }
};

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

/// How the flames are set to move and look, each `1` as designed.
struct FlameLook {
    /// Seconds the flames have risen and drifted, and wavered. Each goes on from where it was when
    /// its rate is changed.
    float flow;
    float flickering;
    /// How much they waver: `0` is steady.
    float flicker;
    /// How big the tongues are.
    float size;
    float brightness;

    FlameLook(float4 look, float brightness)
        : flow(look.x), flickering(look.y), flicker(look.z), size(look.w), brightness(brightness) {}
};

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
    PointerFlag flag,
    float haloWidth,
    FlameLook look,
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

    float sd = flag.distance(p);

    // Distance outside the border normalized to [0, 1] across the halo band.
    float band = max(haloWidth, 1.0);
    float normDist = sd / band;

    // Early out deep inside the window or past the outer halo boundary.
    if (normDist < -0.28 || normDist > 1.05) {
        return half4(0.0);
    }

    // Which way is out, from the distance field.
    const float e = 0.5;
    float2 gradient = float2(
        flag.distance(p + float2(e, 0.0)) - flag.distance(p - float2(e, 0.0)),
        flag.distance(p + float2(0.0, e)) - flag.distance(p - float2(0.0, e))
    );
    float gradientLength = length(gradient);
    float2 normalDir = gradientLength > 1e-4 ? gradient / gradientLength : normalize(p + float2(1e-4));

    // Upward buoyancy: in SwiftUI coordinates, -Y is upward on screen.
    // Flames lick slightly higher along the top edge and curl upward along the sides.
    float upwardBias = clamp(-normalDir.y * 0.5 + 0.5, 0.0, 1.0);

    // Domain-warped upward-rising multi-octave flame turbulence.
    float2 sampleCoord = p * noiseScale / look.size;
    float2 warp = float2(
        fbmFlame(sampleCoord * 0.75 + float2(0.0, look.flow * flowSpeed * 0.75)) - 0.5,
        fbmFlame(sampleCoord * 0.75 + float2(9.3, look.flow * flowSpeed * 0.95)) - 0.5
    );

    float2 risingCoord = sampleCoord + warp * 1.15 + float2(0.0, look.flow * flowSpeed * 1.65);
    float primaryTurbulence = fbmFlame(risingCoord);

    float2 tongueCoord = float2(sampleCoord.x * 1.65, sampleCoord.y * 0.95)
        + float2(warp.x * 0.8, look.flow * flowSpeed * 2.45);
    float flameTongues = fbmFlame(tongueCoord);

    float flicker = 0.88 + 0.12 * look.flicker * sin(look.flickering * 5.2 + primaryTurbulence * 6.2831);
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

    float alpha = clamp(rawDensity * look.brightness * intensity, 0.0, 1.0);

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

/// Distance around a rounded box's outline (`innerHalf`, corner radius `radius`), starting where
/// the bottom right corner meets the bottom edge and running left along the bottom, up the left
/// side, right along the top and down the right side, `0` to its full length. Points off the
/// outline take the distance of the nearest point on it, round the corners too, so nothing
/// jumps anywhere near the outline.
inline float perimeterCoordinate(float2 p, float2 innerHalf, float radius) {
    float r = max(radius, 1.0);
    float sx = innerHalf.x - r;
    float sy = innerHalf.y - r;
    const float quarter = 1.5707963;
    float bottomLeft = 2.0 * sx;
    float left = bottomLeft + r * quarter;
    float topLeft = left + 2.0 * sy;
    float top = topLeft + r * quarter;
    float topRight = top + 2.0 * sx;
    float right = topRight + r * quarter;
    float bottomRight = right + 2.0 * sy;
    if (abs(p.x) > sx && abs(p.y) > sy) {
        // Round a corner, by the angle about its center. In SwiftUI coordinates +Y is down.
        float2 d = p - float2(sign(p.x) * sx, sign(p.y) * sy);
        if (p.x < 0.0 && p.y > 0.0) { return bottomLeft + r * clamp(atan2(-d.x, d.y), 0.0, quarter); }
        if (p.x < 0.0) { return topLeft + r * clamp(atan2(-d.y, -d.x), 0.0, quarter); }
        if (p.y < 0.0) { return topRight + r * clamp(atan2(d.x, -d.y), 0.0, quarter); }
        return bottomRight + r * clamp(atan2(d.y, d.x), 0.0, quarter);
    }
    if (innerHalf.x - abs(p.x) < innerHalf.y - abs(p.y)) {
        return p.x < 0.0 ? left + (sy - p.y) : right + (p.y + sy);
    }
    return p.y > 0.0 ? sx - p.x : top + (p.x + sx);
}

/// Loose, licking flames around a chat window: separate tongues of flame that rise out of the
/// edge, lean and sway, and break off into wisps at their tips. A slowly drifting envelope
/// varies the height above a continuous bed of flame. Everything is in points.
inline half4 evaluateLickingFlames(
    float2 position,
    float2 size,
    float cornerRadius,
    float haloWidth,
    FlameLook look,
    float intensity,
    float mode,
    float ignition
) {
    if (intensity <= 0.001 || size.x <= 1.0 || size.y <= 1.0 || haloWidth <= 0.5) {
        return half4(0.0);
    }
    float2 halfSize = size * 0.5;
    float2 p = position - halfSize;
    float2 innerHalf = max(halfSize - float2(haloWidth), float2(2.0));
    float innerRadius = min(cornerRadius, min(innerHalf.x, innerHalf.y));
    float sd = sdRoundedBox(p, innerHalf, innerRadius);
    float band = max(haloWidth, 1.0);
    float normDist = sd / band;
    if (sd < -21.28 || normDist > 1.02) {
        return half4(0.0);
    }

    // Which way is out, and how much of that is up (-Y): flames reach higher off the top and
    // sides than they hang below the bottom.
    float2 core = innerHalf - innerRadius;
    float2 clamped = clamp(p, -core, core);
    float2 outward = p - clamped;
    float outLen = length(outward);
    float2 normalDir = outLen > 1e-4 ? (outward / outLen) : normalize(p + float2(1e-4));
    float upwardBias = clamp(-normalDir.y * 0.5 + 0.5, 0.0, 1.0);

    float r = max(innerRadius, 1.0);
    float perimeter = 4.0 * (innerHalf.x - r) + 4.0 * (innerHalf.y - r) + 6.2831853 * r;
    float along = perimeterCoordinate(p, innerHalf, innerRadius);
    float outDist = max(sd, 0.0);

    // Envelope: where the tongues grow tall above the base. Sampled on a circle around
    // the outline so it has no seam, and drifted through the noise field so the big stretches
    // wander around the window over several seconds. The circle is always at least four noise
    // cells across, and wider on bigger windows.
    float angle = along / perimeter * 6.2831853;
    float envelopeRadius = max(perimeter / 6.2831853 / 300.0, 2.0);
    float2 envelopeCoord = float2(cos(angle), sin(angle)) * envelopeRadius
        + float2(look.flow * 0.061, look.flow * -0.047);
    float envelopeNoise = valueNoise(envelopeCoord) * 0.65 + valueNoise(envelopeCoord * 2.3 + 7.1) * 0.35;
    float envelope = smoothstep(0.40, 0.72, envelopeNoise);

    // Each tongue's own height, varying tongue to tongue and swelling and shrinking quickly.
    // Sampled round the same circle, so it has no seam either.
    float tongueWidth = 34.0 * look.size;
    float2 aroundOutline = float2(cos(angle), sin(angle)) * (perimeter / 6.2831853);
    float tongueHeight = valueNoise(aroundOutline / tongueWidth + float2(look.flickering * 1.7, look.flickering * 1.1));
    float reach = band * mix(0.28, 1.0, envelope * mix(0.6, 1.0, upwardBias))
        * mix(0.55, 1.0, tongueHeight);

    // Past the last wisp and the rim nothing can burn, unless the window is catching fire. Saves
    // working out the tongues over most of a wide band.
    if (ignition >= 0.999 && outDist > 46.0 && outDist > 1.6 * max(reach, 2.0)) {
        return half4(0.0);
    }

    // Tongues: noise stretched along the outward direction and rising out of the edge, so it
    // forms separate columns that climb and break off. Each leans with distance from the edge,
    // swaying over time, and on the sides they lean upward.
    float sway = (valueNoise(aroundOutline / (140.0 * look.size) + float2(look.flow * 0.55, look.flow * -0.4)) - 0.5) * 1.3;
    float upLean = normalDir.x * 0.55;
    float lean = (sway + upLean * upwardBias) * outDist;
    float rise = look.flow * 115.0 / 44.0;
    float2 tongueCoord = float2((along + lean) / tongueWidth, outDist / (44.0 * look.size) - rise);
    float columns = fbmFlame(tongueCoord);
    // The outline coordinate starts again at the bottom right corner: blend across the join.
    float seam = 1.0 - smoothstep(0.0, 90.0, perimeter - along);
    if (seam > 0.0) {
        float2 wrapped = float2((along - perimeter + lean) / tongueWidth, tongueCoord.y);
        columns = mix(columns, fbmFlame(wrapped), seam);
    }

    // A tongue is solid near its base and thins toward its tip; past it only the strongest
    // noise survives, as wisps breaking away.
    float heightFraction = outDist / max(reach, 2.0);
    float body = smoothstep(0.36, 0.6, columns + (1.0 - heightFraction) * 0.7 - 0.25);
    // Keep a visibly burning base on all four sides and through the corners. The same
    // moving columns vary its height and brightness, including in the quiet stretches.
    float base = (1.0 - smoothstep(0.0, mix(0.23, 0.35, columns), normDist)) * mix(0.44, 0.64, columns);
    body = max(body, base) * (1.0 - smoothstep(0.9, 1.0, normDist));

    // A hot rim beneath the moving tongues.
    float rimGlow = exp(-abs(sd) / 6.333) * mix(0.18, 0.9, envelope * envelope) * (0.8 + 0.2 * columns);
    float innerMask = smoothstep(-18.24, 1.52, sd);
    float flicker = 0.9 + 0.1 * look.flicker * sin(look.flickering * 6.1 + columns * 6.2831);
    float rawDensity = (body * 0.95 + rimGlow * 0.8) * innerMask * flicker;

    // Catching fire, as before: from the middle of the bottom edge up both sides to the top.
    float ignitionFlare = 0.0;
    if (ignition < 0.999) {
        float ragged = (valueNoise(p * 0.045 + float2(0.0, look.flow * 2.1)) - 0.5) * 0.06;
        float spread = outlineFraction(p, innerHalf) + ragged;
        float softness = 0.07;
        float front = ignition * (1.0 + 2.0 * softness) - softness;
        float lit = 1.0 - smoothstep(front - softness, front, spread);
        float distanceBehindFront = (front - spread) / 0.045;
        ignitionFlare = exp(-distanceBehindFront * distanceBehindFront) * (1.0 - smoothstep(0.85, 1.0, ignition));
        float flareBody = pow(1.0 - clamp(normDist, 0.0, 1.0), 1.75);
        rawDensity = rawDensity * lit + (flareBody * 1.3 + rimGlow) * ignitionFlare * innerMask * flicker;
    }

    float alpha = clamp(rawDensity * look.brightness * intensity, 0.0, 1.0);
    if (alpha <= 0.001) {
        return half4(0.0);
    }
    // Hottest at the base and in the thick of a tongue, cooler toward its tip.
    float heat = clamp(
        (1.0 - clamp(heightFraction, 0.0, 1.0)) * 0.6 + rimGlow * 0.5 + (columns - 0.4) * 0.5 + ignitionFlare * 0.45,
        0.0,
        1.0
    );
    half3 rgb = flamePalette(heat, mode);
    half boost = half(1.0 + 0.28 * rimGlow * intensity);
    half3 premult = clamp(rgb * boost, half3(0.0), half3(1.35)) * half(alpha);
    return half4(premult, half(alpha));
}

} // namespace

/// Loose, licking Metal flames around a chat window's rounded rectangle border.
/// - `mode`: `0.0` for `.working` (yellow/amber) through `1.0` for `.answered` (emerald/green).
/// - `look`, `brightness`: see `FlameLook`.
/// - `ignition`: how far the flame has spread around the outline as the window catches fire,
///   from `0.0` (just lit at the middle of the bottom edge) to `1.0` (all the way round).
[[ stitchable ]] half4 flameHaloRect(
    float2 position,
    half4 currentColor,
    float2 size,
    float cornerRadius,
    float haloWidth,
    float4 look,
    float brightness,
    float intensity,
    float mode,
    float ignition
) {
    (void)currentColor;
    return evaluateLickingFlames(
        position,
        size,
        cornerRadius,
        haloWidth,
        FlameLook(look, brightness),
        intensity,
        mode,
        ignition
    );
}

/// Animated multi-octave Metal flame halo around an off-screen indicator's pointer flag.
/// - `bodyHalf`: half the size of the flag's body, which is in the middle of the view.
/// - `pointRoot`, `pointRadius`, `pointTip`: the circle in the body that the point's sides run from
///   and the point's tip, in points from the body's center.
/// - `look`, `brightness`: see `FlameLook`.
/// - `mode`: `0.0` for `.working` (yellow/amber) through `1.0` for `.answered` (emerald/green).
[[ stitchable ]] half4 flameHaloPointerFlag(
    float2 position,
    half4 currentColor,
    float2 size,
    float2 bodyHalf,
    float2 pointRoot,
    float pointRadius,
    float2 pointTip,
    float haloWidth,
    float4 look,
    float brightness,
    float intensity,
    float mode
) {
    (void)currentColor;
    return evaluateFlameHalo(
        position,
        size,
        PointerFlag { bodyHalf, pointRoot, pointRadius, pointTip },
        haloWidth,
        FlameLook(look, brightness),
        intensity,
        mode,
        0.052,
        1.45
    );
}
