// Pure GPU ChatGPT-style aurora & latent-denoising shader for inline image generation cards.
// Zero texture samplers; adapts cleanly to both OLED Dark and crisp Light appearances.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>
using namespace metal;

static float igHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float igNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = igHash(i);
    float b = igHash(i + float2(1.0, 0.0));
    float c = igHash(i + float2(0.0, 1.0));
    float d = igHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float igFbm(float2 p) {
    float value = 0.0;
    float amp = 0.52;
    float2 shift = float2(17.3, 9.2);
    for (int i = 0; i < 3; i++) {
        value += amp * igNoise(p);
        p = p * 2.02 + shift;
        amp *= 0.48;
    }
    return value;
}

[[ stitchable ]] half4 imageGenAurora(float2 position, half4 color, float4 bounds, float4 state) {
    float2 size = max(bounds.xy, float2(1.0));
    float isLight = bounds.z;
    float time = state.x;
    float progress = saturate(state.y);
    float seed = state.z;

    float2 uv = position / size;
    float aspect = size.x / size.y;
    float2 p = float2((uv.x - 0.5) * aspect, uv.y - 0.5);

    // Slow domain-warped 3-octave organic latent clouds.
    float t = time * 0.34;
    float2 warp = float2(
        sin(p.y * 2.4 + t * 1.1 + seed) * 0.35 + cos(p.x * 2.1 - t * 0.8) * 0.25,
        cos(p.x * 2.6 - t * 0.9 + seed * 0.7) * 0.35 + sin(p.y * 2.0 + t * 0.7) * 0.25
    );
    float n1 = igFbm(p * 2.1 + warp + float2(t * 0.28, -t * 0.22));
    float n2 = igFbm(p * 2.8 - warp * 0.9 + float2(-t * 0.24, t * 0.31) + seed * 0.3);
    float n3 = 0.5 + 0.5 * sin((p.x + p.y) * 2.2 + n1 * 3.1 - t * 0.8);

    // Dark: obsidian indigo + sapphire #2463EB + violet #7C4DFF + sunset amber #F59E6C
    float3 darkBase = float3(0.055, 0.068, 0.145);
    float3 darkSapphire = float3(0.141, 0.388, 0.922);
    float3 darkViolet = float3(0.486, 0.302, 1.000);
    float3 darkAmber = float3(0.961, 0.620, 0.424);

    float3 darkCol = mix(darkBase, darkSapphire, smoothstep(0.18, 0.78, n1));
    darkCol = mix(darkCol, darkViolet, smoothstep(0.28, 0.86, n2) * 0.78);
    darkCol = mix(darkCol, darkAmber, smoothstep(0.62, 0.98, n3) * 0.56);

    // Light: pearl #F4F6FB + sky #93C5FD + lavender #C4B5FD + warm apricot #FDBA74
    float3 lightBase = float3(0.957, 0.965, 0.984);
    float3 lightSky = float3(0.576, 0.773, 0.992);
    float3 lightLavender = float3(0.769, 0.710, 0.992);
    float3 lightApricot = float3(0.992, 0.729, 0.455);

    float3 lightCol = mix(lightBase, lightSky, smoothstep(0.20, 0.80, n1) * 0.78);
    lightCol = mix(lightCol, lightLavender, smoothstep(0.26, 0.86, n2) * 0.72);
    lightCol = mix(lightCol, lightApricot, smoothstep(0.60, 0.98, n3) * 0.58);

    float3 rgb = mix(darkCol, lightCol, isLight);

    // Top-to-bottom focus front: grain & haze dissolve above `progress`.
    float front = progress;
    float belowFront = smoothstep(front - 0.14, front + 0.14, uv.y);
    float scanDist = uv.y - front;
    float scanBand = exp(-(scanDist * scanDist) / 0.0045);

    // Soft latent film grain, stronger below the focus front.
    float grainPhase = floor(time * 16.0) * 0.73;
    float grain = (igHash(position * 0.55 + grainPhase) - 0.5) * mix(0.018, 0.055, belowFront);
    rgb += grain;

    // Luminous horizontal focus shimmer gliding downward.
    float3 scanTint = mix(float3(0.62, 0.80, 1.00), float3(1.0, 1.0, 1.0), isLight);
    rgb += scanTint * scanBand * mix(0.24, 0.34, isLight);

    // Slow diagonal caustic sheen sweeping gently across the card.
    float sweepPos = fract(time * 0.16) * 2.2 - 0.6;
    float diag = (uv.x * 0.72 + uv.y * 0.28) - sweepPos;
    float caustic = exp(-(diag * diag) / 0.022);
    rgb += scanTint * caustic * mix(0.11, 0.16, isLight);

    // Subtle edge vignette for depth.
    float vignette = 1.0 - smoothstep(0.45, 0.98, length(p * float2(0.95, 1.15)));
    rgb = mix(rgb * mix(0.84, 0.95, isLight), rgb, vignette);

    // Keep strictly within SDR [0, 1].
    return half4(half3(clamp(rgb, 0.0, 1.0)), 1.0);
}
