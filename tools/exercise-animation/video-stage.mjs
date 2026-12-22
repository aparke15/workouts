// Authoring only. Vite bundles this entry in memory, never into the application.
// Use the shipped rig, pose sampler, skin shader, cables and machinery on every frame.
import {
  DirectionalLight, HemisphereLight, Mesh, OrthographicCamera, PlaneGeometry, Scene,
  ShaderMaterial, Vector3, WebGLRenderer, WebGLRenderTarget,
} from 'three';
import { loadDemo } from '../../src/ui/exerciseViewer';

const scene = new Scene();
const key = new DirectionalLight(0xffffff, 1.75);
key.position.set(3, 5, 4);
const rim = new DirectionalLight(0xffffff, 1.2);
rim.position.set(-3, 3, -4);
scene.add(new HemisphereLight(0xffffff, 0xdde1ee, 1.6), key, rim);

const renderer = new WebGLRenderer({ alpha: true, antialias: true, preserveDrawingBuffer: true });
const output = document.createElement('canvas');
const ctx = output.getContext('2d');
const camera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 14);
let demo, inset;

// Top-down coverage of the lowest 18 cm gives moving feet and supports a
// soft contact shadow. The plane is excluded from camera fitting and insets.
const ground = new OrthographicCamera(-1, 1, 1, -1, 3.82, 4.03);
ground.up.set(0, 0, -1);
const shadow = new WebGLRenderTarget(256, 256);
const contact = new Mesh(new PlaneGeometry(2, 2), new ShaderMaterial({
  transparent: true, depthWrite: false, uniforms: { mask: { value: shadow.texture } },
  vertexShader: `
    varying vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.);
    }
  `,
  fragmentShader: `
    varying vec2 vUv;
    uniform sampler2D mask;
    void main() {
      float opacity = 0.;
      for (int y = -3; y <= 3; ++y) for (int x = -3; x <= 3; ++x) {
        vec2 delta = vec2(x, y);
        opacity += texture2D(mask, vUv + delta / 170.).a * exp(-dot(delta, delta) * .15);
      }
      gl_FragColor = vec4(0., 0., 0., opacity * .043);
    }
  `,
}));
contact.rotation.x = -Math.PI / 2;
scene.add(contact);

function aim(center, half, yaw, rise) {
  camera.position.set(4 * Math.sin(yaw), rise, 4 * Math.cos(yaw)).add(center);
  camera.lookAt(center);
  camera.zoom = 1 / half;
  camera.updateProjectionMatrix();
}

function draw(progress, inspect = false, shadows = false) {
  demo.pose(progress, inspect);
  demo.silhouette(renderer, camera);
  contact.visible = false;
  if (shadows) {
    renderer.setRenderTarget(shadow);
    renderer.render(scene, ground);
    renderer.setRenderTarget(null);
    contact.visible = true;
  }
  renderer.render(scene, camera);
}

function read(size) {
  const gl = renderer.getContext();
  const data = new Uint8Array(size * size * 4);
  gl.readPixels(0, 0, size, size, gl.RGBA, gl.UNSIGNED_BYTE, data);
  return data;
}

function highlighted(pixels, i) {
  return pixels[i + 1] > 90 && pixels[i + 1] > 25 + Math.max(pixels[i], pixels[i + 2]);
}

// A small, stationary view of the active region helps when a pad, floor or
// limb obscures the target. Crop the same model in the viewer's muscle pose.
function detail() {
  const size = 320;
  renderer.setSize(size, size);
  const center = new Vector3(0, 0.923, 0);
  let best;
  for (const angle of new Set([demo.views.standing, 'front', 'back', 'side', '3/4'])) {
    if (angle === 'both') continue;
    const yaw = demo.views.yaw(angle, true);
    aim(center, 1, yaw, 0.35);
    draw(0, true);
    const pixels = read(size);
    let left = size, bottom = size, right = 0, top = 0, count = 0;
    for (let i = 0; i < pixels.length; i += 4) {
      if (!highlighted(pixels, i)) continue;
      const x = (i / 4) % size;
      const y = Math.floor(i / 4 / size);
      left = Math.min(left, x);
      right = Math.max(right, x);
      bottom = Math.min(bottom, y);
      top = Math.max(top, y);
      count++;
    }
    if (!best || count > best.count) best = { yaw, left, bottom, right, top, count };
  }
  const { yaw, left, bottom, right, top } = best;
  aim(center, Math.max(0.33, Math.hypot(right - left, top - bottom) * 1.15 / size), yaw, 0.35);
  camera.translateX((left + right + 1) / size - 1);
  camera.translateY((top + bottom + 1) / size - 1);
  draw(0, true);
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = size;
  canvas.getContext('2d').drawImage(renderer.domElement, 0, 0);
  return canvas;
}

// Measure the union of all poses, including articulated equipment. We only
// translate and zoom once, so the camera never bobs with the exercise.
function frameShot(yaw, rise, count, forceDetail) {
  const size = 192;
  renderer.setSize(size, size);
  aim(demo.center, demo.size * 1.18, yaw, rise);
  let left = size, bottom = size, right = 0, top = 0, least = Infinity;
  const mask = new Uint8Array(size * size);
  for (let f = 0; f <= count; f++) {
    draw(f / count);
    const pixels = read(size);
    let active = 0;
    for (let i = 0; i < pixels.length; i += 4) {
      if (pixels[i + 3] < 10) continue;
      mask[i / 4] = 1;
      if (highlighted(pixels, i)) active++;
      const x = (i / 4) % size;
      const y = Math.floor(i / 4 / size);
      left = Math.min(left, x);
      right = Math.max(right, x);
      bottom = Math.min(bottom, y);
      top = Math.max(top, y);
    }
    least = Math.min(least, active);
  }
  const width = Math.max(right - left + 1, top - bottom + 1) / 0.918;
  const cx = (left + right + 1) / 2, cy = (bottom + top + 1) / 2;
  const units = 2 * demo.size * 1.18 / size;
  inset = undefined;
  if (demo.muscles.length && (forceDetail ?? (least * (480 / width) ** 2 < 80))) {
    // Reserve a clear corner throughout the entire motion. Reduce the
    // detail radius if needed to keep it clear of the athlete.
    const map = detail();
    for (const radius of [0.132, 0.114, 0.092]) {
      // Tall stations may occupy all four corners while leaving room
      // beside the upright or between the feet and the base.
      for (const [sx, sy] of [
        [1, 1], [-1, 1], [1, -1], [-1, -1], [0, 1], [0, -1],
        [-0.25, 1], [0.25, 1], [-0.25, -1], [0.25, -1],
        [1, 0], [-1, 0], [-0.5, 1], [0.5, 1], [-0.5, -1], [0.5, -1],
      ]) {
        const u = 0.5 + sx * (0.454 - radius), v = 0.5 - sy * (0.454 - radius);
        const x = cx + (u - 0.5) * width, y = cy - (v - 0.5) * width;
        let empty = true;
        for (let i = 0; i < mask.length && empty; i++) {
          if (mask[i] && Math.hypot(i % size - x, Math.floor(i / size) - y) < width * (radius + 0.023)) empty = false;
        }
        if (empty) {
          inset = { map, radius, u, v };
          break;
        }
      }
      if (inset) break;
    }
  }
  aim(demo.center, width * units / 2, yaw, rise);
  camera.translateX((cx - size / 2) * units);
  camera.translateY((cy - size / 2) * units);
  return { detail: !!inset, least: Math.round(least * (480 / width) ** 2) };
}

function bytes(base64) {
  return Uint8Array.fromBase64(base64).buffer;
}

export async function setup({ body, track, props, camera: shot = [], size = 960, quick }) {
  if (demo) {
    scene.remove(demo.model);
    demo.dispose();
  }
  demo = await loadDemo(bytes(body), bytes(track),
    Object.fromEntries(Object.entries(props).map(([name, data]) => [name, bytes(data)])));
  demo.theme();
  scene.add(demo.model);
  const painted = new Set();
  demo.model.traverse(item => {
    if (item.geometry?.type === 'CircleGeometry') item.visible = false;
    if (!item.isMesh || item.isSkinnedMesh || painted.has(item.material)) return;
    painted.add(item.material);
    item.material.color.multiplyScalar(0.59);
  });
  contact.position.set(demo.center.x, -0.003, demo.center.z);
  contact.scale.setScalar(demo.size * 1.15);
  ground.position.set(demo.center.x, 4, demo.center.z);
  ground.lookAt(contact.position);
  ground.zoom = 1 / contact.scale.x;
  ground.updateProjectionMatrix();
  const [azimuth, elevation, detail] = shot;
  const yaw = azimuth == null ? demo.views.yaw('3/4') : azimuth * Math.PI / 180;
  const rise = elevation == null ? demo.views.rise : 4 * Math.tan(elevation * Math.PI / 180);
  const count = demo.duration / 50;
  const fit = frameShot(yaw, rise, quick ? 12 : count, detail);
  renderer.setSize(size, size);
  output.width = output.height = size;
  return { ...fit, count, loop: demo.loop };
}

export function capture(progress) {
  draw(progress, false, true);
  const size = output.width;
  ctx.fillStyle = '#141416';
  ctx.fillRect(0, 0, size, size);
  ctx.drawImage(renderer.domElement, 0, 0);
  if (inset) {
    const { u, v, map, radius } = inset;
    ctx.save();
    ctx.beginPath();
    ctx.arc(u * size, v * size, radius * size, 0, Math.PI * 2);
    ctx.clip();
    ctx.fillStyle = '#0c0c0e';
    ctx.fill();
    ctx.drawImage(map, (u - radius) * size, (v - radius) * size, 2 * radius * size, 2 * radius * size);
    ctx.lineWidth = size / 240;
    ctx.strokeStyle = '#58585f';
    ctx.stroke();
    ctx.restore();
  }
  return output.toDataURL().split(',')[1];
}
