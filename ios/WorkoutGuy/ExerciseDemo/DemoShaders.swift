// Compiled locally on first play. The packaged source has no substitutions.
// Match exerciseSkinning.ts's two-weight, volume-preserving skinning and the
// shading that keeps the drawing clear of the figure's edge.
enum DemoShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { short4 pos; char4 normal; short2 uv; uchar4 channels; uchar4 weights; };
    struct Camera { float4x4 view; float4 eye; };
    struct Item { float4x4 model; float4 style; float4 detail; };
    struct Solid { float4 pos; float4 normal; };
    struct Paint { float4 base, rim, accent; };
    struct Varying {
        float4 position [[position]];
        float3 normal;
        float2 uv;
        float3 color;
        float mode;
        float shine;
        float workingX;
    };
    float3 rotateJoint(float4 q, float3 v) {
        return v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
    }
    // Translation is twice the vector part of d * conjugate(q).
    float3 jointPoint(float4 q, float4 d, float3 v) {
        return rotateJoint(q, v) + 2 * (q.w*d.xyz - d.w*q.xyz + cross(q.xyz, d.xyz));
    }
    // Divide by the squared scale so stretched shapes keep their true normals.
    Varying place(constant Camera &camera, constant Item &item, float3 p, float3 n) {
        float3x3 m(item.model[0].xyz,item.model[1].xyz,item.model[2].xyz);
        float3 normal = m * (n / max(float3(dot(m[0],m[0]),dot(m[1],m[1]),dot(m[2],m[2])), 1.e-12f));
        return {camera.view * item.model * float4(p,1), normalize(normal), float2(0), item.style.rgb, item.style.w, item.detail.x, 0};
    }
    vertex Varying demoSolid(uint id [[vertex_id]], device const Solid *vertices [[buffer(0)]],
                             constant Camera &camera [[buffer(1)]], constant Item &item [[buffer(2)]]) {
        return place(camera, item, vertices[id].pos.xyz, vertices[id].normal.xyz);
    }
    vertex Varying demoVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                              constant Camera &camera [[buffer(1)]], constant Item &item [[buffer(2)]],
                              constant float4 *bones [[buffer(3)]]) {
        float mode = item.style.w;
        float3 p, n, color = item.style.rgb;
        float2 uv = 0;
        float workingX = 0;
        if (mode < 2) {
            Vertex v = vertices[id];
            p = float3(v.pos.xyz) / 32767.0;
            n = float3(v.normal.xyz) / 127.0;
            if (mode == 0) {
                int a = 2 * v.channels.x, b = 2 * v.channels.y;
                float4 q = bones[a], d = bones[a+1];
                if (v.weights.y) {
                    float w = dot(q, bones[b]) < 0 ? -float(v.weights.y) : float(v.weights.y);
                    q = q * float(v.weights.x) + bones[b] * w;
                    d = d * float(v.weights.x) + bones[b+1] * w;
                    float inv = rsqrt(max(dot(q,q), 1.e-8f));
                    q *= inv;
                    d *= inv;
                }
                // Use the rest side even when a hand moves across the midline.
                workingX = item.detail.x * p.x;
                float3 rest = 2 * p;
                p = jointPoint(q, d, rest);
                if (v.weights.y) {
                    // At a deep bend a blended rotation can push skin far past
                    // the joint. Hold it near the straight blend, within 60 mm.
                    float3 chord = mix(jointPoint(bones[a], bones[a+1], rest), jointPoint(bones[b], bones[b+1], rest),
                                       float(v.weights.y) / 255.0);
                    float3 excess = p - chord;
                    p = chord + excess * rsqrt(1 + dot(excess, excess) / (0.06f * 0.06f));
                }
                n = rotateJoint(q,n);
                uv = float2(v.uv) / 32767.0 + float2(0.5,0);
            } else {
                color *= float3(v.channels.rgb) / 255.0;
            }
        } else if (mode == 2) {
            float angle = float(id / 2) * M_PI_F / 4;
            n = float3(cos(angle),0,sin(angle));
            p = float3(n.x, float(id % 2) - 0.5, n.z);
        } else {
            uv = float2(id & 1, id >> 1) * 2 - 1;
            p = float3(uv.x,0,uv.y);
            n = float3(0,1,0);
        }
        Varying out = place(camera, item, p, n);
        out.uv = uv;
        out.color = color;
        out.workingX = workingX;
        return out;
    }
    float3 encoded(float3 c) { return select(1.055f * pow(c, 1 / 2.4f) - 0.055f, 12.92f * c, c <= 0.0031308f); }
    float3 decoded(float3 c) { return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f); }
    fragment float4 demoCoverage() { return float4(1); }
    fragment float4 demoPixel(Varying in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                               texture2d<float> coverage [[texture(1)]], constant Camera &camera [[buffer(1)]],
                               constant Paint &paint [[buffer(2)]]) {
        if (in.mode == 3) {
            float distance = length(in.uv);
            if (distance >= 1) discard_fragment();
            // The web's gradient stops. Its canvas multiplies the encoded color
            // by alpha. Do the same, then decode for the sRGB target.
            float alpha = distance < 0.5 ? mix(0.753f, 0.439f, 2 * distance) : 0.878f * (1 - distance);
            return float4(decoded(encoded(in.color) * alpha), alpha);
        }
        constexpr sampler sampler2d(s_address::repeat, t_address::clamp_to_edge, filter::linear);
        float3 color = in.color;
        float3 n = normalize(in.normal);
        float facing = saturate(dot(n, camera.eye.xyz));
        if (in.mode == 0) {
            // Both limbs share the drawing. Its alpha marks muscles that take
            // the accent only on the side doing the work.
            float4 drawing = atlas.sample(sampler2d, in.uv);
            if (in.workingX > 0) drawing.rgb = mix(drawing.rgb, paint.accent.rgb, 1 - drawing.a);
            // Let the skin turn away under the drawing at grazing angles, with
            // a plain pixel before the background even at sharp folds.
            float inset = min(0.22f, 0.6f * fwidth(facing));
            uint2 p = uint2(in.position.xy), last = uint2(coverage.get_width(), coverage.get_height()) - 1;
            float inside = coverage.read(uint2(max(p.x, 1u) - 1, p.y)).r * coverage.read(uint2(min(p.x + 1, last.x), p.y)).r
                         * coverage.read(uint2(p.x, max(p.y, 1u) - 1)).r * coverage.read(uint2(p.x, min(p.y + 1, last.y))).r;
            color *= mix(paint.base.rgb, drawing.rgb, inside * smoothstep(0.12f, 0.38f, facing - inset));
        }
        float3 key = normalize(float3(3,5,4)), rim = normalize(float3(-3,3,-4));
        float3 hemi = mix(float3(.723,.753,.855), float3(1), n.y*.5 + .5);
        float3 diffuse = (1.65 * hemi + 2.1 * saturate(dot(n,key)) + 1.7 * saturate(dot(n,rim))) / M_PI_F;
        float spec = pow(saturate(dot(n,normalize(key + camera.eye.xyz))), 32.0f);
        float3 result = color * diffuse + spec * (in.mode == 0 ? .015 : in.shine);
        if (in.mode == 0) result = mix(result, paint.rim.rgb, 0.24 * pow(1 - facing, 3.0f));
        return float4(result,1);
    }
    """
}
