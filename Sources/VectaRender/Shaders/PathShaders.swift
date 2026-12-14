// Metal shading language sources for the vector pipeline: stencil fans, cover quads with paint, blend modes,
// images and layer compositing. Compiled once per process by `MetalContext`; `swift build` does not compile
// them, so `swift test --filter VectaRenderTests` builds every pipeline.

extension ShaderSource {
    static let common = """
    #include <metal_stdlib>
    using namespace metal;

    constant uint kStartMask = 0x0FFFFFFFu;
    constant uint kNoTriangle = 0x80000000u;
    constant uint kSegmentNone = 0x40000000u;
    constant uint kSegmentClose = 0x20000000u;

    // One flattened contour point, relative to its chunk's origin. `info` holds the index of the contour's
    // first point and flags that say which fan triangle or hairline segment starts here.
    struct PathPoint { packed_float2 pos; uint info; };

    struct DrawUniforms {
        float4 color;
        float2 m0; float2 m1; float2 m2;     // local -> device pixels: m0 * x + m1 * y + m2
        float2 ndcScale; float2 ndcOffset;   // device pixels -> clip space
        float2 extra;
        float width; float opacity;
        uint blendMode; uint flags;
    };

    // One painted item of a chunk: its cover rectangle and its paint.
    struct CoverItem {
        float4 bounds;    // min.xy, max.xy in chunk-local units
        float4 color;     // premultiplied solid colour; gradients use .a as their opacity
        float4 gradient;  // start.xy, end.xy in chunk-local units
        float4 params;    // kind (0 solid, 1 linear, 2 radial) + 4 for press colours, aspect ratio, ramp row, blend mode
    };

    static inline float2 toDevice(constant DrawUniforms& u, float2 p) { return u.m0 * p.x + u.m1 * p.y + u.m2; }
    static inline float4 toClip(constant DrawUniforms& u, float2 d) { return float4(d * u.ndcScale + u.ndcOffset, 0.0, 1.0); }

    struct PositionOut { float4 position [[position]]; };
    struct RectOut { float4 position [[position]]; float2 uv; };

    // MARK: Blend modes (PDF / CoreGraphics formulas on straight colours, composited premultiplied)

    static inline float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    static inline float3 clipColor(float3 c) {
        float l = lum(c);
        float n = min(c.r, min(c.g, c.b));
        float x = max(c.r, max(c.g, c.b));
        if (n < 0.0) c = l + (c - l) * l / max(l - n, 1e-6);
        if (x > 1.0) c = l + (c - l) * (1.0 - l) / max(x - l, 1e-6);
        return c;
    }
    static inline float3 setLum(float3 c, float l) { return clipColor(c + (l - lum(c))); }
    static inline float sat(float3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
    static inline float3 setSat(float3 c, float s) {
        float mx = max(c.r, max(c.g, c.b));
        float mn = min(c.r, min(c.g, c.b));
        return mx > mn ? (c - mn) * s / (mx - mn) : float3(0.0);
    }
    static inline float3 screen3(float3 b, float3 s) { return b + s - b * s; }
    static inline float3 hardLight3(float3 b, float3 s) {
        return select(screen3(b, 2.0 * s - 1.0), b * 2.0 * s, s <= 0.5);
    }
    // CoreGraphics leaves dodge and burn unclamped (the composite is clamped instead) and uses the Pegtop
    // soft-light curve; matching it keeps the canvas identical to QuartzRenderer and PDF export.
    static inline float dodge1(float b, float s) { return b <= 0.0 ? 0.0 : (s >= 1.0 ? 1e4 : b / (1.0 - s)); }
    static inline float burn1(float b, float s) { return b >= 1.0 ? 1.0 : (s <= 0.0 ? -1e4 : 1.0 - (1.0 - b) / s); }
    static inline float soft1(float b, float s) { return (1.0 - 2.0 * s) * b * b + 2.0 * s * b; }

    static float3 blendColors(uint mode, float3 b, float3 s) {
        switch (mode) {
        case 1: return min(b, s);
        case 2: return b * s;
        case 3: return float3(burn1(b.r, s.r), burn1(b.g, s.g), burn1(b.b, s.b));
        case 4: return max(b, s);
        case 5: return screen3(b, s);
        case 6: return float3(dodge1(b.r, s.r), dodge1(b.g, s.g), dodge1(b.b, s.b));
        case 7: return hardLight3(s, b);
        case 8: return float3(soft1(b.r, s.r), soft1(b.g, s.g), soft1(b.b, s.b));
        case 9: return hardLight3(b, s);
        case 10: return abs(b - s);
        case 11: return b + s - 2.0 * b * s;
        case 12: return setLum(setSat(s, sat(b)), lum(b));
        case 13: return setLum(setSat(b, sat(s)), lum(b));
        case 14: return setLum(s, lum(b));
        case 15: return setLum(b, lum(s));
        default: return s;
        }
    }

    // Composites premultiplied `src` over premultiplied `dst` with a blend mode.
    static float4 blendComposite(float4 src, float4 dst, uint mode) {
        if (mode == 0u) return src + dst * (1.0 - src.a);
        float as = src.a, ab = dst.a;
        if (as <= 0.0) return dst;
        float3 cs = src.rgb / as;
        float3 cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 mixed = blendColors(mode, cb, cs);
        float3 rgb = (1.0 - ab) * src.rgb + (1.0 - as) * dst.rgb + as * ab * mixed;
        float a = as + ab - as * ab;
        return float4(clamp(rgb, 0.0, a), a);
    }

    """

    static let paths = """
    // MARK: Stencil fans

    // Draws 3 vertices per contour point: point k (not the first or last of its contour) makes the fan
    // triangle (first, k, k + 1). The stencil state counts windings; the cover pass then paints.
    vertex PositionOut fan_vertex(uint vid [[vertex_id]],
                                  const device PathPoint* points [[buffer(0)]],
                                  constant DrawUniforms& u [[buffer(1)]]) {
        uint k = vid / 3u;
        uint corner = vid - k * 3u;
        uint info = points[k].info;
        PositionOut out;
        if ((info & kNoTriangle) != 0u) { out.position = float4(0.0, 0.0, 2.0, 1.0); return out; }
        uint index = corner == 0u ? (info & kStartMask) : k + corner - 1u;
        out.position = toClip(u, toDevice(u, float2(points[index].pos)));
        return out;
    }

    fragment float4 stencil_fragment() { return float4(0.0); }

    // MARK: Cover quads and paint

    struct CoverOut {
        float4 position [[position]];
        float2 local;
        uint item [[flat]];
    };

    vertex CoverOut cover_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device CoverItem* items [[buffer(0)]],
                                 constant DrawUniforms& u [[buffer(1)]]) {
        float4 b = items[iid].bounds;
        float2 corner = float2(float(vid & 1u), float(vid >> 1u));
        float2 p = mix(b.xy, b.zw, corner);
        CoverOut out;
        out.position = toClip(u, toDevice(u, p));
        out.local = p;
        out.item = iid;
        return out;
    }

    static float4 paintAt(const device CoverItem& item, float2 p, texture2d<float> ramp, float4 paint, float row) {
        uint kind = uint(item.params.x) & 3u;
        if (kind == 0u) return paint;
        float2 a = item.gradient.xy;
        float2 d = item.gradient.zw - a;
        float t;
        if (kind == 1u) {
            float l2 = dot(d, d);
            t = l2 > 0.0 ? dot(p - a, d) / l2 : 0.0;
        } else {
            float r = length(d);
            float angle = atan2(d.y, d.x);
            float c = cos(angle), s = sin(angle);
            float2 q = p - a;
            float2 g = float2(c * q.x + s * q.y, (-s * q.x + c * q.y) / max(item.params.y, 1e-4));
            t = r > 0.0 ? length(g) / r : 0.0;
        }
        // Texel i holds the colour at t = i / (width - 1): map t to texel centres.
        constexpr sampler rampSampler(filter::linear, address::clamp_to_edge, coord::normalized);
        float w = float(ramp.get_width());
        float h = float(ramp.get_height());
        float4 color = ramp.sample(rampSampler, float2((saturate(t) * (w - 1.0) + 0.5) / w, (row + 0.5) / h)) * paint.a;
        return color;
    }

    fragment float4 cover_fragment(CoverOut in [[stage_in]],
                                   const device CoverItem* items [[buffer(0)]],
                                   texture2d<float> ramp [[texture(0)]]) {
        const device CoverItem& item = items[in.item];
        return paintAt(item, in.local, ramp, item.color, item.params.z);
    }

    fragment float4 cover_blend_fragment(CoverOut in [[stage_in]], float4 dst [[color(0)]],
                                         const device CoverItem* items [[buffer(0)]],
                                         texture2d<float> ramp [[texture(0)]]) {
        const device CoverItem& item = items[in.item];
        return blendComposite(paintAt(item, in.local, ramp, item.color, item.params.z), dst, uint(item.params.w));
    }

    fragment float4 proof_cover_fragment(CoverOut in [[stage_in]], const device CoverItem* items [[buffer(0)]],
                                         const device float4* paints [[buffer(1)]], texture2d<float> ramp [[texture(0)]]) {
        float4 paint = paints[in.item];
        return paintAt(items[in.item], in.local, ramp, paint, paint.x);
    }

    fragment float4 proof_blend_fragment(CoverOut in [[stage_in]], float4 dst [[color(0)]],
                                         const device CoverItem* items [[buffer(0)]], const device float4* paints [[buffer(1)]],
                                         texture2d<float> ramp [[texture(0)]]) {
        const device CoverItem& item = items[in.item];
        float4 paint = paints[in.item];
        return blendComposite(paintAt(item, in.local, ramp, paint, paint.x), dst, uint(item.params.w));
    }

    // MARK: Images

    vertex RectOut image_vertex(uint vid [[vertex_id]], constant DrawUniforms& u [[buffer(1)]]) {
        float2 corner = float2(float(vid & 1u), float(vid >> 1u));
        RectOut out;
        out.position = toClip(u, toDevice(u, corner * u.extra));
        out.uv = corner;
        return out;
    }

    fragment float4 image_fragment(RectOut in [[stage_in]], texture2d<float> image [[texture(0)]],
                                   constant DrawUniforms& u [[buffer(1)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
        float4 c = image.sample(s, in.uv);
        return c * u.opacity;
    }

    // MARK: Rectangles: layer composites, labels and texture copies

    // A rectangle: m2 is its top-left in device pixels, m0 and m1 its edges.
    vertex RectOut rect_vertex(uint vid [[vertex_id]], constant DrawUniforms& u [[buffer(1)]]) {
        float2 corner = float2(float(vid & 1u), float(vid >> 1u));
        RectOut out;
        out.position = toClip(u, toDevice(u, corner));
        out.uv = corner;
        return out;
    }

    static inline float4 layerTexel(texture2d<float> layer, float4 position, constant DrawUniforms& u) {
        int2 texel = int2(floor(position.xy - u.extra));
        texel = clamp(texel, int2(0), int2(layer.get_width() - 1, layer.get_height() - 1));
        return layer.read(uint2(texel)) * u.opacity;
    }

    fragment float4 composite_fragment(RectOut in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                       constant DrawUniforms& u [[buffer(1)]]) {
        return layerTexel(layer, in.position, u);
    }

    fragment float4 composite_blend_fragment(RectOut in [[stage_in]], float4 dst [[color(0)]],
                                             texture2d<float> layer [[texture(0)]],
                                             constant DrawUniforms& u [[buffer(1)]]) {
        return blendComposite(layerTexel(layer, in.position, u), dst, u.blendMode);
    }

    fragment float4 texture_fragment(RectOut in [[stage_in]], texture2d<float> image [[texture(0)]],
                                     constant DrawUniforms& u [[buffer(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        return image.sample(s, in.uv) * u.opacity;
    }

    vertex PositionOut fullscreen_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1u) & 2u), float(vid & 2u));
        PositionOut out;
        out.position = float4(p * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
        return out;
    }

    fragment float4 copy_fragment(PositionOut in [[stage_in]], texture2d<float> source [[texture(0)]]) {
        return source.read(uint2(in.position.xy));
    }

    """
}
