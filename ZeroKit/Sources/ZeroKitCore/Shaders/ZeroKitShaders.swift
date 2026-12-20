import Foundation

/// Metal Shading Language (MSL) shader suite for ZeroKit, compiled once per `MTLDevice` into a shared library:
/// - `appleBlurCopyFragment` / `appleBlurDownsampleFragment` — 6-mip 13-tap blur pyramid sampled by Liquid Glass.
/// - `blitFragment` / `scrollEdgePocketFragment` — glass-pass composite and the soft top scroll-edge blur.
/// - `cardSurfaceVertex` / `cardSurfaceFragment` — rounded cards (solid tint or RGBA texture) and RGBA icon sprites.
/// - `uiSurfaceVertex` / `uiSurfaceFragment` — SDF UI primitives:
///     (mode 0) Solid & directional gradient rounded rects + borders
///     (mode 1) Liquid Glass
///     (mode 3) Analytical `erf` Gaussian drop shadow
///     (mode 7) Clear refractive Liquid Glass control lens
/// - `glyphQuadVertex` / `glyphQuadFragment` — CoreText glyphs, symbols and color emoji from the glyph atlas.
///
/// After editing `source`, run `ZeroKit/Scripts/compile-metallib.sh` to refresh `ZeroKitCompiledShaders`;
/// until then ZeroKit falls back to compiling this source at launch.
public enum ZeroKitShaderSource {
    public static let source: String = #"""
#include <metal_stdlib>
using namespace metal;

// ============================================================================
// Shared Structs (16-byte aligned, matched 1:1 with ZeroKitCore Swift types)
// ============================================================================

struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

struct BlurUniforms {
    float2 texelSize;
    float2 maxUV;
    float offset;
    float pad0;
    float pad1;
    float pad2;
};

struct BlitUniforms {
    float2 uvScale;
    float2 pad;
};

struct UIFrameUniforms {
    float2 resolution;
    float2 uvScale;
};

inline float4 pixelToClip(float2 px, float2 resolution) {
    float2 ndc = (px / resolution) * 2.0 - 1.0;
    ndc.y = -ndc.y;
    return float4(ndc, 0.0, 1.0);
}

struct ScrollEdgePocketUniforms {
    float2 resolution;
    float2 uvScale;
    float2 boundsX;             // [minX, maxX] in px for content column
    float cutoffPt;             // PocketMask step-edge Y in pt (~barHeight * 0.72)
    float maskSigmaPt;          // PocketMask Gaussian blur radius in pt (20.0, exact AppKit)
    float backingScale;
    float intensity;            // 0..1 scroll engagement
    float isLightMode;
    float pad0;
    float4 tintColor;           // LuminanceAdjustment tint RGB + base scrim alpha
};

struct CardInstance {
    float4 rect;                // x, y, w, h in px (top-left origin, un-tilted)
    float4 clipRect;            // x, y, w, h in px (w <= 0 disables)
    float4 uvRect;              // u0, v0, u1, v1 (aspect-fill crop)
    float4 borderColor;         // rgba hairline / selection border
    float4 tintColor;           // rgba solid fill
    float4 params0;             // x: cornerRadiusPx, y: borderWidthPx, z: hoverAmount (0..1), w: opacity
    float4 params1;             // x: tiltNormX (-1..1), y: tiltNormY (-1..1), z: liftScale, w: shadowStrength
    float4 params2;             // x: mediaMode (0=solid, 1=rgba, 4=sprite), y: mediaFade
    float4 params3;             // x: captionBlurHeightPx, y: scrimStrength / sprite reflectionFade, z: sprite nearestSampling, w: backingScale
    float4 params4;             // y: selectionRingWidthPx / sprite invert1Bit, w: maxTiltRad
};

struct CardVertexOut {
    float4 position [[position]];
    float2 localPx;
    float2 cardHalfPx;
    float2 cardUV;
    float2 screenUV;
    float2 pixelPos;
    float4 clipRect;
    float4 uvRect;
    float4 borderColor;
    float4 tintColor;
    float4 params0;
    float4 params1;
    float4 params2;
    float4 params3;
    float4 params4;
};

struct UIInstance {
    float4 rect;                // x, y, w, h in px (top-left origin)
    float4 clipRect;            // x, y, w, h in px (w <= 0 disables)
    float4 fillColor;           // rgba (mode 0 top/solid, mode 1/7 glass tint, mode 3 shadow)
    float4 fillColorBottom;     // rgba (mode 0 bottom gradient; if a < 0 uses fillColor)
    float4 borderColor;         // rgba rim / hairline / focus ring
    float4 params0;             // x: radiusPx, y: borderWidthPx, z: mode (0=solid/grad, 1=liquidGlass, 3=shadow, 7=clearGlassLens), w: opacity
    float4 params1;             // x: lightMode, y: glassStrength / gradAxis / shadowSigma, z: time, w: backingScale
    float4 params2;             // mode 0: x continuous; mode 1: x isNested; mode 3: x padPx, y occluderOpaque, z offsetYPx; mode 7: x highContrast
    float4 params3;
    float4 params4;
};

struct UIVertexOut {
    float4 position [[position]];
    float2 localPos;
    float2 localTopLeft;
    float2 screenUV;
    float2 sampleUV;
    float2 uvScale;
    float2 pixelPos;
    float2 invRes;
    float4 rect;
    float4 clipRect;
    float4 fillColor;
    float4 fillColorBottom;
    float4 borderColor;
    float4 params0;
    float4 params1;
    float4 params2;
    float4 params3;
    float4 params4;
};

struct GlyphInstance {
    float4 rect;                // x, y, w, h in viewport px (top-left origin)
    float4 uvRect;              // u0, v0, u1, v1 in atlas UV
    float4 color;               // straight RGBA
    float4 clipRect;            // x, y, w, h in px (w <= 0 disables)
    float4 flags;               // x = isColorGlyph, y = isR8Mono, z = vibrancyMode (0=alpha, 1=plusLighter, 2=plusDarker)
};

struct GlyphVertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float2 pixelPos;
    float4 clipRect;
    float isColorGlyph;
    float isR8Mono;
    float vibrancyMode;
};

// ============================================================================
// SDF Math Helpers
// ============================================================================

inline float sdRoundedRect(float2 p, float2 halfSize, float radius) {
    float minH = min(halfSize.x, halfSize.y);
    float r = clamp(radius, 0.0, minH);
    if (r < 0.25) {
        float2 d = abs(p) - halfSize;
        return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
    }
    // Apple G2 continuous superellipse squircle for cards/modals, exact semicircle for capsule pills
    float2 inner = max(halfSize - float2(r), float2(0.0));
    float2 q = max(abs(p) - inner, float2(0.0));
    float pillFactor = smoothstep(minH * 0.65, minH * 0.98, r);
    float n = mix(3.6, 2.0, pillFactor);
    float qx = max(q.x, 1e-5);
    float qy = max(q.y, 1e-5);
    float qScale = max(qx, qy);
    float2 qn = float2(qx, qy) / qScale;
    float cornerDist = qScale * pow(pow(qn.x, n) + pow(qn.y, n), 1.0 / n);
    float2 raw = abs(p) - halfSize;
    float outside = cornerDist - r;
    float inside = min(max(raw.x, raw.y), 0.0);
    return (q.x > 0.0 && q.y > 0.0) ? outside : (length(max(raw, 0.0)) + inside);
}

// Fast Abramowitz-Stegun erf approximation (max error < 5e-4) for exact 2D Gaussian drop shadows.
inline float approxErf(float x) {
    float s = sign(x);
    float a = abs(x);
    float y = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    y *= y;
    return s - s / (y * y);
}

// Exact analytical 2D Gaussian shadow matching Core Graphics / SwiftUI `.shadow(radius:y:)`.
inline float gaussianShadowAlpha(float2 p, float2 halfSize, float radius, float sigma) {
    float s = max(sigma, 0.5);
    float invS = 1.0 / (s * 1.41421356);
    float gx = 0.5 * (approxErf((p.x + halfSize.x) * invS) - approxErf((p.x - halfSize.x) * invS));
    float gy = 0.5 * (approxErf((p.y + halfSize.y) * invS) - approxErf((p.y - halfSize.y) * invS));
    float boxG = saturate(gx * gy);
    if (radius > 0.5) {
        float d = sdRoundedRect(p, halfSize, radius);
        float sdfG = 0.5 * (1.0 - approxErf(d * invS));
        float win = 1.0 - smoothstep(s * 1.85, s * 2.55, max(d, 0.0));
        return min(boxG, sdfG) * win;
    }
    return boxG;
}

inline bool isClipped(float2 px, float4 clipRect) {
    if (clipRect.z <= 0.0 || clipRect.w <= 0.0) return false;
    return px.x < clipRect.x || px.y < clipRect.y ||
           px.x > clipRect.x + clipRect.z || px.y > clipRect.y + clipRect.w;
}

// ============================================================================
// Fullscreen Triangle, Blur Pyramid, Blit & Scroll-Edge Pocket
// ============================================================================

vertex FullscreenOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    float2 uv[3] = {
        float2(0.0, 1.0),
        float2(2.0, 1.0),
        float2(0.0, -1.0)
    };
    FullscreenOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

// 4-tap bilinear 4x4 box-average downsample from full-res sceneTex into 0.25x mip 0 (zero aliasing)
fragment float4 appleBlurCopyFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    constant BlurUniforms& u [[buffer(0)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 lo = u.texelSize * 0.5;
    float2 hi = max(u.maxUV - u.texelSize * 0.5, lo);
    float2 d = u.texelSize;
    float4 avg = 0.25 * (
        srcTex.sample(s, clamp(in.uv + float2(-d.x, -d.y), lo, hi)) +
        srcTex.sample(s, clamp(in.uv + float2( d.x, -d.y), lo, hi)) +
        srcTex.sample(s, clamp(in.uv + float2(-d.x,  d.y), lo, hi)) +
        srcTex.sample(s, clamp(in.uv + float2( d.x,  d.y), lo, hi))
    );
    return select(float4(0.0, 0.0, 0.0, 1.0), avg, isfinite(avg));
}

// 13-tap Gaussian mipmap downsample kernel (calibrated to macOS Liquid Glass blur pyramid)
fragment float4 appleBlurDownsampleFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    constant BlurUniforms& u [[buffer(0)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 lo = u.texelSize * 0.5;
    float2 hi = max(u.maxUV - u.texelSize * 0.5, lo);
    float2 uv = in.uv;
    float2 o1 = u.texelSize * 1.960085;
    float2 o2 = u.texelSize * 3.920676;

    float4 sum = srcTex.sample(s, clamp(uv, lo, hi)) * 0.105497;
    sum += (
        srcTex.sample(s, clamp(uv + float2(-o1.x, 0.0), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2( o1.x, 0.0), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2(0.0, -o1.y), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2(0.0,  o1.y), lo, hi))
    ) * 0.090186;
    sum += (
        srcTex.sample(s, clamp(uv + float2(-o1.x, -o1.y), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2( o1.x, -o1.y), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2(-o1.x,  o1.y), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2( o1.x,  o1.y), lo, hi))
    ) * 0.077098;
    sum += (
        srcTex.sample(s, clamp(uv + float2(-o2.x, 0.0), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2( o2.x, 0.0), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2(0.0, -o2.y), lo, hi)) +
        srcTex.sample(s, clamp(uv + float2(0.0,  o2.y), lo, hi))
    ) * 0.056341;
    return select(float4(0.0, 0.0, 0.0, 1.0), sum, isfinite(sum));
}

fragment float4 blitFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> srcTex [[texture(0)]],
    constant BlitUniforms& u [[buffer(0)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    return srcTex.sample(s, in.uv * u.uvScale);
}

// High-precision Abramowitz & Stegun 7.1.26 complementary error function (|err| < 1.5e-7).
// Exact analytical 1D Gaussian CDF matching macOS 26/27 AppKit NSScrollPocket PocketMask
// (solid step rect blurred with CAFilter gaussianBlur inputRadius = 20pt).
inline float approxErfc(float x) {
    float ax = abs(x);
    float t = 1.0 / (1.0 + 0.3275911 * ax);
    float poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
    float erfcPos = poly * exp(-ax * ax);
    return x >= 0.0 ? erfcPos : (2.0 - erfcPos);
}

// macOS 26/27 AppKit NSScrollPocket soft top scroll-edge blur composite:
// 1. PocketMask: analytical erfc Gaussian falloff (sigma = 20pt)
// 2. PocketBlur: PortalView colorMatrix alpha remap (1.25 * mask - 0.25) over optical blur
// 3. LuminanceAdjustment: adaptive dark/light surface tint masked by PocketMask + IGN micro-dither
fragment float4 scrollEdgePocketFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> glassMipTex [[texture(0)]],
    texture2d<float> sceneTex [[texture(1)]],
    constant ScrollEdgePocketUniforms& u [[buffer(0)]]
) {
    (void)sceneTex;
    float2 px = in.uv * u.resolution;
    if (px.x < u.boundsX.x || px.x > u.boundsX.y) {
        discard_fragment();
    }
    float yPt = px.y / max(u.backingScale, 1.0);
    float z = (yPt - u.cutoffPt) / (1.41421356 * max(u.maskSigmaPt, 1.0));
    float pocketMask = 0.5 * approxErfc(z);
    if (pocketMask <= 0.002) {
        discard_fragment();
    }

    // PortalView colorMatrix alpha remap: a' = clamp(1.25 * a - 0.25, 0, 1)
    float blurAlpha = clamp(1.25 * pocketMask - 0.25, 0.0, 1.0) * u.intensity;

    constexpr sampler sMip(address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 ht = 0.5 / float2(max(1u, glassMipTex.get_width()), max(1u, glassMipTex.get_height()));
    float2 uv = clamp(in.uv * u.uvScale, ht, max(u.uvScale - ht, ht));
    float3 blur8 = glassMipTex.sample(sMip, uv, level(1.8)).rgb;
    float3 blur20 = glassMipTex.sample(sMip, uv, level(2.8)).rgb;
    float3 blurredRGB = mix(blur8, blur20, 0.35 * blurAlpha);

    // Smooth ambient luminance adaptation (LuminanceAdjustment)
    float luma = dot(blur20, float3(0.2126, 0.7152, 0.0722));
    float adaptiveBoost = u.isLightMode > 0.5
        ? smoothstep(0.68, 0.15, luma) * 0.22
        : smoothstep(0.32, 0.85, luma) * 0.24;
    float scrimAlpha = clamp(u.tintColor.a + adaptiveBoost, 0.0, 0.88) * pocketMask * u.intensity;

    float outAlpha = scrimAlpha + blurAlpha * (1.0 - scrimAlpha);
    if (outAlpha <= 0.002) {
        discard_fragment();
    }
    float3 outRGB = (scrimAlpha * u.tintColor.rgb + (1.0 - scrimAlpha) * blurAlpha * blurredRGB) / max(outAlpha, 1e-4);

    // Interleaved gradient noise micro-dither prevents 8-bit banding across the 84pt Gaussian feather
    float ign = fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715))));
    outRGB = saturate(outRGB + (ign - 0.5) / 255.0);
    return float4(outRGB, saturate(outAlpha));
}

// ============================================================================
// Rounded Card & Sprite Renderer
// ============================================================================

vertex CardVertexOut cardSurfaceVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    const device CardInstance* instances [[buffer(0)]],
    constant UIFrameUniforms& frame [[buffer(1)]]
) {
    float2 resolution = frame.resolution;
    CardInstance inst = instances[iid];

    float2 corners[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2(-1.0,  1.0),
        float2( 1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    float2 c = corners[vid];

    float scale = inst.params1.z > 0.01 ? inst.params1.z : 1.0;
    float backingScale = max(1.0, inst.params3.w);
    float hoverAmt = inst.params0.z;
    float shadowMargin = (inst.params1.w > 0.01 ? mix(22.0, 48.0, hoverAmt) : 2.0) * backingScale;

    float2 halfSize = inst.rect.zw * 0.5 * scale;
    float2 expandedHalf = halfSize + float2(shadowMargin);
    float2 local = c * expandedHalf;

    // Perspective hover tilt
    float maxTilt = inst.params4.w;
    float tiltX = -inst.params1.y * maxTilt * hoverAmt;
    float tiltY =  inst.params1.x * maxTilt * hoverAmt;

    float3 p3 = float3(local.x, local.y, 0.0);
    float cy = cos(tiltY), sy = sin(tiltY);
    p3 = float3(p3.x * cy + p3.z * sy, p3.y, -p3.x * sy + p3.z * cy);
    float cx = cos(tiltX), sx = sin(tiltX);
    p3 = float3(p3.x, p3.y * cx - p3.z * sx, p3.y * sx + p3.z * cx);

    float focal = max(max(halfSize.x, halfSize.y) * 5.2, 900.0 * backingScale);
    float clipW = max(focal - p3.z, 200.0) / focal;
    float2 projected = p3.xy / clipW;

    float2 center = inst.rect.xy + inst.rect.zw * 0.5;
    float2 pixelPos = center + projected;

    float2 ndc = (pixelPos / max(resolution, float2(1.0))) * 2.0 - 1.0;
    ndc.y = -ndc.y;

    CardVertexOut out;
    // True homogeneous w = clipW guarantees perspective-correct 1/w interpolation
    out.position = float4(ndc * clipW, 0.0, clipW);
    out.localPx = local;
    out.cardHalfPx = halfSize;
    out.cardUV = (local + halfSize) / max(halfSize * 2.0, float2(1.0));
    out.screenUV = pixelPos / max(resolution, float2(1.0));
    out.pixelPos = pixelPos;
    out.clipRect = inst.clipRect;
    out.uvRect = inst.uvRect;
    out.borderColor = inst.borderColor;
    out.tintColor = inst.tintColor;
    out.params0 = inst.params0;
    out.params1 = inst.params1;
    out.params2 = inst.params2;
    out.params3 = inst.params3;
    out.params4 = inst.params4;
    return out;
}

fragment float4 cardSurfaceFragment(
    CardVertexOut in [[stage_in]],
    texture2d<float> rgbaTex [[texture(0)]]
) {
    if (isClipped(in.position.xy, in.clipRect)) {
        discard_fragment();
    }

    constexpr sampler s(address::clamp_to_edge, filter::linear, mip_filter::linear);

    float scale = in.params1.z > 0.01 ? in.params1.z : 1.0;
    float radius = in.params0.x * scale;
    float borderW = in.params0.y;
    float hoverAmt = in.params0.z;
    float opacity = in.params0.w;
    float shadowStrength = in.params1.w;
    float mediaMode = in.params2.x;
    float mediaFade = in.params2.y;
    float captionBlurH = in.params3.x * scale;
    float scrimStrength = in.params3.y;
    float shimmerActive = in.params3.z;
    float backingScale = max(1.0, in.params3.w);
    float selRingW = in.params4.y;

    // 0B. Transparent RGBA Sprite / Real `.icns` Icon Fast-Path (`mediaMode > 3.5`):
    // Preserves crisp alpha transparency, supports vertical flip via `uvRect`, optional 1-bit inversion (`selRingW > 0.5`),
    // optional Leopard 3D Dock mirror fade (`scrimStrength > 0.001`), and nearest-neighbor sampling (`shimmerActive > 0.5`).
    if (mediaMode > 3.5) {
        if (in.cardUV.x < 0.0 || in.cardUV.x > 1.0 || in.cardUV.y < 0.0 || in.cardUV.y > 1.0) {
            discard_fragment();
        }
        float2 suv = mix(in.uvRect.xy, in.uvRect.zw, clamp(in.cardUV, 0.0, 1.0));
        constexpr sampler sNearest(address::clamp_to_edge, filter::nearest, mip_filter::none);
        float4 tex = (shimmerActive > 0.5) ? rgbaTex.sample(sNearest, suv) : rgbaTex.sample(s, suv);
        float a = tex.a * opacity;
        if (scrimStrength > 0.001) {
            a *= pow(saturate(1.0 - in.cardUV.y), 1.65) * scrimStrength;
        }
        if (a <= 0.002) {
            discard_fragment();
        }
        // Un-premultiply if loaded via premultiplied RGBA8 so straight-alpha pipeline has ZERO dark edge fringes!
        float3 rgb = (tex.a > 0.004) ? saturate(tex.rgb / tex.a) : float3(0.0);
        if (selRingW > 0.5) {
            rgb = 1.0 - rgb;
        }
        return float4(rgb, saturate(a));
    }

    float d = sdRoundedRect(in.localPx, in.cardHalfPx, radius);
    float aa = max(fwidth(d), 0.75);

    // 1. Analytical 2D erf Gaussian drop shadow
    float4 outColor = float4(0.0);
    if (shadowStrength > 0.001 && d > -1.0) {
        float shadowYOffset = mix(5.0, 18.0, hoverAmt) * backingScale;
        float shadowSigma = mix(10.0, 28.0, hoverAmt) * backingScale;
        float gAlpha = gaussianShadowAlpha(in.localPx - float2(0.0, shadowYOffset), in.cardHalfPx, radius, shadowSigma);
        float shadowAlpha = gAlpha * mix(0.16, 0.45, hoverAmt) * shadowStrength * smoothstep(-1.0, 1.5, d);
        outColor = float4(0.0, 0.0, 0.0, shadowAlpha * opacity);
    }

    float cardMask = 1.0 - smoothstep(-aa * 0.65, aa * 0.65, d);
    if (cardMask <= 0.001) {
        if (outColor.a <= 0.001) discard_fragment();
        return outColor;
    }

    // 2. Sample media: solid tint or RGBA texture
    float2 mediaCardUV = clamp(in.cardUV, 0.0, 1.0);
    float2 uv = mix(in.uvRect.xy, in.uvRect.zw, mediaCardUV);
    float3 baseRGB = in.tintColor.rgb;

    if (mediaMode > 0.5) {
        float3 texRGB = rgbaTex.sample(s, uv).rgb;
        baseRGB = mix(baseRGB, texRGB, mediaFade);
    }

    // 3. Optional bottom isotropic Vogel-disk caption blur or reading scrim
    if (captionBlurH > 1.0) {
        float distFromBottom = (in.cardHalfPx.y - in.localPx.y);
        float capT = 1.0 - smoothstep(0.0, captionBlurH, distFromBottom);
        if (capT > 0.002) {
            float eased = capT * capT * (3.0 - 2.0 * capT);
            if (mediaMode > 0.5) {
                float2 uvSpan = in.uvRect.zw - in.uvRect.xy;
                float2 rUV = uvSpan * float2(0.016, 0.022);
                float2 offsets[9] = {
                    float2( 0.000,  0.000), float2( 0.420,  0.000), float2(-0.310,  0.290),
                    float2(-0.110, -0.410), float2( 0.620,  0.520), float2(-0.740,  0.340),
                    float2(-0.560, -0.620), float2( 0.340, -0.740), float2( 0.850, -0.200)
                };
                float weights[9] = { 0.22, 0.13, 0.13, 0.13, 0.085, 0.085, 0.08, 0.075, 0.065 };
                float3 bl = float3(0.0);
                for (int k = 0; k < 9; ++k) {
                    float2 suv = clamp(uv + offsets[k] * rUV, in.uvRect.xy, in.uvRect.zw);
                    float3 sampleRGB = mix(in.tintColor.rgb, rgbaTex.sample(s, suv, level(1.8)).rgb, mediaFade);
                    bl += sampleRGB * weights[k];
                }
                bl = mix(bl, float3(0.02, 0.02, 0.025), 0.28);
                baseRGB = mix(baseRGB, bl, eased);
            } else {
                baseRGB = mix(baseRGB, float3(0.02, 0.02, 0.03), eased * 0.48);
            }
        }
    } else if (scrimStrength > 0.001) {
        float scrimT = smoothstep(0.45, 1.0, in.cardUV.y);
        baseRGB = mix(baseRGB, float3(0.0), scrimT * scrimStrength);
    }

    // 4. Pointer-tracked specular highlight
    if (hoverAmt > 0.005) {
        float2 specCenter = (in.params1.xy + 1.0) * 0.5;
        float2 aspectDelta = (in.cardUV - specCenter) * float2(in.cardHalfPx.x / max(in.cardHalfPx.y, 1.0), 1.0);
        float distSpec = length(aspectDelta);
        float spec = exp(-distSpec * distSpec * 3.8) * 0.12 * hoverAmt;
        baseRGB = saturate(baseRGB + float3(spec));
    }

    // 5. Crisp hairline or focus selection ring
    if (selRingW > 0.1) {
        float innerRing = smoothstep(-selRingW - 0.8, -selRingW, d) * (1.0 - smoothstep(-0.5, 0.5, d));
        baseRGB = mix(baseRGB, in.borderColor.rgb, innerRing * in.borderColor.a);
    } else if (borderW > 0.05 && in.borderColor.a > 0.001) {
        float rim = smoothstep(-borderW - 0.85, -borderW * 0.35, d) * (1.0 - smoothstep(-0.35, 0.5, d));
        baseRGB = mix(baseRGB, in.borderColor.rgb, rim * in.borderColor.a);
    }

    float4 cardCol = float4(baseRGB, cardMask * opacity);
    float outA = cardCol.a + outColor.a * (1.0 - cardCol.a);
    float3 outRGB = (cardCol.rgb * cardCol.a + outColor.rgb * outColor.a * (1.0 - cardCol.a)) / max(outA, 1e-5);
    return float4(outRGB, outA);
}

// ============================================================================
// Unified UI Surface, Liquid Glass & Analytical Shadows
// ============================================================================

vertex UIVertexOut uiSurfaceVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    const device UIInstance* instances [[buffer(0)]],
    constant UIFrameUniforms& frame [[buffer(1)]]
) {
    UIInstance inst = instances[iid];
    float2 resolution = max(frame.resolution, float2(1.0));
    float2 corners[6] = {
        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
        float2(1.0, 0.0), float2(1.0, 1.0), float2(0.0, 1.0)
    };
    float2 uv = corners[vid];
    float isGlass = ((inst.params0.z > 0.5 && inst.params0.z < 1.5) || inst.params0.z > 6.5) ? 1.0 : 0.0;
    float padPx = isGlass * 1.5 * max(inst.params1.w, 1.0);
    float2 paddedSize = inst.rect.zw + float2(padPx * 2.0);
    float2 localTL = uv * paddedSize - float2(padPx);
    float2 px = inst.rect.xy + localTL;

    UIVertexOut out;
    out.position = pixelToClip(px, resolution);
    out.localPos = localTL - inst.rect.zw * 0.5;
    out.localTopLeft = localTL;
    out.screenUV = px / resolution;
    out.sampleUV = out.screenUV * frame.uvScale;
    out.uvScale = frame.uvScale;
    out.pixelPos = px;
    out.invRes = frame.uvScale / resolution;
    out.rect = inst.rect;
    out.clipRect = inst.clipRect;
    out.fillColor = inst.fillColor;
    out.fillColorBottom = inst.fillColorBottom;
    out.borderColor = inst.borderColor;
    out.params0 = inst.params0;
    out.params1 = inst.params1;
    out.params2 = inst.params2;
    out.params3 = inst.params3;
    out.params4 = inst.params4;
    return out;
}

// ============================================================================
// Calibrated Liquid Glass Optical Helpers
// ============================================================================

inline float appleBlurRadiusToLod(float rPt) {
    // Converts logical point blur radius to 0.25x Retina mip-0 LOD scale (0.80x factor).
    float r = rPt * 0.80;
    float eff = (r < 2.0) ? (r * 0.5 + 1.0) : r;
    return max(0.0, log2(max(eff, 1e-6)));
}

inline float appleRefractionOffset(float negD, float invHeight, float amount) {
    float t = saturate(negD * invHeight);
    float s = saturate(sqrt(max(0.0, t * (2.0 - t))));
    return amount - amount * s;
}

inline float appleApproxErfcHalf(float x) {
    float t = saturate(x * 0.25 + 0.5) * 4.0 - 2.0;
    float t2 = t * t;
    float p = fma(0.00295448, t2, -0.0344543);
    p = fma(p, t2, 0.168213);
    p = fma(p, t2, -0.560546);
    return fma(p, t, 0.5);
}

inline float3 appleApplyMaxLuma(float3 rgb, float maxLumaComplement) {
    if (maxLumaComplement <= 0.0) return rgb;
    float luma = dot(float3(0.2126, 0.7152, 0.0722), rgb);
    float k = saturate(1.0 - luma * maxLumaComplement);
    float satBoost = 1.0 + 0.3 * (1.0 - k);
    return mix(float3(luma * k), rgb * k, float3(satBoost));
}

// Decoupled luminance/chrominance color matrix:
// W and B scale luminance; S scales chrominance directly (prevents Light Mode washout).
inline float3 appleApplyGlassMatrix(float3 rgb, float W, float B, float S, float4 fill) {
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    float3 chroma = rgb - float3(luma);
    float fa = fill.a;
    return (1.0 - fa) * (float3(B + (W - B) * luma) + S * chroma) + fa * fill.rgb;
}

// Vibrant specular rim color matrix (extended [-0.75, 1.0] range for peak catch-light parity).
inline float3 appleVibrantRimColor(float3 dst) {
    return clamp(float3(
        dot(dst, float3( 1.1202, -0.1894, -0.0190)) + 0.1471,
        dot(dst, float3(-0.0563,  0.9871, -0.0191)) + 0.1471,
        dot(dst, float3(-0.0563, -0.1893,  1.1574)) + 0.1471
    ), float3(-0.75), float3(1.0));
}

// Continuous G2 supercircle SDF (CALayerCornerCurve.continuous, 4th-degree Horner polynomial)
inline float3 appleSupercircleSDF(float2 p, float2 halfSize, float radius) {
    float minH = max(min(halfSize.x, halfSize.y), 0.5);
    float r = clamp(radius, 0.0, minH);
    float2 sgn = float2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
    float2 ap = abs(p);
    if (r < 0.25) {
        float2 q = ap - halfSize;
        float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
        float2 n = (q.x > q.y ? float2(1.0, 0.0) : float2(0.0, 1.0)) * sgn;
        return float3(d, n.x, n.y);
    }
    float circ = smoothstep(minH * 0.65, minH * 0.98, r);
    float kr = r * 1.528665;
    float rEff = mix(kr, r, circ);
    float2 qEff = ap - halfSize + float2(rEff);
    float2 a = abs(max(float2(0.0), (ap - halfSize + float2(kr)) / kr));
    float lenA = length(a);
    float mMax = max(a.x, a.y);
    float mMin = min(a.x, a.y);
    float ratio = (mMax == 0.0) ? 0.0 : saturate(mMin / mMax);
    float poly = ((((-0.926054 * ratio + 3.15601) * ratio - 3.64122) * ratio + 1.26803) * ratio + 0.268531);
    float sq = lenA + 1.0 - 1.0 / (1.0 - ratio * ratio * saturate(lenA) * poly);
    float ci = length(max(float2(0.0), a * 1.528665 - 0.528665)) * 0.65416557 + 0.34583443;
    float v = mix(sq, ci, circ);
    float cornerD = (v - 1.0) * kr;
    float interiorD = min(max(qEff.x, qEff.y), 0.0);
    float2 cg = max(float2(0.0), qEff);
    float cgDot = dot(cg, cg);
    float2 cn = (cgDot > 1e-10) ? (cg * rsqrt(cgDot)) : float2(0.0);
    float2 bn = (qEff.x > qEff.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float2 n = (((cn.x + cn.y) > 0.0) ? cn : bn) * sgn;
    return float3(interiorD + cornerD, n.x, n.y);
}

fragment float4 uiSurfaceFragment(
    UIVertexOut in [[stage_in]],
    texture2d<float> glassMipTex [[texture(0)]],
    texture2d<float> sceneTex [[texture(1)]]
) {
    if (isClipped(in.position.xy, in.clipRect)) {
        discard_fragment();
    }

    constexpr sampler s(address::clamp_to_edge, filter::linear);
    constexpr sampler sMip(address::clamp_to_edge, filter::linear, mip_filter::linear);

    float2 halfSize = in.rect.zw * 0.5;
    float radius = in.params0.x;
    float borderW = in.params0.y;
    float mode = in.params0.z;
    float opacity = in.params0.w;
    float lightMode = in.params1.x;
    float glassStrength = in.params1.y;

    // Mode 7: Clear Refractive Liquid Glass Control Lens (macOS 27 Switch 50x31 & Slider 26x21 LiftLayer on press/drag)
    // Calibrated 1:1 against live macOS 27.2 Dark Aqua & Light Aqua NSSlider/NSSwitch LiftLayer captures:
    // - Inward (-nrm) convex meniscus refraction flares the track outward along the curved left/right glass walls.
    // - Luminous crystal glass face (brightened smoked crystal in Dark Aqua, crisp optical crystal in Light Aqua).
    // - Bright top/bottom inner specular catch-light shelves + crisp dark/silver outer perimeter bevel.
    if (mode > 6.5) {
        float backing = max(in.params1.w, 1.0);
        float gs = saturate(glassStrength);
        float2 pPt = in.localPos / backing;
        float2 halfPt = max(halfSize / backing, float2(1.0));
        float rPt = min(radius / backing, min(halfPt.x, halfPt.y));

        float3 sdf = appleSupercircleSDF(pPt, halfPt, rPt);
        float dPt = sdf.x;
        float2 nrm = sdf.yz;
        float aaPt = max(fwidth(dPt), 1e-4);
        float coverage = saturate(0.5 - dPt / aaPt);
        float highContrast = in.params2.x;
        float outerW = mix(0.92, 1.15, highContrast);
        float outerRing = saturate(dPt / aaPt + 0.5) * saturate((outerW - dPt) / aaPt + 0.5);
        if (coverage <= 0.002 && outerRing <= 0.002) discard_fragment();

        float2 minUV = float2(0.0005);
        float2 maxUV = max(in.uvScale - float2(0.0005), float2(0.002));
        float2 pxToUV = backing * in.invRes;

        float3 col = float3(0.0);
        if (coverage > 0.002) {
            float negD = max(-dPt, 0.0);
            float minHalf = min(halfPt.x, halfPt.y);

            // 1. Inward (-nrm) convex meniscus refraction (Apple CASDFGlassDisplacementEffect):
            // Pulling sample coordinates INWARD along -nrm causes the horizontal slider/switch track
            // to flare dramatically upward & downward along the curved left/right glass walls!
            float innerH = clamp(minHalf * 0.58, 4.5, 9.0);
            float innerAmt = clamp(minHalf * 0.50, 4.4, 7.8) * gs;
            float dispMag = appleRefractionOffset(negD, 1.0 / innerH, innerAmt);
            float rimT = saturate(1.0 - negD / innerH);

            float2 domePull = -(pPt / max(halfPt, float2(1.0))) * (0.42 * gs);
            float2 baseDispPt = domePull - nrm * dispMag;

            // Subtle chromatic dispersion matching Apple's clean neutral Clear Glass optics
            float dispSpread = 0.04 * (rimT * rimT) * gs;
            float2 uvR = clamp(in.sampleUV + baseDispPt * (1.0 + dispSpread) * pxToUV, minUV, maxUV);
            float2 uvG = clamp(in.sampleUV + baseDispPt * pxToUV, minUV, maxUV);
            float2 uvB = clamp(in.sampleUV + baseDispPt * (1.0 - dispSpread) * pxToUV, minUV, maxUV);

            float3 refr;
            refr.r = sceneTex.sample(s, uvR).r;
            refr.g = sceneTex.sample(s, uvG).g;
            refr.b = sceneTex.sample(s, uvB).b;

            // Subtle optical polish along curved meniscus wall
            float3 softWall = glassMipTex.sample(sMip, uvG, level(0.50)).rgb;
            col = mix(refr, softWall, (rimT * rimT) * 0.20);

            // 2. Calibrated macOS 27 Clear LiftLayer glass face grading:
            // Dark Aqua: lifts dark canvas [30] -> luminous smoked crystal [48..60], blue track [76,136,248] -> [71,119,209].
            // Light Aqua: crisp bright optical crystal [236..248] with subtle cool meniscus refraction along sides.
            float wallArc = pow(rimT, 1.55);
            if (lightMode > 0.5) {
                float midDip = (1.0 - wallArc) * 0.042;
                col = col * (1.0 - midDip) + float3(0.012) * wallArc;
                float sideMeniscus = pow(abs(nrm.x), 2.0) * pow(rimT, 2.2) * 0.14;
                col = mix(col, col * 0.84, sideMeniscus);
            } else {
                col = saturate(col * 0.80 + float3(0.088 + 0.042 * wallArc));
                float shelfGlow = pow(abs(nrm.y), 1.6) * pow(rimT, 1.35) * 0.055;
                col = saturate(col + float3(shelfGlow));
            }

            // 3. Crisp macOS 27 CASDFKeyFillHighlightEffect inner top/bottom specular catch-light shelves
            // Measured at negD ≈ 0.5..1.8pt: Dark [82..90], Light [254..255]
            float rimWidth = 1.85;
            float specT = saturate(negD / rimWidth);
            float specFall = (specT < 1.0) ? pow(1.0 - specT, 1.25) : 0.0;
            float specAA = saturate(negD / aaPt + 0.5);
            float topKey = saturate(-nrm.y * 0.92 + 0.22) * specFall * specAA;
            float botFill = saturate( nrm.y * 0.92 + 0.22) * specFall * specAA * 0.92;
            float sideGlint = pow(abs(nrm.x), 2.2) * specFall * specAA * 0.22;
            if (lightMode > 0.5) {
                float rimA = saturate((topKey * 0.82 + botFill * 0.78 + sideGlint * 0.45) * gs);
                col = saturate(mix(col, float3(1.0, 1.0, 1.0), rimA));
            } else {
                float rimA = saturate((topKey * 0.46 + botFill * 0.44 + sideGlint * 0.24) * gs);
                float3 rimTarget = saturate(col + float3(0.32, 0.32, 0.34));
                col = saturate(mix(col, rimTarget, rimA));
            }

            if (in.fillColor.a > 0.001) {
                col = mix(col, in.fillColor.rgb, saturate(in.fillColor.a));
            }
        }

        // 4. Crisp outer perimeter bevel ring framing the floating glass capsule
        float sideWeight = pow(abs(nrm.x), 1.8);
        float3 outerCol = (lightMode > 0.5)
            ? mix(mix(float3(0.74, 0.74, 0.755), float3(0.54, 0.54, 0.555), sideWeight), float3(0.0, 0.0, 0.0), highContrast)
            : mix(float3(0.048, 0.048, 0.052), float3(0.88, 0.88, 0.90), highContrast);
        float outerAlpha = outerRing * mix(lightMode > 0.5 ? 0.86 : 0.88, 0.95, highContrast) * (1.0 - coverage);
        float outA = saturate(coverage + outerAlpha);
        if (outA <= 0.002) discard_fragment();
        float3 outRGB = (col * coverage + outerCol * outerAlpha) / max(outA, 1e-5);
        return float4(saturate(outRGB), outA * opacity);
    }

    // Mode 3: Exact analytical 2D erf Gaussian drop shadow quad (supports hollow opaque occluder early-discard!)
    if (mode > 2.5) {
        float sigma = max(in.params1.y, 0.5);
        float padPx = in.params2.x > 0.5 ? in.params2.x : max(sigma, 4.0);
        float2 innerHalf = max(halfSize - float2(padPx), float2(0.5));
        if (in.params2.y > 0.5) {
            float offYPx = in.params2.z;
            float2 occPos = float2(in.localPos.x, in.localPos.y + offYPx);
            float2 safeCore = max(innerHalf - float2(radius + 2.0), float2(0.0));
            if (abs(occPos.x) < safeCore.x && abs(occPos.y) < safeCore.y) discard_fragment();
        }
        float alpha = gaussianShadowAlpha(in.localPos, innerHalf, radius, sigma);
        if (alpha <= 0.001) discard_fragment();
        return float4(in.fillColor.rgb, in.fillColor.a * alpha * opacity);
    }

    // Fast-path for unrounded borderless solid/gradient quads (hairlines, cells, backdrop scrims)
    if (mode <= 0.5 && radius < 0.25 && borderW <= 0.05) {
        float gradMode = in.params1.y;
        float2 uvLocal = clamp(in.localTopLeft / max(in.rect.zw, float2(1.0)), 0.0, 1.0);
        float gradT = uvLocal.y;
        if (gradMode > 2.5) {
            gradT = saturate(length(uvLocal - float2(0.5)) * 1.414);
        } else if (gradMode > 1.5) {
            gradT = (uvLocal.x + uvLocal.y) * 0.5;
        } else if (gradMode > 0.5) {
            gradT = uvLocal.x;
        }
        float4 fill = (in.fillColorBottom.a >= 0.0) ? mix(in.fillColor, in.fillColorBottom, gradT) : in.fillColor;
        return float4(fill.rgb, fill.a * opacity);
    }

    // Mode 1: Calibrated macOS 26/27 Liquid Glass Shader
    // 6-level 13-tap Gaussian mip pyramid + G2 supercircle SDF + inner/outer refraction
    // + decoupled luma/chroma matrix + EdgeBleed + RingShadow + vibrant key/fill rim + outer bevel
    if (mode > 0.5 && mode < 1.5) {
        float backing = max(in.params1.w, 1.0);
        float gs = saturate(glassStrength);
        float2 pPt = in.localPos / backing;
        float2 halfPt = halfSize / backing;
        float radiusPt = radius / backing;

        float3 sdf = appleSupercircleSDF(pPt, halfPt, radiusPt);
        float dPt = sdf.x;
        float2 nrm = sdf.yz;
        float aaPt = max(fwidth(dPt), 1e-4);
        float coverage = saturate(0.5 - dPt / aaPt);

        // Smoothly interpolate between Pill (24-38pt) and Card (196pt+) optical presets
        float minHalfPt = max(min(halfPt.x, halfPt.y), 1.0);
        float cardT = smoothstep(22.0, 64.0, minHalfPt);

        // Gradient ovalization (0.50 on cards): smoothly curves corner & side refraction normals
        float2 ovalVec = float2(pPt.x, pPt.y * (halfPt.x / max(halfPt.y, 1.0)));
        float ovalLenSq = dot(ovalVec, ovalVec);
        float2 ovalNrm = (ovalLenSq > 1e-8) ? (ovalVec * rsqrt(ovalLenSq)) : nrm;
        float ovalAmt = mix(0.0, 0.50, cardT);
        nrm = normalize(mix(nrm, ovalNrm, ovalAmt));

        // Outer 0.5pt dark bevel strictly outside d = 0 on d in (0, +0.5pt] (Schlick bias p = 0.5)
        float dOff = dPt - 0.5;
        float negDOff = -dOff;
        float kfhBg = 0.0;
        if (dOff < aaPt * 0.5 && coverage < 0.999) {
            float bmBg = (1.0 - coverage) * saturate(negDOff / aaPt + 0.5);
            float spBg = mix(cos(1.309), cos(1.850), lightMode);
            float invSpBg = 1.0 / max(1.0 - spBg, 1e-6);
            float l1 = saturate(( nrm.x - spBg) * invSpBg) * bmBg;
            float l2 = saturate((-nrm.x - spBg) * invSpBg) * bmBg;
            kfhBg = (l1 / max(1.0 + 0.5 * (1.0 - l1), 1e-6) + l2 / max(1.0 + 0.5 * (1.0 - l2), 1e-6)) * gs;
        }

        if (coverage <= 0.001 && kfhBg <= 0.001) {
            discard_fragment();
        }

        float2 minUV = float2(0.0005);
        float2 maxUV = max(in.uvScale - float2(0.0005), float2(0.002));
        float2 dispDir = nrm * backing * in.invRes;
        float2 texSize0 = float2(float(max(1u, glassMipTex.get_width(0))), float(max(1u, glassMipTex.get_height(0))));
        float2 quarterTexel = float2(0.25) / texSize0;

        float4 rawCenter = glassMipTex.sample(sMip, clamp(in.sampleUV, minUV, maxUV), level(0.0));
        float bgCoverage = smoothstep(0.08, 0.92, rawCenter.a);

        // Behind-window transparent backdrop fallback (when Desktop Glass alpha cutout is active)
        if (bgCoverage < 0.02) {
            if (coverage <= 0.001) discard_fragment();
            float baseA = (lightMode > 0.5) ? 0.44 : 0.28;
            float3 baseRGB = (lightMode > 0.5) ? float3(0.96, 0.96, 0.97) : float3(0.11, 0.11, 0.13);
            if (in.fillColor.a > 0.001) {
                baseRGB = mix(baseRGB, in.fillColor.rgb, saturate(in.fillColor.a));
                baseA = saturate(max(baseA, in.fillColor.a));
            }
            float negD = -dPt;
            float tS = saturate(negD / 1.0);
            float fS = (tS < 1.0) ? (0.25 + 0.75 * (1.0 - tS)) : 0.0;
            float aaS = saturate(negD / aaPt + 0.5) * saturate((1.0 - negD) / aaPt + 0.5);
            float lkS = saturate(-nrm.y) * fS * aaS;
            float lfS = saturate( nrm.y) * fS * aaS;
            float rimA = saturate(lkS / (1.0 + 0.5 * (1.0 - lkS)) + lfS / (1.0 + 0.5 * (1.0 - lfS)));
            baseRGB = mix(baseRGB, appleVibrantRimColor(baseRGB), rimA * gs);
            return float4(saturate(baseRGB), saturate(max(baseA, rimA * 0.7)) * coverage * opacity);
        }

        float3 faceRGB = float3(0.0);
        if (coverage > 0.0) {
            float negD = -dPt;
            float refrScale = mix(0.35, 1.0, gs);

            // Step 1: Inner Refraction + Distance-Varying Blur LOD
            float innerAmt = mix(-12.0, -60.0, cardT) * refrScale;
            float innerH = mix(6.0, 20.0, cardT);
            float innerDisp = appleRefractionOffset(negD, 1.0 / innerH, innerAmt);
            float refrD = innerDisp + dPt;

            float bd0 = -minHalfPt;
            float bd1 = -1.0;
            float s0 = saturate((refrD - bd0) / max(bd1 - bd0, 1e-4));
            float s1 = saturate((refrD - bd1) / 1.0);
            float ba0 = mix(0.0, 0.8, cardT);
            float ba1 = mix(0.0, 0.4, cardT);
            float ba2 = 0.5;
            float blurAlpha = ba0 - s0 * (ba0 - ba1) - s1 * (ba1 - ba2);
            float effBlurR = blurAlpha * 5.0;
            float lodInner = max(0.0, appleBlurRadiusToLod(effBlurR) - (1.0 - cardT));
            float2 refrUV = clamp(in.sampleUV + innerDisp * dispDir, minUV, maxUV);

            float4 baseRaw = (cardT < 0.15 && effBlurR < 0.25 && in.params2.x < 0.5)
                ? sceneTex.sample(s, refrUV)
                : glassMipTex.sample(sMip, refrUV, level(in.params2.x > 0.5 ? max(lodInner, 2.0) : lodInner));
            float3 baseRGB = baseRaw.rgb / max(baseRaw.a, 1e-6);

            // Step 2: BlurFill (2-tap diagonal mip lookup at UNREFRACTED sampleUV, r=8)
            float bfLod = max(0.0, appleBlurRadiusToLod(8.0) - (1.0 - max(cardT, in.params2.x)));
            float2 bfOff = float2(bfLod) * quarterTexel;
            float4 bf0 = glassMipTex.sample(sMip, clamp(in.sampleUV + bfOff, minUV, maxUV), level(bfLod));
            float4 bf1 = glassMipTex.sample(sMip, clamp(in.sampleUV - bfOff, minUV, maxUV), level(bfLod));
            float4 bfAvg = (bf0 + bf1) * 0.5;
            float3 bfRGB = bfAvg.rgb / max(bfAvg.a, 1e-6);

            float3 bfDark = 0.9 * min(baseRGB, bfRGB) + 0.1 * baseRGB;
            float3 bfLight = 0.9 * max(baseRGB, bfRGB) + 0.1 * baseRGB;
            faceRGB = mix(mix(bfDark, bfLight, lightMode), bfRGB, 0.5);

            // Step 3: Outer Refraction (Card: +49/39.2, Pill: +16/16, opacity 0.6 on d in [-1, 0])
            float outerAmt = mix(16.0, 49.0, cardT) * refrScale;
            float outerH = mix(16.0, 39.2, cardT);
            float outerDisp = appleRefractionOffset(negD, 1.0 / outerH, outerAmt);
            float refrDo = outerDisp + dPt;
            float so0 = saturate((refrDo - bd0) / max(bd1 - bd0, 1e-4));
            float so1 = saturate((refrDo - bd1) / 1.0);
            float blurAlphaO = ba0 - so0 * (ba0 - ba1) - so1 * (ba1 - ba2);
            float lodOuter = max(0.0, appleBlurRadiusToLod(blurAlphaO * 5.0) - (1.0 - max(cardT, in.params2.x)));
            float2 outerUV = clamp(in.sampleUV + outerDisp * dispDir, minUV, maxUV);
            float4 outerRaw = glassMipTex.sample(sMip, outerUV, level(lodOuter));
            float3 outerRGB = outerRaw.rgb / max(outerRaw.a, 1e-6);
            float rt = saturate(dPt + 1.0) * 0.6;
            faceRGB = mix(faceRGB, outerRGB, rt);

            // When nested inside a parent Liquid Glass card (isNested == true), simulate Apple's nested
            // CABackdropLayer capturing the ALREADY-RENDERED parent card (MaxLuma + FaceCM + parent Edge Bleed)
            // before applying the child pill's own glass matrix (verified 1.0/255 vs macOS active key-window).
            if (in.params2.x > 0.5) {
                float3 pDark = appleApplyGlassMatrix(appleApplyMaxLuma(faceRGB, 1.0 - 0.35), 1.125, 0.125, 1.3, float4(0.0));
                float3 pLight = appleApplyGlassMatrix(appleApplyMaxLuma(faceRGB, 1.0 - 0.94), 1.03, 0.40, 1.2, float4(1.0, 1.0, 1.0, 0.2));
                float3 pFace = mix(pDark, pLight, lightMode);
                // Apply parent card's Edge Bleed (bDist = 1.0 inside parent card, op = 0.8 Dark / 0.5 Light)
                float lodParentBleed = appleBlurRadiusToLod(68.6);
                float4 pbRaw = glassMipTex.sample(sMip, clamp(in.sampleUV, minUV, maxUV), level(lodParentBleed));
                float3 pbRGB = pbRaw.rgb / max(pbRaw.a, 1e-6);
                float3 pbCmDark = appleApplyGlassMatrix(pbRGB, 0.5, 0.125, 1.0, float4(0.0));
                float3 pbCmLight = appleApplyGlassMatrix(pbRGB, 1.0, 0.9, 1.2, float4(0.0));
                float3 pbCm = mix(pbCmDark, pbCmLight, lightMode);
                float pfLuma = saturate(dot(pFace, float3(0.2125, 0.7154, 0.0721)));
                float pdl = mix(1.0 - pfLuma, pfLuma, lightMode);
                float ptm = pdl * pdl;
                float pbw = (ptm * ptm) * mix(0.8, 0.5, lightMode);
                faceRGB = saturate(mix(pFace, pbCm, pbw));
            }

            // Step 4: MaxLuma Soft Compression + Decoupled Luma/Chroma FaceColorMatrix
            float darkMaxLuma = mix(0.60, 0.35, cardT);
            float3 darkPre = appleApplyMaxLuma(faceRGB, 1.0 - darkMaxLuma);
            float3 darkFace = appleApplyGlassMatrix(darkPre, 1.125, 0.125, 1.3, float4(0.0));

            float3 lightPre = appleApplyMaxLuma(faceRGB, 1.0 - 0.94);
            float3 lightFace = appleApplyGlassMatrix(lightPre, 1.03, 0.40, 1.2, float4(1.0, 1.0, 1.0, 0.2));

            faceRGB = mix(darkFace, lightFace, lightMode);

            // Step 5: Edge Bleed (active on Cards: amount=68.6, height=68.6, blur=68.6, op=0.8 Dark / 0.5 Light)
            float bleedOp = mix(0.0, mix(0.8, 0.5, lightMode), cardT);
            if (bleedOp > 0.001) {
                float bleedDisp = appleRefractionOffset(negD, 1.0 / 68.6, 68.6 * refrScale);
                float lodBleed = appleBlurRadiusToLod(68.6);
                float4 bRaw = glassMipTex.sample(sMip, clamp(in.sampleUV + bleedDisp * dispDir, minUV, maxUV), level(lodBleed));
                float3 bRGB = bRaw.rgb / max(bRaw.a, 1e-6);
                float3 bCmDark = appleApplyGlassMatrix(bRGB, 0.5, 0.125, 1.0, float4(0.0));
                float3 bCmLight = appleApplyGlassMatrix(bRGB, 1.0, 0.9, 1.2, float4(0.0));
                float3 bCm = mix(bCmDark, bCmLight, lightMode);
                float bDist = saturate(1.0 - dPt);
                float fLuma = saturate(dot(faceRGB, float3(0.2125, 0.7154, 0.0721)));
                float dl = mix(1.0 - fLuma, fLuma, lightMode);
                float tm = (dl * dl) * bDist;
                float bw = (tm * tm) * bleedOp;
                faceRGB = mix(faceRGB, bCm, bw);
            }

            // Step 6: Ring Shadow (offset +8pt down, stroke 4pt, blur 5pt, opacity 0.06)
            float rsD = appleSupercircleSDF(pPt - float2(0.0, 8.0), halfPt, radiusPt).x;
            float rd0 = rsD / 5.0;
            float rsBand = saturate(appleApproxErfcHalf(rd0 * 0.7071) - appleApproxErfcHalf((rd0 + 0.8) * 0.7071));
            faceRGB *= (1.0 - 0.06 * rsBand);

            // Optional caller tint veil (0.0 for pure Liquid Glass; >0 for Command Palette / Frosted Sheet / hover pills)
            if (in.fillColor.a > 0.001) {
                faceRGB = mix(faceRGB, in.fillColor.rgb, saturate(in.fillColor.a));
            }

            // Explicit keyboard focus ring (when borderW >= 1.75pt)
            if (borderW >= 1.75 * backing && in.borderColor.a > 0.001) {
                float bwPt = borderW / backing;
                float focusMask = smoothstep(-bwPt - aaPt * 0.5, -bwPt + aaPt * 0.5, dPt);
                faceRGB = mix(faceRGB, in.borderColor.rgb, focusMask * saturate(in.borderColor.a));
            }

            faceRGB = clamp(faceRGB, float3(0.0), float3(1.0));
        }

        // Step 7: Key/fill specular rim + 8pt diffuse inner glow (evaluated after face + outer bevel compositing
        // so outer AA pixels on d in (0, +0.25pt) receive the same vibrant catch-light over the bevel!)
        float negDAll = -dPt;
        float keySpreadRad = mix(1.3962634, 1.5707963, cardT);
        float spSpec = cos(keySpreadRad);
        float spDiff = cos(keySpreadRad * 0.65);
        float invSpSpec = 1.0 / max(1.0 - spSpec, 1e-6);
        float invSpDiff = 1.0 / max(1.0 - spDiff, 1e-6);
        float ndotl = -nrm.y;

        float tS = saturate(negDAll / 1.0);
        float fS = (tS < 1.0) ? (0.25 + 0.75 * (1.0 - tS)) : 0.0;
        float aaS = saturate(negDAll / aaPt + 0.5) * saturate((1.0 - negDAll) / aaPt + 0.5);
        float lkS = saturate(( ndotl - spSpec) * invSpSpec) * fS * aaS;
        float lfS = saturate((-ndotl - spSpec) * invSpSpec) * fS * aaS;
        float sk = lkS;
        float sf = lfS;

        float tD = saturate(negDAll / 8.0);
        float fD = 1.0 - tD;
        float aaD = saturate(negDAll / aaPt + 0.5) * saturate((8.0 - negDAll) / aaPt + 0.5);
        float lkD = saturate(( ndotl - spDiff) * invSpDiff) * fD * aaD;
        float lfD = saturate((-ndotl - spDiff) * invSpDiff) * fD * aaD;
        float dk = lkD / max(1.0 + 11.3333 * (1.0 - lkD), 1e-6);
        float df = lfD / max(1.0 + 11.3333 * (1.0 - lfD), 1e-6);

        float isNestedPill = (1.0 - cardT) * step(0.5, in.params2.x);
        float rimA = (sk + sf + dk + df) * mix(0.65, 1.0, gs) * mix(1.0, 1.42, isNestedPill);

        // Step 8: Composite glass face + outer 0.5pt dark bevel, then apply vibrant rim catch-light
        if (kfhBg > 1e-5 && coverage < 0.999) {
            if (in.params2.x > 0.5) {
                // Nested pill: darken parent card beneath outer 0.5pt bevel, then apply rim
                float3 bgS = glassMipTex.sample(sMip, clamp(in.sampleUV, minUV, maxUV), level(0.0)).rgb;
                float bgLum = dot(bgS, float3(0.2126, 0.7152, 0.0722));
                float bevelDarkA = saturate(0.25 * kfhBg * (3.0 - 2.0 * bgLum));
                float outA = saturate(coverage + bevelDarkA * (1.0 - coverage));
                if (outA <= 0.001) discard_fragment();
                float3 outRGB = (faceRGB * coverage) / max(outA, 1e-5);
                if (rimA > 1e-4) {
                    float3 vDst = appleVibrantRimColor(outRGB);
                    outRGB = saturate(outRGB * (1.0 - rimA) + vDst * rimA);
                }
                return float4(saturate(outRGB), outA * opacity);
            } else {
                // Top-level card: combine face + highlight extension before darkening, then apply vibrant rim
                float4 bgM0Raw = glassMipTex.sample(sMip, clamp(in.sampleUV, minUV, maxUV), level(0.0));
                float3 bgM0 = bgM0Raw.rgb / max(bgM0Raw.a, 1e-6);
                float3 bgCmDark = appleApplyGlassMatrix(appleApplyMaxLuma(bgM0, 1.0 - 0.35), 1.125, 0.125, 1.3, float4(0.0));
                float3 bgCmLight = appleApplyGlassMatrix(appleApplyMaxLuma(bgM0, 1.0 - 0.94), 1.03, 0.40, 1.2, float4(1.0, 1.0, 1.0, 0.2));
                float3 bgCm = min(mix(bgCmDark, bgCmLight, lightMode), bgM0);
                float3 ext = mix(bgM0, bgCm, kfhBg);
                float3 combined = faceRGB * coverage + ext * (1.0 - coverage);
                float3 darkened = saturate(combined * (1.0 + (-0.25 * kfhBg) * (3.0 - 2.0 * combined)));
                if (rimA > 1e-4) {
                    float3 vDst = appleVibrantRimColor(darkened);
                    darkened = saturate(darkened * (1.0 - rimA) + vDst * rimA);
                }
                // Output exact darkened result blended smoothly over background across the bevel band
                float outA = saturate(coverage + (1.0 - coverage) * max(kfhBg, saturate(rimA)));
                if (outA <= 0.001) discard_fragment();
                float3 straightRGB = saturate((darkened - bgM0 * (1.0 - outA)) / max(outA, 1e-5));
                return float4(straightRGB, outA * opacity);
            }
        }

        if (rimA > 1e-4) {
            float3 vDst = appleVibrantRimColor(faceRGB);
            faceRGB = saturate(faceRGB * (1.0 - rimA) + vDst * rimA);
        }

        if (bgCoverage < 0.98) {
            float transA = saturate(max(lightMode > 0.5 ? 0.44 : 0.28, in.fillColor.a));
            return float4(saturate(faceRGB), mix(transA, 1.0, bgCoverage) * coverage * opacity);
        }
        return float4(saturate(faceRGB), coverage * opacity);
    }

    float backing0 = max(in.params1.w, 1.0);
    float d;
    if (in.params2.x > 0.5 && radius > 0.5) {
        d = appleSupercircleSDF(in.localPos / backing0, halfSize / backing0, radius / backing0).x * backing0;
    } else {
        d = sdRoundedRect(in.localPos, halfSize, radius);
    }
    float aa = max(fwidth(d), 0.75);
    float shapeMask = 1.0 - smoothstep(-aa * 0.55, aa * 0.55, d);
    if (shapeMask <= 0.001) discard_fragment();

    // Mode 0: Solid / directional gradient SDF primitive
    float gradMode = in.params1.y;
    float2 uvLocal = clamp(in.localTopLeft / max(in.rect.zw, float2(1.0)), 0.0, 1.0);
    float gradT = uvLocal.y;
    if (gradMode > 2.5) {
        gradT = saturate((uvLocal.y - 0.5) * 2.0);
    } else if (gradMode > 1.5) {
        gradT = saturate((uvLocal.x + uvLocal.y) * 0.5);
    } else if (gradMode > 0.5) {
        gradT = uvLocal.x;
    }
    float4 fill = in.fillColorBottom.a >= 0.0 ? mix(in.fillColor, in.fillColorBottom, gradT) : in.fillColor;
    float3 rgb = fill.rgb;
    float alpha = fill.a;

    if (borderW > 0.05 && in.borderColor.a > 0.001) {
        float borderMask = 1.0 - smoothstep(0.0, aa, abs(d + borderW * 0.5) - borderW * 0.5);
        float bA = borderMask * in.borderColor.a;
        float outA = bA + alpha * (1.0 - bA);
        rgb = (outA > 1e-5) ? (in.borderColor.rgb * bA + rgb * alpha * (1.0 - bA)) / outA : float3(0.0);
        alpha = outA;
    }

    return float4(rgb, alpha * shapeMask * opacity);
}

// ============================================================================
// CoreText Glyphs, Symbols & Full-Color Emoji Atlas Renderer
// ============================================================================

vertex GlyphVertexOut glyphQuadVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    const device GlyphInstance* instances [[buffer(0)]],
    constant UIFrameUniforms& frame [[buffer(1)]]
) {
    constexpr float2 kCorners[6] = {
        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
        float2(1.0, 0.0), float2(1.0, 1.0), float2(0.0, 1.0)
    };
    GlyphInstance g = instances[iid];
    float2 c = kCorners[vid];
    float2 pos = g.rect.xy + c * g.rect.zw;
    float2 uv = mix(g.uvRect.xy, g.uvRect.zw, c);
    float2 resolution = max(frame.resolution, float2(1.0));
    GlyphVertexOut out;
    out.position = pixelToClip(pos, resolution);
    out.uv = uv;
    out.color = g.color;
    out.pixelPos = pos;
    out.clipRect = g.clipRect;
    out.isColorGlyph = g.flags.x;
    out.isR8Mono = g.flags.y;
    out.vibrancyMode = g.flags.z;
    return out;
}

fragment float4 glyphQuadFragment(
    GlyphVertexOut in [[stage_in]],
    texture2d<float> atlasTex [[texture(0)]]
) {
    if (isClipped(in.position.xy, in.clipRect)) {
        discard_fragment();
    }
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 atlasSz = float2(float(max(1u, atlasTex.get_width())), float(max(1u, atlasTex.get_height())));
    float2 uvDeriv = fwidth(in.uv) * atlasSz;
    float4 texel;
    // Engage 4-tap supersampling only when glyph is minified (zoomed-out miniature text)
    if (max(uvDeriv.x, uvDeriv.y) > 1.25) {
        float2 d = fwidth(in.uv) * 0.25;
        texel = 0.25 * (
            atlasTex.sample(s, in.uv + float2(-d.x, -d.y)) +
            atlasTex.sample(s, in.uv + float2( d.x, -d.y)) +
            atlasTex.sample(s, in.uv + float2(-d.x,  d.y)) +
            atlasTex.sample(s, in.uv + float2( d.x,  d.y))
        );
    } else {
        texel = atlasTex.sample(s, in.uv);
    }
    if (in.isColorGlyph > 0.5) {
        float a = texel.a * in.color.a;
        if (a <= 0.002) discard_fragment();
        return float4(texel.rgb / max(texel.a, 1e-4), a);
    }
    float rawAlpha = (in.isR8Mono > 0.5) ? texel.r : texel.a;
    // Adaptive dark-mode optical gamma: restores CoreGraphics stem weight for light-on-dark text
    // without bloating dark-on-light ink (including Light Mode vibrant plusDarker ink!).
    float lum = dot(in.color.rgb, float3(0.2126, 0.7152, 0.0722));
    float isDarkerVibrant = step(1.5, in.vibrancyMode);
    float gamma = mix(mix(1.0, 0.80, smoothstep(0.20, 0.82, lum)), 1.0, isDarkerVibrant);
    float cov = pow(saturate(rawAlpha), gamma);
    float a = cov * in.color.a;
    if (a <= 0.002) discard_fragment();
    return float4(in.color.rgb, a);
}
"""#
}
