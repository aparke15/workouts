import { CylinderGeometry, Mesh, MeshStandardMaterial, type Object3D, Vector3 } from 'three';

// The rigid v2 hardware carries the sockets. Only the exposed length of line
// between them changes. No joint, hand or attachment is repositioned here.
export function cableLines(model: Object3D) {
  const outlet = model.getObjectByName('cable-pulley');
  if (!outlet) return;
  const bar = model.getObjectByName('cable-bar');
  const grips = model.getObjectsByProperty('name', 'rope-grip');
  if (!bar && grips.length !== 2) throw new Error('Missing cable handle');

  const geometry = new CylinderGeometry(1, 1, 1, 8);
  const steel = new MeshStandardMaterial({ color: 0x9399a0, metalness: 0.3 });
  const rope = new MeshStandardMaterial({ color: 0x535862 });
  const up = new Vector3(0, 1, 0);
  const delta = new Vector3();
  const lines: Mesh[] = [];
  function segment(radius: number, material = steel) {
    const line = new Mesh(geometry, material);
    lines.push(line);
    model.add(line);
    return (a: Vector3, b: Vector3) => {
      delta.subVectors(b, a);
      line.position.lerpVectors(a, b, 0.5);
      line.scale.set(radius, delta.length(), radius);
      line.quaternion.setFromUnitVectors(up, delta.normalize());
    };
  }
  const wire = segment(0.006);
  const branches = grips.map(() => segment(0.014, rope));
  const clip = bar ? undefined : segment(0.023);
  const anchor = new Vector3(), socket = new Vector3(), collar = new Vector3();
  const left = new Vector3(), right = new Vector3();

  return {
    lines,
    update() {
      // The viewer keeps the model at identity. Read the posed sockets after
      // interpolation, including between the 20 Hz samples.
      outlet.getWorldPosition(anchor);
      if (bar) {
        bar.getWorldPosition(socket);
      } else {
        grips[0]!.getWorldPosition(left);
        grips[1]!.getWorldPosition(right);
        socket.lerpVectors(left, right, 0.5);
        // Two equal 38 cm strands. The symmetric grips split perpendicular
        // to the pull, so the junction slides along the perpendicular bisector.
        const reach = Math.sqrt(Math.max(0, 0.38 ** 2 - left.distanceToSquared(right) / 4));
        delta.subVectors(anchor, socket).normalize();
        socket.addScaledVector(delta, reach);
        collar.copy(socket).addScaledVector(delta, 0.044);
        clip!(socket, collar);
        branches[0]!(socket, left);
        branches[1]!(socket, right);
      }
      wire(anchor, socket);
    },
    dispose() {
      geometry.dispose();
      steel.dispose();
      rope.dispose();
    },
  };
}
