import {
  BoxGeometry, CatmullRomCurve3, CylinderGeometry, Group, Mesh, MeshStandardMaterial, Quaternion, SphereGeometry, TorusGeometry,
  Vector3, type BufferGeometry, type Object3D,
} from 'three';

// Hardware shared by many different stations. An endpoint may be fixed,
// attached to a joint (including between samples), or on its own short path.
// Only independent motion costs a channel, e.g. the moving end of a sled.
type Anchor = { point: number[]; joint?: string } | { path: number[][] };
const colors = {
  steel: 0x999fa9, frame: 0x646d79, chrome: 0xbac0c8, rubber: 0x494b54,
  pad: 0x414757, band: 0x55b8c4, rope: 0x8393a8, ball: 0x637f9a, guide: 0x454956,
};

export type Fixture = { finish: keyof typeof colors; a: Anchor } & (
  | { shape: 'tube'; radius: number; b: Anchor; via?: Anchor[] }
  | { shape: 'ball' | 'box' | 'ring' | 'dome'; size: number[]; rotation?: number[]; swivel?: number[][] }
);

const builders = {
  tube: () => new CylinderGeometry(1, 1, 1, 24),
  box: () => new BoxGeometry(),
  ball: () => new SphereGeometry(1, 32, 20),
  ring: () => new TorusGeometry(1, 0.13, 10, 32),
  dome: () => new SphereGeometry(1, 32, 12, 0, Math.PI * 2, 0, Math.PI / 2),
};

// Bend a single continuous mesh through a rope's sampled knots. Reuse the
// curve and both vertex buffers while playing, including at the loop seam.
function cord(geometry: CylinderGeometry, controls: Vector3[], radius: number) {
  const curve = new CatmullRomCurve3(controls);
  const { radialSegments: sides, heightSegments: rows } = geometry.parameters;
  const positions = geometry.getAttribute('position');
  const normals = geometry.getAttribute('normal');
  const previous = new Vector3(), turn = new Quaternion();
  const along = new Vector3(), right = new Vector3(), forward = new Vector3(), point = new Vector3();
  return () => {
    // Carry the cross-section around bends. Crossing every tangent with a
    // fixed axis pinches the band to a point where it crosses the back.
    // Reset for every pose so seeking and playing give the same surface.
    previous.set(0, -1, 0);
    right.set(1, 0, 0);
    for (let row = 0; row <= rows; row++) {
      curve.getPoint(row / rows, point);
      curve.getTangent(row / rows, along).negate();
      if (!along.lengthSq()) along.copy(previous);
      right.applyQuaternion(turn.setFromUnitVectors(previous, along));
      forward.crossVectors(right, along);
      previous.copy(along);
      for (let j = 0; j <= sides; j++) {
        const a = j * 2 * Math.PI / sides;
        const x = Math.sin(a), z = Math.cos(a);
        const nx = x * right.x + z * forward.x, ny = x * right.y + z * forward.y, nz = x * right.z + z * forward.z;
        const index = row * (sides + 1) + j;
        normals.setXYZ(index, nx, ny, nz);
        positions.setXYZ(index, point.x + radius * nx, point.y + radius * ny, point.z + radius * nz);
      }
    }
    positions.needsUpdate = normals.needsUpdate = true;
  };
}

export function fixturesFor(parts: Fixture[], joint: (name: string) => Object3D) {
  const group = new Group();
  const meshes = new Map<string, BufferGeometry>();
  const finishes = new Map<string, MeshStandardMaterial>();
  const up = new Vector3(0, 1, 0);
  const delta = new Vector3();
  const sample = new Vector3();

  function anchor(data: Anchor) {
    const position = new Vector3();
    if ('path' in data) {
      // Independent positions are quantized to millimetres.
      const path = data.path;
      return (i: number, next: number, t: number) => position.fromArray(path[i]!)
        .lerp(sample.fromArray(path[next]!), t).multiplyScalar(0.001);
    }
    const offset = new Vector3().fromArray(data.point);
    const parent = data.joint && joint(data.joint);
    return () => parent ? position.copy(offset).applyMatrix4(parent.matrixWorld) : offset;
  }

  const update = parts.map(part => {
    const { shape, finish } = part;
    let geometry = meshes.get(shape);
    if (!geometry) {
      geometry = builders[shape]();
      meshes.set(shape, geometry);
    }
    let material = finishes.get(finish);
    if (!material) {
      material = new MeshStandardMaterial({ color: colors[finish], roughness: 0.58,
        metalness: finish === 'chrome' || finish === 'steel' ? 0.26 : 0.05 });
      finishes.set(finish, material);
    }
    const from = anchor(part.a);
    if (part.shape === 'tube' && part.via) {
      const knots = [from, ...part.via.map(anchor), anchor(part.b)];
      const rope = new CylinderGeometry(1, 1, 1, 9, 4 * (knots.length - 1), true);
      meshes.set('cord' + meshes.size, rope);
      const mesh = new Mesh(rope, material);
      mesh.frustumCulled = false;
      group.add(mesh);
      const points = knots.map(() => new Vector3());
      const bend = cord(rope, points, part.radius);
      return (i: number, next: number, t: number) => {
        for (let k = 0; k < knots.length; k++) points[k]!.copy(knots[k]!(i, next, t));
        bend();
      };
    }
    const mesh = new Mesh(geometry, material);
    group.add(mesh);
    if (part.shape === 'tube') {
      const to = anchor(part.b);
      return (i: number, next: number, t: number) => {
        const a = from(i, next, t), b = to(i, next, t);
        delta.subVectors(b, a);
        mesh.position.lerpVectors(a, b, 0.5);
        mesh.scale.set(part.radius, delta.length(), part.radius);
        mesh.quaternion.setFromUnitVectors(up, delta.normalize());
      };
    }
    mesh.scale.fromArray(part.size);
    if (part.rotation) mesh.quaternion.fromArray(part.rotation).normalize();
    const turns = part.swivel?.map(q => new Quaternion().fromArray(q).normalize());
    return (i: number, next: number, t: number) => {
      mesh.position.copy(from(i, next, t));
      if (turns) mesh.quaternion.slerpQuaternions(turns[i]!, turns[next]!, t);
    };
  });

  return {
    group,
    pose(i: number, next: number, t: number) {
      for (const apply of update) apply(i, next, t);
    },
    dispose() {
      for (const mesh of meshes.values()) mesh.dispose();
      for (const material of finishes.values()) material.dispose();
    },
  };
}
