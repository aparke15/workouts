// Compiled locally on first play. The packaged source has no substitutions.
// Match exerciseSkinning.ts's two-weight, volume-preserving skinning.
enum DemoShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { short4 pos; char4 normal; short2 uv; uchar4 channels; uchar4 weights; };
    struct Camera { float4x4 view; float4 eye; };
    struct Item { float4x4 model; float4 style; };
    struct Varying {
        float4 position [[position]];
        float3 normal;
        float2 uv;
        float3 color;
        float mode;
    };
    float3 rotateJoint(float4 q, float3 v) {
        return v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
    }
    vertex Varying demoVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                              constant Camera &camera [[buffer(1)]], constant Item &item [[buffer(2)]],
                              constant float4 *bones [[buffer(3)]]) {
        float mode = item.style.w;
        float3 p, n, color = item.style.rgb;
        float2 uv = 0;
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
                p = rotateJoint(q, 2 * p) + 2 * (q.w*d.xyz - d.w*q.xyz + cross(q.xyz, d.xyz));
                n = rotateJoint(q,n);
                uv = float2(v.uv) / 32767.0 + float2(0.5,0);
            } else {
                color = float3(v.channels.rgb) / 255.0;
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
        float3x3 m(item.model[0].xyz,item.model[1].xyz,item.model[2].xyz);
        float3 normal = m * (n / max(float3(dot(m[0],m[0]),dot(m[1],m[1]),dot(m[2],m[2])), 1.e-12f));
        return {camera.view * item.model * float4(p,1), normalize(normal), uv, color, mode};
    }
    fragment float4 demoPixel(Varying in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                               constant Camera &camera [[buffer(1)]]) {
        if (in.mode == 3) {
            float distance = length(in.uv);
            if (distance >= 1) discard_fragment();
            return float4(in.color, 0.75 * (1 - distance));
        }
        constexpr sampler sampler2d(s_address::repeat, t_address::clamp_to_edge, filter::linear);
        float3 color = in.color;
        if (in.mode == 0) color *= atlas.sample(sampler2d, in.uv).rgb;
        float3 n = normalize(in.normal);
        float3 key = normalize(float3(3,5,4)), rim = normalize(float3(-3,3,-4));
        float3 hemi = mix(float3(.723,.753,.855), float3(1), n.y*.5 + .5);
        float3 diffuse = (1.65 * hemi + 2.1 * saturate(dot(n,key)) + 1.7 * saturate(dot(n,rim))) / M_PI_F;
        float spec = pow(saturate(dot(n,normalize(key + camera.eye.xyz))), 32.0f);
        return float4(color * diffuse + spec * (in.mode == 0 ? .015 : .22),1);
    }
    """
}
