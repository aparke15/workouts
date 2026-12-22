import {
  Color, Matrix4, MeshBasicMaterial, NearestFilter, Quaternion, RedFormat, Vector2, Vector3, WebGLRenderTarget,
  type Camera, type MeshStandardMaterial, type SkinnedMesh, type WebGLRenderer,
} from 'three';

// The shared rig has rigid joints, an identity mesh transform and a uniform
// 2 m/SNORM decode in every inverse bind. Keep that scale out of the rotation.
export function preserveVolume(athlete: SkinnedMesh, skin: MeshStandardMaterial, workingSide?: -1 | 1) {
  const { skeleton } = athlete;
  const palette = new Float32Array(skeleton.bones.length * 8);
  const matrix = new Matrix4();
  const half = new Vector3(0.5, 0.5, 0.5);
  const rotation = new Quaternion();
  const dual = new Quaternion();
  const base = new Color(), rim = new Color(), accent = new Color();
  const size = new Vector2();
  // A single byte per pixel, no depth or multisampling. At a tightly bent
  // elbow even a front-facing triangle can end right on the silhouette.
  const coverage = new WebGLRenderTarget(1, 1, {
    format: RedFormat, depthBuffer: false, minFilter: NearestFilter, magFilter: NearestFilter,
  });
  const solid = new MeshBasicMaterial({ depthTest: false, depthWrite: false });

  // Three updates boneMatrices before onBeforeRender. Convert once per joint,
  // including the inverse bind translation.
  athlete.onBeforeRender = () => {
    for (let i = 0; i < skeleton.bones.length; i++) {
      matrix.fromArray(skeleton.boneMatrices!, i * 16).scale(half);
      const m = matrix.elements;
      rotation.setFromRotationMatrix(matrix).normalize().toArray(palette, i * 8);
      dual.set(m[12] / 2, m[13] / 2, m[14] / 2, 0).multiply(rotation).toArray(palette, i * 8 + 4);
    }
  };

  solid.onBeforeCompile = (shader) => {
    deform(shader);
    shader.fragmentShader = 'void main() { gl_FragColor = vec4(1.0); }';
  };
  skin.onBeforeCompile = (shader) => {
    deform(shader);
    shader.uniforms.coverage = { value: coverage.texture };
    shader.uniforms.skinBase = { value: base };
    shader.uniforms.skinRim = { value: rim };
    shader.uniforms.skinAccent = { value: accent };
    // The orthographic camera looks along -Z. At grazing angles, let the
    // surface turn away under the drawing instead of outlining the silhouette
    // twice. Keep the rim neutral even when a working muscle wraps the limb.
    shader.fragmentShader = `
      uniform vec3 skinBase, skinRim, skinAccent;
      uniform sampler2D coverage;
      varying float workingX;
    ` + shader.fragmentShader
      .replace('#include <normal_fragment_maps>', `
        #include <normal_fragment_maps>
        if (workingX > 0.0) {
          float mask = clamp(2.0 * (1.0 - diffuseColor.a), 0.0, 1.0);
          diffuseColor.rgb = mix(diffuseColor.rgb, diffuse * skinAccent, mask);
        }
        diffuseColor.a = 1.0;
        float facing = clamp(normal.z, 0.0, 1.0);
        // Tight curves need an extra half pixel of clearance at phone sizes.
        float inset = min(0.22, 0.6 * fwidth(facing));
        // Keep a neutral pixel between the ink and the background, even
        // at sharp folds where the smooth normal misses the visible edge.
        ivec2 p = ivec2(gl_FragCoord.xy);
        float inside = texelFetchOffset(coverage, p, 0, ivec2(-1, 0)).r
                     * texelFetchOffset(coverage, p, 0, ivec2(1, 0)).r
                     * texelFetchOffset(coverage, p, 0, ivec2(0, -1)).r
                     * texelFetchOffset(coverage, p, 0, ivec2(0, 1)).r;
        diffuseColor.rgb = mix(diffuse * skinBase, diffuseColor.rgb, inside * smoothstep(0.12, 0.38, facing - inset));
      `)
      .replace('#include <opaque_fragment>', `
        outgoingLight = mix(outgoingLight, skinRim, 0.24 * pow(1.0 - facing, 3.0));
        #include <opaque_fragment>
      `);
  };

  function deform(shader: Parameters<typeof skin.onBeforeCompile>[0]) {
    shader.uniforms.joints = { value: palette };
    shader.uniforms.workingSide = { value: workingSide ?? 0 };
    shader.vertexShader = shader.vertexShader
      .replace('#include <skinning_pars_vertex>', `
        uniform vec4 joints[${skeleton.bones.length * 2}];
        uniform float workingSide;
        varying float workingX;
        vec3 rotateJoint(vec4 q, vec3 v) {
          return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
        }
        // Translation is twice the vector part of d * conjugate(q).
        vec3 jointPoint(vec4 q, vec4 d, vec3 v) {
          return rotateJoint(q, v) + 2.0 * (q.w * d.xyz - d.w * q.xyz + cross(q.xyz, d.xyz));
        }
      `)
      // The exporter packs at most two influences, strongest first. Align
      // both halves to the same hemisphere before blending.
      .replace('#include <skinbase_vertex>', `
        int a = 2 * int(skinIndex.x);
        vec4 q = joints[a];
        vec4 d = joints[a + 1];
        if (skinWeight.y > 0.0) {
          int b = 2 * int(skinIndex.y);
          float w = dot(q, joints[b]) < 0.0 ? -skinWeight.y : skinWeight.y;
          q = q * skinWeight.x + joints[b] * w;
          d = d * skinWeight.x + joints[b + 1] * w;
          float inv = inversesqrt(max(dot(q, q), 1e-8));
          q *= inv;
          d *= inv;
        }
      `)
      .replace('#include <skinnormal_vertex>', 'objectNormal = rotateJoint(q, objectNormal);')
      // At a deep bend, the arc traced by a blended rotation can push skin
      // far beyond the joint. Smoothly limit its distance from the straight
      // blend to one limb radius, leaving rigid vertices unchanged.
      .replace('#include <skinning_vertex>', `
        // Use the rest side even when a hand moves across the midline.
        workingX = workingSide * position.x;
        vec3 p = 2.0 * transformed;
        transformed = jointPoint(q, d, p);
        if (skinWeight.y > 0.0) {
          int b = 2 * int(skinIndex.y);
          vec3 chord = mix(jointPoint(joints[a], joints[a + 1], p),
                           jointPoint(joints[b], joints[b + 1], p), skinWeight.y);
          vec3 excess = transformed - chord;
          transformed = chord + excess * inversesqrt(1.0 + dot(excess, excess) / (0.06 * 0.06));
        }
      `);
  }

  return {
    base, rim, accent,
    silhouette(renderer: WebGLRenderer, camera: Camera) {
      renderer.getDrawingBufferSize(size);
      coverage.setSize(Math.max(1, size.x), Math.max(1, size.y));
      // The bones are siblings of the mesh. Update them before drawing
      // just the skin against the viewer's transparent black clear colour.
      athlete.parent!.updateMatrixWorld();
      const target = renderer.getRenderTarget();
      try {
        athlete.material = solid;
        renderer.setRenderTarget(coverage);
        renderer.render(athlete, camera);
      } finally {
        renderer.setRenderTarget(target);
        athlete.material = skin;
      }
    },
    dispose() {
      solid.dispose();
      coverage.dispose();
    },
  };
}
