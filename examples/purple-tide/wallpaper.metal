// Purple Tide: an example shader wallpaper for Aloe Engine. See WALLPAPERS.md.

// Helpers of your own go above wallpaper(), like in any Metal file.
static float band(float x) { return 0.5 + 0.5 * sin(x); }

float4 wallpaper(float2 uv, constant AloeInput& in) {
    float aspect = in.resolution.x / max(in.resolution.y, 1.0);
    float2 p = (uv - 0.5) * float2(aspect, 1.0);
    float2 m = (in.mouse - 0.5) * float2(aspect, 1.0);

    // Bands that drift down and lean toward the pointer.
    float pull = exp(-length(p - m) * 3.0) * 0.6;
    float y = p.y + 0.15 * sin(p.x * 2.5 + in.time * 0.4) + pull;
    float b = band(y * 14.0 - in.time * 0.8);
    float3 colour = mix(float3(0.06, 0.01, 0.12), float3(0.45, 0.2, 0.8), b * b);

    // A ring where the desktop was last clicked, fading over two seconds.
    float2 c = (in.click - 0.5) * float2(aspect, 1.0);
    float r = length(p - c) - in.clickAge * 0.5;
    colour += float3(0.7, 0.5, 1.0) * exp(-r * r * 400.0) * max(0.0, 1.0 - in.clickAge * 0.5);

    // Darker toward the edges.
    colour *= 1.0 - 0.5 * dot(uv - 0.5, uv - 0.5);
    return float4(colour, 1.0);
}
