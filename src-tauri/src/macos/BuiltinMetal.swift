import Foundation
import simd

/// Render passes for the self-contained preview. The buffer layouts describe
/// the same uniforms as the optional converted shaders, in 16-byte slots.
enum BuiltinMetal {
    static let empty = MetalStage(size: 0, offsets: [:], textures: [:], controls: nil)
    static let stages: [String: MetalStage] = [
        "shadow.vert": MetalStage(size: 128, offsets: ["uModel": 0, "uProjection": 64],
                                  textures: [:], controls: nil),
        "shadow.frag": MetalStage(size: 0, offsets: [:], textures: ["tex": 0], controls: nil),
        "fxaa.frag": MetalStage(size: 0, offsets: [:], textures: ["colortex1": 0], controls: nil),
        "finalDisplay.frag": MetalStage(size: 96, offsets: [
            "previewCanvas": 0, "previewGrade": 16, "previewChannels": 32,
            "previewLevels": 48, "previewDepthModel": 64, "previewMist": 80
        ], textures: ["colortex1": 0, "tone": 1, "previewDepth": 2], controls: nil)
    ]

    static func functions(_ pass: String) -> (vertex: String, fragment: String) {
        switch pass {
        case "shadow": return ("shadowVertex", "shadowFragment")
        case "terrainStyle": return ("packVertex", "packFragment")
        case "packFinish": return ("screenVertex", "packFinish")
        case "fxaa": return ("screenVertex", "smoothFragment")
        case "finalDisplay": return ("displayVertex", "displayFragment")
        default: preconditionFailure("Unknown editor pass")
        }
    }

    // Use only the editor's own Metal source. No shader code from imported
    // archives is passed to the compiler.
    static let source = MetalStyleShader.shader + """

struct ShadowInput { float4x4 view, projection; };
struct ScreenPoint {
    float4 position [[position]];
    float2 uv [[user(locn0)]];
};

vertex ScreenPoint shadowVertex(PackVertex v [[stage_in]], constant ShadowInput &u [[buffer(0)]]) {
    float4 p = u.projection * (u.view * float4(v.position.xyz + v.cell.xyz, 1.0f));
    // Match the shadow lookup coordinates in packVertex.
    return { float4(p.x, -p.y, p.z * 0.1f + 0.5f, 1.0f), v.uv.xy };
}

fragment float4 shadowFragment(ScreenPoint p [[stage_in]], texture2d<float> atlas [[texture(0)]],
                               sampler pixel [[sampler(0)]]) {
    if (atlas.sample(pixel, p.uv).a < 0.1f) discard_fragment();
    return float4(1);
}

struct ScreenInput { float4 pos [[attribute(0)]]; float4 uv [[attribute(2)]]; };
vertex ScreenPoint screenVertex(ScreenInput v [[stage_in]]) {
    return { float4(v.pos.x, -v.pos.y, 0, 1), v.uv.xy };
}

vertex ScreenPoint displayVertex(ScreenInput v [[stage_in]]) {
    return { v.pos, v.uv.xy };
}

inline float brightness(float3 c) { return dot(c, float3(.2126, .7152, .0722)); }

// Estimate the local edge tangent from the luminance gradient and limit
// filtering to high-contrast pixels. Silhouettes use depth coverage below.
fragment float4 smoothFragment(ScreenPoint p [[stage_in]], texture2d<float> image [[texture(0)]],
                               sampler linearFilter [[sampler(0)]]) {
    float2 pixel = 1.0f / float2(image.get_width(), image.get_height());
    float2 x = float2(pixel.x, 0), y = float2(0, pixel.y);
    float3 center = image.sample(linearFilter, p.uv).rgb;
    float mid = brightness(center);
    float left = brightness(image.sample(linearFilter, p.uv - x).rgb);
    float right = brightness(image.sample(linearFilter, p.uv + x).rgb);
    float top = brightness(image.sample(linearFilter, p.uv - y).rgb);
    float bottom = brightness(image.sample(linearFilter, p.uv + y).rgb);
    float low = min(mid, min(min(left, right), min(top, bottom)));
    float high = max(mid, max(max(left, right), max(top, bottom)));
    if (high - low < max(.035f, .14f * high)) return float4(center, 1);
    float2 along = float2(bottom - top, left - right);
    float2 step = pixel * along / max(.05f, max(abs(along.x), abs(along.y)));
    float3 inner = (image.sample(linearFilter, p.uv - 0.5f * step, level(0)).rgb
                  + image.sample(linearFilter, p.uv + 0.5f * step, level(0)).rgb) * .5f;
    float3 outer = (image.sample(linearFilter, p.uv - 1.5f * step, level(0)).rgb
                  + image.sample(linearFilter, p.uv + 1.5f * step, level(0)).rgb) * .5f;
    float3 smooth = mix(inner, outer, .35f);
    if (brightness(smooth) < low || brightness(smooth) > high) smooth = inner;
    return float4(mix(center, smooth, .72f), 1);
}

struct DisplayInput {
    float4 canvas, grade, channels, levels, depthModel, mist;
};

fragment float4 displayFragment(ScreenPoint p [[stage_in]], constant DisplayInput &u [[buffer(0)]],
                                texture2d<float> image [[texture(0)]], sampler linearFilter [[sampler(0)]],
                                texture2d<float> tone [[texture(1)]],
                                depth2d<float> scene [[texture(2)]], sampler point [[sampler(2)]]) {
    float2 pixel = 1.0f / float2(scene.get_width(), scene.get_height());
    float2 uv = (floor(p.uv / pixel) + .5f) * pixel;
    float2 x = float2(pixel.x, 0), y = float2(0, pixel.y);
    float depth = scene.sample(point, uv, level(0));
    float bg = step(1.0f, depth);
    float4 depths = float4(scene.sample(point, uv-x, level(0)), scene.sample(point, uv+x, level(0)),
                           scene.sample(point, uv-y, level(0)), scene.sample(point, uv+y, level(0)));
    float4 edges = abs(step(float4(1), depths) - bg);
    float coverage = 1.0f;
    float3 c = image.sample(linearFilter, p.uv).rgb;
    // Reconstruct subpixel coverage at the final composite so that transparent
    // sky, solid backgrounds and the histogram share the same silhouette.
    if (any(edges > 0.0f)) {
        float4 diagonals = step(float4(1), float4(
            scene.sample(point, uv-x-y, level(0)), scene.sample(point, uv+x-y, level(0)),
            scene.sample(point, uv-x+y, level(0)), scene.sample(point, uv+x+y, level(0))));
        float contacts = dot(edges, float4(1));
        float corners = dot(abs(diagonals-bg), float4(1));
        float transfer = .018f;
        if (contacts == 1 && corners == 2) {
            float2 normal = x*(edges.y-edges.x) + y*(edges.w-edges.z);
            float2 along = normal.yx;
            float inside = 5, outside = 5;
            for (int i=4; i>=2; --i) {
                float2 d = along * float(i);
                float4 line = step(float4(1), float4(
                    scene.sample(point, uv+d, level(0)), scene.sample(point, uv-d, level(0)),
                    scene.sample(point, uv+normal+d, level(0)), scene.sample(point, uv+normal-d, level(0))));
                if (any(line.xy != bg)) inside = float(i);
                if (any(line.zw == bg)) outside = float(i);
            }
            transfer = max(transfer, .5f*(outside-inside)/(outside+inside-1));
        } else if (contacts == 2) {
            transfer = corners == 1 ? .17f : (corners == 2 ? .31f : .19f);
        } else if (contacts > 2) {
            transfer = .36f;
        }
        if (bg > 0) {
            coverage = transfer;
            depth = min(min(depths.x,depths.y), min(depths.z,depths.w));
            c = (tone.sample(point,uv-x,level(0)).rgb * edges.x + tone.sample(point,uv+x,level(0)).rgb * edges.y
               + tone.sample(point,uv-y,level(0)).rgb * edges.z + tone.sample(point,uv+y,level(0)).rgb * edges.w) / contacts;
        } else {
            coverage = 1.0f - transfer;
            c = tone.sample(point,uv,level(0)).rgb;
        }
    } else if (bg > 0) {
        return u.canvas.a < 0 ? float4(0) : float4(u.canvas.rgb, 1);
    }
    if (u.mist.a > 0) {
        float4 m = u.depthModel;
        float z = 2 * depth - 1;
        float distance = abs(m.y - z*m.w) / max(1e-7f, abs(z*m.z - m.x));
        c = mix(c, u.mist.rgb, min(1 - exp(-distance * u.mist.a), .64f));
    }
    c *= 1.0f + float3(.15f, .012f, -.17f) * u.grade.z;
    c = (c - .5f) * u.grade.x + .5f;
    c = mix(float3(brightness(c)), c, u.grade.y) * u.channels.rgb;
    if (any(u.levels.xyz != float3(0, 1, 1))) {
        float3 input = (c - u.levels.x) / max(.001f, u.levels.y - u.levels.x);
        c = pow(saturate(input), float3(u.levels.z));
    }
    c = saturate(c);
    return u.canvas.a < 0 ? float4(c * coverage, coverage)
                          : float4(mix(u.canvas.rgb, c, coverage), 1);
}
"""
}
