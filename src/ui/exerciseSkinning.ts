import { Matrix4, Quaternion, Vector3, type MeshStandardMaterial, type SkinnedMesh } from 'three';

// The shared rig has rigid joints, an identity mesh transform and a uniform
// 2 m/SNORM decode in every inverse bind. Keep that scale out of the rotation.
export function preserveVolume(athlete: SkinnedMesh, skin: MeshStandardMaterial) {
  const { skeleton } = athlete;
  const palette = new Float32Array(skeleton.bones.length * 8);
  const matrix = new Matrix4();
  const half = new Vector3(0.5, 0.5, 0.5);
  const rotation = new Quaternion();
  const dual = new Quaternion();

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

  skin.onBeforeCompile = (shader) => {
    shader.uniforms.joints = { value: palette };
    shader.vertexShader = shader.vertexShader
      .replace('#include <skinning_pars_vertex>', `
        uniform vec4 joints[${skeleton.bones.length * 2}];
        vec3 rotateJoint(vec4 q, vec3 v) {
          return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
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
      // Translation is twice the vector part of d * conjugate(q).
      .replace('#include <skinning_vertex>', `
        transformed = rotateJoint(q, 2.0 * transformed)
          + 2.0 * (q.w * d.xyz - d.w * q.xyz + cross(q.xyz, d.xyz));
      `);
  };
}
