import { useEffect, useRef, useState } from 'react';
import { strFromU8, unzlibSync } from 'fflate';
import {
  CanvasTexture, CircleGeometry, Color, DirectionalLight, HemisphereLight, Mesh, MeshBasicMaterial, MeshStandardMaterial,
  OrthographicCamera, Quaternion, RepeatWrapping, Scene, SkinnedMesh, SRGBColorSpace, Vector3, WebGLRenderer,
} from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { cableLines } from './exerciseCable';
import { preserveVolume } from './exerciseSkinning';
import { paintAtlas } from './exerciseTexture';

interface Track {
  version: number;
  durationMs: number;
  /** Version 2. Holds play once and stay on their last sample. */
  loop?: boolean;
  /** Version 2. Orbit centre and orthographic half size in metres. */
  view?: number[];
  muscles: string[];
  // Version 1 attachments name only a joint and use the demo's single prop.
  attachments: { prop?: string; joint?: string; offset: number[]; rotation?: number[] }[];
  root: number[][];
  rotations: Record<string, number[][]>;
}

export const viewerUrl = import.meta.url;

export async function loadDemo(body: ArrayBuffer, motion: ArrayBuffer, props: Record<string, ArrayBuffer>) {
  const track: Track = JSON.parse(strFromU8(unzlibSync(new Uint8Array(motion))));
  if (![1, 2].includes(track.version) || !track.root.length || !(track.durationMs > 0)) throw new Error('Invalid motion');
  const loader = new GLTFLoader();
  const names = Object.keys(props);
  const [rig, ...equipment] = await Promise.all([body, ...Object.values(props)].map((data) => loader.parseAsync(data, '')));
  const model = rig!.scene;
  const athlete = model.getObjectByName('Athlete') as SkinnedMesh;
  const joint = (name: string) => {
    const bone = athlete.skeleton.getBoneByName(name);
    if (!bone) throw new Error('Missing joint ' + name);
    return bone;
  };
  const meshes = new Map(names.map((name, i) => {
    const mesh = equipment[i]!.scene.children[0] as Mesh;
    const material = mesh.material as MeshStandardMaterial;
    material.vertexColors = true;
    material.metalness = 0.24;
    material.roughness = 0.45;
    return [name, mesh];
  }));
  for (const { prop = names[0], joint: name, offset, rotation } of track.attachments) {
    const source = prop === undefined ? undefined : meshes.get(prop);
    if (!source) throw new Error('Missing prop ' + prop);
    const item = source.clone();
    item.position.fromArray(offset);
    if (rotation) item.quaternion.fromArray(rotation).normalize();
    // Furniture and floor props stay put. Held props follow their joint.
    (name ? joint(name) : model).add(item);
  }
  const cable = cableLines(model);
  const [x = 0, y = 0.91, z = 0, size = 1.1] = track.view ?? [];
  const center = new Vector3(x, y, z);
  const floorPaint = document.createElement('canvas');
  const floorTexture = new CanvasTexture(floorPaint);
  floorTexture.colorSpace = SRGBColorSpace;
  const floor = new Mesh(new CircleGeometry(1, 48), new MeshBasicMaterial({ map: floorTexture, transparent: true, depthWrite: false }));
  floor.rotation.x = -Math.PI / 2;
  floor.position.set(x, -0.002, z);
  floor.scale.setScalar(size * 0.8);
  model.add(floor);
  // The static bounds of the quantized mesh don't include the full range of motion.
  athlete.frustumCulled = false;
  const skin = athlete.material as MeshStandardMaterial;
  preserveVolume(athlete, skin);
  skin.metalness = 0;
  skin.roughness = 0.85;
  const atlas = document.createElement('canvas');
  const texture = new CanvasTexture(atlas);
  texture.flipY = false;
  texture.colorSpace = SRGBColorSpace;
  texture.wrapS = RepeatWrapping;
  texture.offset.x = 0.5;
  skin.map = texture;
  const pelvis = joint('pelvis');
  const rest = pelvis.position.clone();
  const positions = track.root.map((p) => new Vector3().fromArray(p).multiplyScalar(0.0001).add(rest));
  const channels = Object.entries(track.rotations).map(([name, values]) => {
    if (values.length !== positions.length) throw new Error('Mismatched sample count');
    return { bone: joint(name), samples: values.map((q) => new Quaternion().fromArray(q).normalize()) };
  });
  const loop = track.loop !== false;
  const last = positions.length - 1;
  return {
    model, duration: track.durationMs, muscles: track.muscles, loop, center, size,
    theme() {
      // Allow for the highlights of the studio lights on pale surfaces.
      skin.color.setScalar(document.documentElement.dataset.scheme === 'light' ? 0.78 : 1);
      paintAtlas(atlas, track.muscles);
      texture.needsUpdate = true;
      // A soft contact patch so floor work and planted feet read as grounded.
      floorPaint.width = floorPaint.height = 64;
      const ctx = floorPaint.getContext('2d')!;
      const shade = ctx.createRadialGradient(32, 32, 0, 32, 32, 32);
      const css = getComputedStyle(document.documentElement).getPropertyValue('--color-line').trim();
      const line = '#' + new Color().setStyle(css || '#404040').getHexString();
      shade.addColorStop(0, line + 'c0');
      shade.addColorStop(0.5, line + '70');
      shade.addColorStop(1, line + '00');
      ctx.fillStyle = shade;
      ctx.fillRect(0, 0, 64, 64);
      floorTexture.needsUpdate = true;
    },
    pose(progress: number) {
      // Loops wrap to sample zero. Holds span one interval fewer and end on their last sample.
      const frame = loop ? progress * positions.length : Math.min(progress, 1) * last;
      const i = Math.min(Math.floor(frame), last) % positions.length;
      const next = loop ? (i + 1) % positions.length : Math.min(i + 1, last);
      const t = frame - Math.floor(frame);
      pelvis.position.lerpVectors(positions[i]!, positions[next]!, t);
      for (const { bone, samples } of channels) bone.quaternion.slerpQuaternions(samples[i]!, samples[next]!, t);
      cable?.update();
    },
    dispose() {
      cable?.dispose();
      texture.dispose();
      floorTexture.dispose();
      floor.geometry.dispose();
      (floor.material as MeshBasicMaterial).dispose();
      athlete.skeleton.dispose();
      athlete.geometry.dispose();
      skin.dispose();
      for (const mesh of meshes.values()) {
        mesh.geometry.dispose();
        (mesh.material as MeshStandardMaterial).dispose();
      }
    },
  };
}

type Demo = Awaited<ReturnType<typeof loadDemo>>;
const angles = { front: 0, '3/4': Math.PI / 4, side: Math.PI / 2, back: Math.PI };
type Angle = keyof typeof angles;
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)');

function mount(canvas: HTMLCanvasElement, scrub: HTMLInputElement, demo: Demo,
               setPlaying: (value: boolean) => void, setLost: (value: boolean) => void) {
  const scene = new Scene();
  const { center, size } = demo;
  const camera = new OrthographicCamera(-size, size, size, -size, 0.1, 12);
  const key = new DirectionalLight(0xffffff, 2.1);
  key.position.set(3, 5, 4);
  const rim = new DirectionalLight(0xffffff, 1.7);
  rim.position.set(-3, 3, -4);
  scene.add(demo.model, new HemisphereLight(0xffffff, 0xdde1ee, 1.65), key, rim);
  demo.theme();
  const renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true });
  const motion = reduced();
  let playing = !motion.matches;
  let visible = false;
  let lost = false;
  // Reduced motion shows a representative pose: a quarter into a loop, or the held position.
  let progress = playing ? 0 : demo.loop ? 0.25 : 1;
  let yaw = angles['3/4'];
  let target = yaw;
  let frame = 0;
  let last = 0;

  function schedule() {
    if (!frame && visible && !document.hidden && !lost) frame = requestAnimationFrame(draw);
  }
  function suspend() {
    cancelAnimationFrame(frame);
    frame = last = 0;
    schedule();
  }
  function draw(now: number) {
    frame = 0;
    const dt = last ? Math.min(now - last, 100) : 0;
    last = now;
    if (playing) {
      progress += dt / demo.duration;
      if (demo.loop) progress %= 1;
      else if (progress >= 1) {
        progress = 1;
        playing = false;
        setPlaying(false);
      }
    }
    scrub.value = String(Math.round(progress * 1000));
    demo.pose(progress);
    // Fixed elevation keeps feet, head and both ends of the bar inside the viewport.
    yaw += (target - yaw) * (1 - Math.exp(-dt / 72));
    if (motion.matches || Math.abs(target - yaw) < 0.002) yaw = target;
    camera.position.set(center.x + 4 * Math.sin(yaw), center.y + 0.61, center.z + 4 * Math.cos(yaw));
    camera.lookAt(center);
    renderer.render(scene, camera);
    if (playing || target !== yaw) schedule();
    else last = 0;
  }
  function play(value: boolean) {
    // Replaying a finished hold starts its setup again.
    if (value && !demo.loop && progress >= 1) progress = 0;
    playing = value;
    setPlaying(value);
    schedule();
  }
  const resize = new ResizeObserver(() => {
    renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
    renderer.setSize(canvas.clientWidth, canvas.clientHeight, false);
    schedule();
  });
  const intersection = new IntersectionObserver(([entry]) => {
    visible = !!entry?.isIntersecting;
    suspend();
  });
  const theme = new MutationObserver(() => {
    demo.theme();
    schedule();
  });
  const onLoss = (event: Event) => {
    event.preventDefault();
    lost = true;
    setLost(true);
    suspend();
  };
  const onRestore = () => {
    lost = false;
    setLost(false);
    schedule();
  };
  const onMotion = () => { if (motion.matches) play(false); };
  theme.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'data-scheme', 'style'] });
  intersection.observe(canvas);
  resize.observe(canvas);
  document.addEventListener('visibilitychange', suspend);
  motion.addEventListener('change', onMotion);
  canvas.addEventListener('webglcontextlost', onLoss);
  canvas.addEventListener('webglcontextrestored', onRestore);
  return {
    toggle() { play(!playing); },
    seek(value: number) { progress = value; play(false); },
    drag(delta: number) {
      yaw -= delta * 2 * Math.PI / canvas.clientWidth;
      target = yaw;
      schedule();
    },
    orbit(angle: Angle) {
      const diff = angles[angle] - yaw;
      target = yaw + Math.atan2(Math.sin(diff), Math.cos(diff));
      schedule();
    },
    dispose() {
      cancelAnimationFrame(frame);
      intersection.disconnect();
      resize.disconnect();
      theme.disconnect();
      document.removeEventListener('visibilitychange', suspend);
      motion.removeEventListener('change', onMotion);
      canvas.removeEventListener('webglcontextlost', onLoss);
      canvas.removeEventListener('webglcontextrestored', onRestore);
      demo.dispose();
      renderer.dispose();
      // Strict Mode immediately reuses the same element during its effect check.
      if (!canvas.isConnected) renderer.forceContextLoss();
    },
  };
}

export function ExerciseViewer({ demo, label, onError }: { demo: Demo; label: string; onError: () => void }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const scrub = useRef<HTMLInputElement>(null);
  const controls = useRef<ReturnType<typeof mount> | null>(null);
  const pointer = useRef<{ id: number; x: number; dragging: boolean } | null>(null);
  const [playing, setPlaying] = useState(() => !reduced().matches);
  const [angle, setAngle] = useState<Angle | null>('3/4');
  const [lost, setLost] = useState(false);
  useEffect(() => {
    try {
      controls.current = mount(canvas.current!, scrub.current!, demo, setPlaying, setLost);
    } catch {
      onError();
    }
    return () => {
      controls.current?.dispose();
      controls.current = null;
    };
  }, [demo, onError]);
  return (
    <div className="flex flex-col gap-2 rounded-2xl border border-line bg-base p-2">
      <div className="relative">
        <canvas
          ref={canvas} aria-label={label} role="img"
          className="block aspect-square w-full cursor-grab touch-pan-y active:cursor-grabbing"
          onPointerDown={(e) => {
            if (!e.isPrimary || e.button !== 0) return;
            e.currentTarget.setPointerCapture(e.pointerId);
            pointer.current = { id: e.pointerId, x: e.clientX, dragging: false };
          }}
          onPointerMove={(e) => {
            const p = pointer.current;
            if (p?.id !== e.pointerId) return;
            const dx = e.clientX - p.x;
            if (!p.dragging && Math.abs(dx) < 5) return;
            p.dragging = true;
            controls.current?.drag(dx);
            p.x = e.clientX;
            setAngle(null);
          }}
          onLostPointerCapture={() => { pointer.current = null; }}
        />
        {lost && <p role="status" className="absolute inset-0 grid place-items-center bg-base">restoring demo…</p>}
      </div>
      <div className="flex items-center gap-3 px-1">
        <button type="button" aria-label={playing ? 'pause demo' : 'resume demo'}
          className="h-11 w-16 rounded-xl bg-raised text-sm font-semibold" onClick={() => controls.current?.toggle()}>
          {playing ? 'pause' : 'play'}
        </button>
        <input type="range" aria-label="demo position" min="0" max="1000" defaultValue="0"
          ref={scrub} className="h-11 min-w-0 flex-1 accent-hit"
          onInput={(e) => controls.current?.seek(e.currentTarget.valueAsNumber / 1000)} />
      </div>
      <div className="flex gap-1" role="group" aria-label="view angle">
        {(Object.keys(angles) as Angle[]).map((name) => (
          <button key={name} type="button" aria-pressed={angle === name}
            className="h-11 flex-1 rounded-full bg-raised text-sm font-semibold aria-pressed:bg-ink aria-pressed:text-on-ink"
            onClick={() => { controls.current?.orbit(name); setAngle(name); }}>
            {name}
          </button>
        ))}
      </div>
      <p className="px-1 pb-1 text-xs text-dim">drag to rotate · <span className="text-hit">{demo.muscles.join(', ')}</span></p>
    </div>
  );
}
