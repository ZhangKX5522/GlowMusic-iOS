#ifndef LUMIA_FLUID_SHADERS_H
#define LUMIA_FLUID_SHADERS_H

// 1:1 GLSL ES 3.00 port of Lumia iOS MetalLyricShaders.metal:
// - 4-layer rotating album artwork clouds + crossfade + 3-band audio breathing
// - Dual-Kawase downsample / upsample velvet blur
// - Dual-core organic Pinch swirl + Vibrance + BackdropLUT anti-clip + C-inf contrast + adaptive scrim + dithering

namespace lumia::shaders {

inline constexpr const char* kFullscreenVert = R"(#version 300 es
precision highp float;
out vec2 vUv;
void main() {
    float x = float((gl_VertexID << 1) & 2);
    float y = float(gl_VertexID & 2);
    // Top-left UV origin matching Metal: (0,0) = top-left, (1,1) = bottom-right
    gl_Position = vec4(x * 2.0 - 1.0, 1.0 - y * 2.0, 0.0, 1.0);
    vUv = vec2(x, y);
}
)";

inline constexpr const char* kFluidFrag = R"(#version 300 es
precision highp float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uSourceArtTex;
uniform sampler2D uDestArtTex;
uniform vec4 uFallbackColors[4];
uniform vec2 uResolution;
uniform float uTime;
uniform float uTransitionMix;
uniform float uHasArtwork;
uniform float uAudioBass;
uniform float uAudioMid;
uniform float uAudioHi;

vec2 rot2d(vec2 v, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return vec2(v.x * c - v.y * s, v.x * s + v.y * c);
}

vec3 sampleBlendedArtwork(vec2 uv, float mixVal) {
    vec2 safeUv = clamp(uv, vec2(0.03), vec2(0.97));
    if (mixVal >= 0.999) {
        return texture(uDestArtTex, safeUv).rgb;
    }
    if (mixVal <= 0.001) {
        return texture(uSourceArtTex, safeUv).rgb;
    }
    vec3 a = texture(uSourceArtTex, safeUv).rgb;
    vec3 b = texture(uDestArtTex, safeUv).rgb;
    return mix(a, b, mixVal);
}

void main() {
    float aspect = uResolution.x / max(1.0, uResolution.y);
    vec2 p = vec2((vUv.x - 0.5) * aspect, vUv.y - 0.5);
    float t = uTime;
    float bass = clamp(uAudioBass, 0.0, 1.0);
    float mid = clamp(uAudioMid, 0.0, 1.0);
    float hi = clamp(uAudioHi, 0.0, 1.0);

    float blobEnergy = mix(bass, mid, 0.10);
    float blobScale = 1.0 + 0.33 * (blobEnergy * blobEnergy);
    vec2 ps = p / blobScale;

    if (uHasArtwork < 0.5) {
        vec2 q = rot2d(ps, t * 0.06);
        float wTop = 1.0 - smoothstep(-0.55, 0.55, q.y);
        float wSide = smoothstep(-0.45, 0.45, q.x);
        vec3 cTop = mix(uFallbackColors[0].xyz, uFallbackColors[1].xyz, wSide);
        vec3 cBot = mix(uFallbackColors[2].xyz, uFallbackColors[3].xyz, 1.0 - wSide);
        vec3 fbCol = mix(cBot, cTop, wTop);
        // Add subtle secondary cloud swirl in fallback mode so palette breathes naturally
        vec2 c1 = vec2(sin(t * 0.11 + 0.4) * 0.24, cos(t * 0.09 + 1.1) * 0.28);
        float w1 = 0.42 * (1.0 - smoothstep(0.08, 0.85, length(ps - c1)));
        fbCol = mix(fbCol, uFallbackColors[1].xyz * 1.18, w1);
        vec2 c2 = vec2(cos(t * 0.14 + 2.1) * 0.26, sin(t * 0.12 + 0.7) * 0.30);
        float w2 = 0.36 * (1.0 - smoothstep(0.06, 0.72, length(ps - c2)));
        fbCol = mix(fbCol, uFallbackColors[3].xyz * 1.22, w2);

        fbCol = (fbCol - 0.5) * (1.0 + 0.076 * bass) + 0.5;
        float fbLuma = dot(fbCol, vec3(0.2126, 0.7152, 0.0722));
        fbCol = mix(vec3(fbLuma), fbCol, 1.0 + 0.166 * hi);
        fragColor = vec4(clamp(fbCol, 0.0, 1.0), 1.0);
        return;
    }

    float tMix = clamp(uTransitionMix, 0.0, 1.0);

    // Layer 0: full-bleed slowly rotating base cloud
    vec2 uv0 = rot2d(ps * 0.72, t * 0.065) + 0.5;
    vec3 col = sampleBlendedArtwork(uv0, tMix);

    // Layer 1: large diagonal warm/cool light stream
    vec2 c1 = vec2(sin(t * 0.11 + 0.4) * 0.18, cos(t * 0.09 + 1.1) * 0.24);
    vec2 d1 = ps - c1;
    vec2 uv1 = rot2d(d1 * 1.06, -t * 0.095 + 0.9) + 0.5;
    float w1 = 0.64 * (1.0 - smoothstep(0.10, 0.92, length(d1)));
    col = mix(col, sampleBlendedArtwork(uv1, tMix), w1);

    // Layer 2: mid-scale orbiting ambient glow
    vec2 c2 = vec2(cos(t * 0.14 + 2.1) * 0.25, sin(t * 0.12 + 0.7) * 0.30 - 0.06);
    vec2 d2 = ps - c2;
    vec2 uv2 = rot2d(d2 * 1.42, t * 0.13 + 2.4) + 0.5;
    float w2 = 0.56 * (1.0 - smoothstep(0.06, 0.70, length(d2)));
    col = mix(col, sampleBlendedArtwork(uv2, tMix), w2);

    // Layer 3: small accent nebula
    vec2 c3 = vec2(sin(t * 0.16 + 3.9) * 0.23, cos(t * 0.13 + 2.7) * 0.28 + 0.10);
    vec2 d3 = ps - c3;
    vec2 uv3 = rot2d(d3 * 1.82, -t * 0.17 + 4.2) + 0.5;
    float w3 = 0.45 * (1.0 - smoothstep(0.04, 0.56, length(d3)));
    col = mix(col, sampleBlendedArtwork(uv3, tMix), w3);

    col = (col - 0.5) * (1.0 + 0.076 * bass) + 0.5;
    float preLuma = dot(col, vec3(0.2126, 0.7152, 0.0722));
    col = mix(vec3(preLuma), col, 1.0 + 0.166 * hi);

    fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
)";

inline constexpr const char* kKawaseDownFrag = R"(#version 300 es
precision mediump float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uSrcTex;
uniform vec2 uHalfPixel;
uniform float uOffset;

void main() {
    // OpenGL FBO texture Y is bottom-up, matching vUv sampled consistently across FBOs
    vec2 uv = vec2(vUv.x, 1.0 - vUv.y);
    vec2 o = uHalfPixel * uOffset;
    vec4 sum = texture(uSrcTex, uv) * 4.0;
    sum += texture(uSrcTex, uv - o);
    sum += texture(uSrcTex, uv + o);
    sum += texture(uSrcTex, uv + vec2(o.x, -o.y));
    sum += texture(uSrcTex, uv - vec2(o.x, -o.y));
    fragColor = sum * 0.125;
}
)";

inline constexpr const char* kKawaseUpFrag = R"(#version 300 es
precision mediump float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uSrcTex;
uniform vec2 uHalfPixel;
uniform float uOffset;

void main() {
    vec2 uv = vec2(vUv.x, 1.0 - vUv.y);
    vec2 o = uHalfPixel * uOffset;
    vec4 sum = vec4(0.0);
    sum += texture(uSrcTex, uv + vec2(-o.x * 2.0, 0.0));
    sum += texture(uSrcTex, uv + vec2(-o.x, o.y)) * 2.0;
    sum += texture(uSrcTex, uv + vec2(0.0, o.y * 2.0));
    sum += texture(uSrcTex, uv + vec2(o.x, o.y)) * 2.0;
    sum += texture(uSrcTex, uv + vec2(o.x * 2.0, 0.0));
    sum += texture(uSrcTex, uv + vec2(o.x, -o.y)) * 2.0;
    sum += texture(uSrcTex, uv + vec2(0.0, -o.y * 2.0));
    sum += texture(uSrcTex, uv + vec2(-o.x, -o.y)) * 2.0;
    fragColor = sum * (1.0 / 12.0);
}
)";

inline constexpr const char* kFluidCompositeFrag = R"(#version 300 es
precision highp float;

in vec2 vUv;
out vec4 fragColor;

uniform sampler2D uBgTex;
uniform vec2 uResolution;
uniform float uTime;
uniform float uScrimStrength;
uniform float uBgSaturation;
uniform float uBgContrast;
uniform float uLyricsMode;

vec2 rot2d(vec2 v, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return vec2(v.x * c - v.y * s, v.x * s + v.y * c);
}

vec2 applyPinchSwirl(vec2 p, vec2 center, float radius, float twistRad, float pull) {
    vec2 disp = p - center;
    float dist = length(disp);
    if (dist < radius && dist > 1e-4) {
        float ratio = (radius - dist) / radius;
        float smoothR = ratio * ratio;
        vec2 twisted = rot2d(disp, smoothR * twistRad);
        twisted *= (1.0 - smoothR * pull);
        return center + twisted;
    }
    return p;
}

void main() {
    float aspect = uResolution.x / max(1.0, uResolution.y);
    vec2 p = vec2((vUv.x - 0.5) * aspect, vUv.y - 0.5);
    float t = uTime;

    // 1) Dual-core organic Pinch swirl warp
    vec2 pCenter1 = vec2(sin(t * 0.15) * 0.18, cos(t * 0.12 + 0.8) * 0.26);
    vec2 pCenter2 = vec2(cos(t * 0.13 + 2.6) * 0.20, sin(t * 0.16 + 1.9) * 0.28);
    vec2 pw = applyPinchSwirl(p, pCenter1, 0.73, sin(t * 0.18) * 0.42, 0.07);
    pw = applyPinchSwirl(pw, pCenter2, 0.65, cos(t * 0.15 + 1.4) * 0.36, -0.05);
    vec2 warpedTopDown = clamp(vec2(pw.x / max(0.001, aspect) + 0.5, pw.y + 0.5), vec2(0.015), vec2(0.985));
    vec2 glUv = vec2(warpedTopDown.x, 1.0 - warpedTopDown.y);

    vec3 c = texture(uBgTex, glUv).rgb;

    // 2) Step A: Vibrance saturation curve
    const vec3 kLumaW = vec3(0.2126, 0.7152, 0.0722);
    float luma = dot(c, kLumaW);
    float maxC = max(c.r, max(c.g, c.b));
    float minC = min(c.r, min(c.g, c.b));
    float chroma = maxC - minC;
    float lowGate = smoothstep(0.008, 0.068, chroma);
    float highCalm = 1.0 - smoothstep(0.45, 0.88, chroma);
    float baseSatBoost = mix(1.04, mix(1.10, 1.72, highCalm), lowGate);
    float satFactor = clamp(uBgSaturation, 0.15, 1.80) * baseSatBoost;
    c = clamp(mix(vec3(luma), c, satFactor), 0.0, 1.0);

    // 3) Step B: BackdropLUT velvet anti-clipping
    float excessR = max(0.0, c.r - max(c.g, c.b));
    float redPull = excessR * excessR * 0.30;
    c.r -= redPull;
    c.gb += redPull * 0.20;

    float excessB = max(0.0, c.b - max(c.r, c.g));
    float bluePull = excessB * excessB * 0.28;
    c.b -= bluePull;
    c.rg += bluePull * 0.16;
    c = clamp(c, 0.0, 1.0);

    // 4) Step C: C-infinity hue-preserving contrast curve
    float l2 = dot(c, kLumaW);
    float contrast = clamp(uBgContrast, 0.50, 1.55);
    float cAmt = clamp(contrast - 1.0, -0.50, 0.55) * 1.15;
    float lScale = 1.0 + (l2 * (3.0 - 2.0 * l2) - 1.0) * cAmt;
    c = clamp(c * lScale, 0.0, 1.0);

    // 5) Step D: Adaptive scrim with bright highlight guard
    float l3 = dot(c, kLumaW);
    float userScrim = clamp(uScrimStrength, 0.0, 0.85);
    float baseScrim = clamp(userScrim * 0.90 + 0.16, 0.04, 0.86);
    float lMode = clamp(uLyricsMode, 0.0, 1.0);
    float brightGuard = smoothstep(0.45, 0.95, l3) * mix(0.10, 0.17, lMode);
    float totalScrim = clamp(baseScrim + brightGuard + 0.02 * lMode, 0.04, 0.88);
    c *= (1.0 - totalScrim);

    float bottomShade = smoothstep(0.70, 1.0, vUv.y) * 0.08;
    c *= (1.0 - bottomShade);

    // 6) Interleaved gradient dithering (zero 8-bit banding)
    float dither = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
    fragColor = vec4(clamp(c + dither / 255.0, 0.0, 1.0), 1.0);
}
)";

} // namespace lumia::shaders

#endif // LUMIA_FLUID_SHADERS_H
