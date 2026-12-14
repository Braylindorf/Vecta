// Metal shading language sources for canvas chrome (hairlines, handles) and effects (blur, shadows).

/// Shader sources kept as Swift strings. The files in this folder import nothing, so a bundle script can
/// compile them on their own to write `complete` out and precompile it (see `MetalContext`).
enum ShaderSource {
    /// Every function of the renderer, in dependency order: the source of the bundled metallib.
    static let complete = common + paths + chrome + effects

    /// The complete Metal source, for tools that compile it offline.
    static func completeSource() -> String { complete }

    static let chrome = """
    // MARK: Hairlines

    // One instance per contour point: the segment from it to the next point (or back to the contour start),
    // expanded into a quad `u.width` device pixels wide. Bit 0 of `u.flags` extends the ends by half a width.
    vertex PositionOut hairline_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                       const device PathPoint* points [[buffer(0)]],
                                       constant DrawUniforms& u [[buffer(1)]]) {
        uint info = points[iid].info;
        PositionOut out;
        if ((info & kSegmentNone) != 0u) { out.position = float4(0.0, 0.0, 2.0, 1.0); return out; }
        uint j = (info & kSegmentClose) != 0u ? (info & kStartMask) : iid + 1u;
        float2 a = toDevice(u, float2(points[iid].pos));
        float2 b = toDevice(u, float2(points[j].pos));
        float2 d = b - a;
        float len = length(d);
        float2 dir = len > 1e-5 ? d / len : float2(1.0, 0.0);
        float2 n = float2(-dir.y, dir.x);
        float hw = u.width * 0.5;
        float ext = (u.flags & 1u) != 0u ? hw : 0.0;
        float2 base = (vid & 1u) != 0u ? b + dir * ext : a - dir * ext;
        out.position = toClip(u, base + n * ((vid & 2u) != 0u ? hw : -hw));
        return out;
    }

    fragment float4 solid_fragment(constant DrawUniforms& u [[buffer(1)]]) { return u.color; }

    // MARK: Handles

    struct HandleInstance {
        float2 center;      // device pixels
        float radius;       // half size of the shape in device pixels
        uint shape;         // 0 square, 1 circle
        float4 fill;        // premultiplied
        float4 stroke;      // premultiplied; also the colour of the centre dot
        float strokeWidth;  // device pixels, centred on the shape's edge
        float dot;          // radius of a centre dot, 0 for none
        float2 pad;
    };

    struct HandleOut {
        float4 position [[position]];
        float2 offset;
        uint index [[flat]];
    };

    vertex HandleOut handle_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   const device HandleInstance* handles [[buffer(0)]],
                                   constant DrawUniforms& u [[buffer(1)]]) {
        HandleInstance h = handles[iid];
        float extent = h.radius + h.strokeWidth + 1.0;
        float2 corner = float2(float(vid & 1u), float(vid >> 1u)) * 2.0 - 1.0;
        HandleOut out;
        out.offset = corner * extent;
        out.position = toClip(u, h.center + out.offset);
        out.index = iid;
        return out;
    }

    fragment float4 handle_fragment(HandleOut in [[stage_in]], const device HandleInstance* handles [[buffer(0)]]) {
        HandleInstance h = handles[in.index];
        float2 q = in.offset;
        float d;
        if (h.shape == 0u) {
            float2 e = abs(q) - h.radius;
            d = length(max(e, 0.0)) + min(max(e.x, e.y), 0.0);
        } else {
            d = length(q) - h.radius;
        }
        float4 color = h.fill * saturate(0.5 - d);
        if (h.strokeWidth > 0.0) {
            float s = saturate(0.5 - (abs(d) - h.strokeWidth * 0.5));
            color = h.stroke * s + color * (1.0 - s * h.stroke.a);
        }
        if (h.dot > 0.0) {
            float c = saturate(0.5 - (length(q) - h.dot));
            color = h.stroke * c + color * (1.0 - c * h.stroke.a);
        }
        return color;
    }

    """

    static let effects = """
    // MARK: Effects

    // One pass of a separable Gaussian. `params` holds the radius in texels, 1 for horizontal, and the size
    // of the source's meaningful region; texels outside it read as transparent.
    kernel void blur_pass(texture2d<float, access::read> source [[texture(0)]],
                          texture2d<float, access::write> target [[texture(1)]],
                          constant float* weights [[buffer(0)]],
                          constant int4& params [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        int radius = params.x;
        int2 step = params.y != 0 ? int2(1, 0) : int2(0, 1);
        int2 size = min(params.zw, int2(source.get_width(), source.get_height()));
        float4 sum = float4(0.0);
        for (int i = -radius; i <= radius; ++i) {
            int2 q = int2(gid) + step * i;
            if (q.x >= 0 && q.y >= 0 && q.x < size.x && q.y < size.y) sum += source.read(uint2(q)) * weights[i + radius];
        }
        target.write(sum, gid);
    }

    // Averages `factor` x `factor` blocks: the prefilter for blurs run at reduced resolution.
    kernel void downsample_box(texture2d<float, access::read> source [[texture(0)]],
                               texture2d<float, access::write> target [[texture(1)]],
                               constant int4& params [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        int factor = params.x;
        int2 size = min(params.yz, int2(source.get_width(), source.get_height()));
        float4 sum = float4(0.0);
        for (int y = 0; y < factor; ++y) {
            for (int x = 0; x < factor; ++x) {
                int2 q = int2(gid) * factor + int2(x, y);
                if (q.x < size.x && q.y < size.y) sum += source.read(uint2(q));
            }
        }
        target.write(sum / float(factor * factor), gid);
    }

    struct EffectParams {
        float4 color;     // premultiplied effect colour
        float2 offset;    // device pixels
        float2 blurUV;    // content pixels -> normalized coordinates of the blurred texture
        uint kind;        // 0 shadow or glow, 1 inner shadow, 2 feather, 3 replace with the blurred image
        uint pad1; uint pad2; uint pad3;
    };

    // Combines a layer with its blurred copy into the effect's result.
    kernel void effect_compose(texture2d<float, access::read> content [[texture(0)]],
                               texture2d<float, access::sample> blurred [[texture(1)]],
                               texture2d<float, access::write> target [[texture(2)]],
                               constant EffectParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= target.get_width() || gid.y >= target.get_height()) return;
        constexpr sampler s(filter::linear, address::clamp_to_zero, coord::normalized);
        float2 at = float2(gid) + 0.5;
        float4 c = content.read(gid);
        float4 result;
        if (p.kind == 0u) {
            float a = blurred.sample(s, (at - p.offset) * p.blurUV).a;
            result = c + p.color * a * (1.0 - c.a);
        } else if (p.kind == 1u) {
            float a = 1.0 - blurred.sample(s, (at - p.offset) * p.blurUV).a;
            float4 shade = p.color * a * c.a;
            result = shade + c * (1.0 - shade.a);
        } else if (p.kind == 2u) {
            float a = blurred.sample(s, at * p.blurUV).a;
            result = c * saturate(2.0 * a - 1.0);
        } else {
            result = blurred.sample(s, at * p.blurUV);
        }
        target.write(result, gid);
    }

    """
}
