import { useEffect, useRef, useState } from 'react';
import { strFromU8, unzlibSync } from 'fflate';
import {
  CanvasTexture, CircleGeometry, Color, DirectionalLight, HemisphereLight, Mesh, MeshBasicMaterial, MeshStandardMaterial,
  OrthographicCamera, Quaternion, RepeatWrapping, Scene, SkinnedMesh, SRGBColorSpace, Vector3, WebGLRenderer,
} from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { cableLines } from './exerciseCable';
import { stillPosition } from '../domain/exerciseAnimation';
import { equipmentFor } from './exerciseEquipment';
import { fixturesFor, type Fixture } from './exerciseFixtures';
import { preserveVolume } from './exerciseSkinning';
import { paintAtlas } from './exerciseTexture';

interface Track {
  version: number;
  durationMs: number;
  /** Version 2. Holds play once and stay on their last sample. */
  loop?: boolean;
  /** Version 2. Orbit centre and orthographic half size in metres. */
  view?: number[];
  /** Fixed exercise camera elevation above horizontal, in degrees. */
  elevation?: number;
  /** Angle from the front for the three-quarter preset, in degrees. */
  azimuth?: number;
  muscles: string[];
  /** Specific drawn region within a broader catalog group. */
  focus?: 'tibialis anterior';
  /** Sign of the working side in the rest mesh. Omit for bilateral exercises. */
  workingSide?: -1 | 1;
  /** Extend the fingers on floor supports or reaches. */
  openHands?: (-1 | 1)[];
  /** Muscles used on both sides during an otherwise unilateral movement. */
  bilateral?: string[];
  // Version 1 attachments name only a joint and use the demo's single prop.
  // Version 3 can rotate a handle in a fixed grip during a kettlebell turnover.
  attachments: { prop?: string; joint?: string; offset: number[]; rotation?: number[]; swivel?: number[][] }[];
  /** Version 3. Shared primitives and flexible links on the pose timeline. */
  fixtures?: Fixture[];
  root: number[][];
  rotations: Record<string, number[][]>;
}

export const viewerUrl = import.meta.url;

const angles = { front: 0, '3/4': Math.PI / 4, side: Math.PI / 2, back: Math.PI };
type Angle = keyof typeof angles;
type View = Angle | 'both';
const exerciseViews = Object.keys(angles) as Angle[];
const muscleViews: View[] = [...exerciseViews, 'both'];
const defaultRise = 0.61;
// The open thumbs sweep a 0.54 m radius. Leave 5 cm of room around
// each figure, even while both views are rotating.
const pairedHalfWidth = 0.59;

function views({ muscles, workingSide: side = 1, elevation, azimuth, attachments }: Track) {
  const has = (...groups: string[]) => groups.some(m => muscles.includes(m));
  // Rows and hinges read best from behind. Keep the forward view for
  // seated leg curls and supine lifts where a bench would block the camera.
  const fromBehind = has('upper back', 'lower back', 'traps', 'lats', 'calves')
    || attachments.some(({ prop }) => prop === 'press-frame') // look past the sled
    || (has('hamstrings') && has('glutes'));
  const oblique = (azimuth ?? (fromBehind ? 135 : 45)) * Math.PI / 180;
  // The exercise camera may face a bench or a prone athlete. Choose the
  // inspection angle from the regions on the upright body independently.
  const posterior = has('upper back', 'lower back', 'lats', 'calves', 'glutes', 'hamstrings', 'triceps', 'rear delts');
  const anterior = has('abs', 'obliques', 'quads', 'biceps', 'chest', 'front delts', 'adductors');
  const rearOblique = !anterior && has('traps', 'abductors');
  const yaw = (angle: Angle, inspecting = false) => {
    if (angle !== '3/4') return side * angles[angle];
    return side * (inspecting ? (rearOblique ? 3 : 1) * Math.PI / 4 : oblique);
  };
  let standing: View = 'front';
  if (posterior && anterior) {
    // The core and inner thighs disappear edge-on. Show both surfaces
    // together. Other opposing pairs (e.g. quads and glutes) read in profile.
    standing = has('abs', 'lower back', 'adductors') ? 'both' : 'side';
  } else if (has('adductors')) {
    standing = has('side delts') ? '3/4' : 'front';
  } else if (has('abductors', 'side delts', 'obliques') || (has('traps') && anterior)) {
    standing = '3/4';
  } else if (posterior || has('traps')) standing = 'back';
  const rise = elevation === undefined ? defaultRise : 4 * Math.tan(elevation * Math.PI / 180);
  return { yaw, standing, rise };
}

export async function loadDemo(body: ArrayBuffer, motion: ArrayBuffer, props: Record<string, ArrayBuffer>) {
  const track: Track = JSON.parse(strFromU8(unzlibSync(new Uint8Array(motion))));
  if (![1, 2, 3].includes(track.version) || !track.root.length || !(track.durationMs > 0)) throw new Error('Invalid motion');
  if (track.focus) track.muscles = [track.focus];
  const loader = new GLTFLoader();
  const names = Object.keys(props);
  const [rig, ...equipment] = await Promise.all([body, ...Object.values(props)].map((data) => loader.parseAsync(data, '')));
  const model = rig!.scene;
  const athlete = model.getObjectByName('Athlete') as SkinnedMesh;
  // Hand shape is fixed for a whole exercise. Apply the sparse GLB deltas
  // once, so even an open palm needs no extra texture reads while playing.
  const geometry = athlete.geometry;
  for (const side of track.openHands ?? []) {
    const index = athlete.morphTargetDictionary?.[side === 1 ? 'openRight' : 'openLeft'];
    if (index === undefined || !geometry.morphTargetsRelative) throw new Error('Missing hand shape');
    for (const name of ['position', 'normal'] as const) {
      const base = geometry.getAttribute(name);
      const delta = geometry.morphAttributes[name]![index]!;
      for (let i = 0; i < base.count; i++) {
        const x = delta.getX(i), y = delta.getY(i), z = delta.getZ(i);
        if (x || y || z) base.setXYZ(i, base.getX(i) + x, base.getY(i) + y, base.getZ(i) + z);
      }
    }
  }
  geometry.morphAttributes = {};
  const joint = (name: string) => {
    const bone = athlete.skeleton.getBoneByName(name);
    if (!bone) throw new Error('Missing joint ' + name);
    return bone;
  };
  const gear = equipmentFor(names, equipment);
  const attachments = track.attachments.map(({ prop = names[0], joint: name, offset, rotation }) => {
    const item = gear.instance(prop);
    item.position.fromArray(offset);
    if (rotation) item.quaternion.fromArray(rotation).normalize();
    // Furniture and floor props stay put. Held props follow their joint.
    (name ? joint(name) : model).add(item);
    return item;
  });
  const cable = cableLines(model);
  const propsAndLines = [...attachments, ...(cable?.lines ?? [])];
  const fixtures = track.fixtures && fixturesFor(track.fixtures, joint);
  if (fixtures) {
    model.add(fixtures.group);
    propsAndLines.push(fixtures.group);
  }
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
  const surface = preserveVolume(athlete, skin, track.workingSide);
  skin.metalness = 0;
  skin.roughness = 0.85;
  const atlas = document.createElement('canvas');
  const texture = new CanvasTexture(atlas);
  texture.flipY = false;
  texture.colorSpace = SRGBColorSpace;
  texture.anisotropy = 4;
  texture.wrapS = RepeatWrapping;
  texture.offset.x = 0.5;
  skin.map = texture;
  const pelvis = joint('pelvis');
  const rest = pelvis.position.clone();
  const stance = [-1, 1].map(s => ({
    side: s, arm: joint('arm' + s), thigh: joint('thigh' + s), foot: joint('foot' + s),
  }));
  const positions = track.root.map((p) => new Vector3().fromArray(p).multiplyScalar(0.0001).add(rest));
  function rotations(values: number[][]) {
    if (values.length !== positions.length) throw new Error('Mismatched sample count');
    return values.map((q) => new Quaternion().fromArray(q).normalize());
  }
  const channels = Object.entries(track.rotations).map(([name, values]) => ({
    bone: joint(name), samples: rotations(values),
  }));
  const swivels = track.attachments.flatMap(({ swivel }, i) => {
    return swivel ? [{ prop: attachments[i]!, samples: rotations(swivel) }] : [];
  });
  const loop = track.loop !== false;
  const last = positions.length - 1;
  let standing = false;
  return {
    model, duration: track.durationMs, muscles: track.muscles, loop, center, size,
    views: views(track), silhouette: surface.silhouette,
    theme() {
      // Allow for the highlights of the studio lights on pale surfaces.
      skin.color.setScalar(document.documentElement.dataset.scheme === 'light' ? 0.78 : 1);
      const colors = paintAtlas(atlas, track.muscles, track.workingSide, track.bilateral);
      surface.base.setStyle(colors.base);
      surface.rim.setStyle(colors.rim);
      surface.accent.setStyle(colors.accent);
      texture.needsUpdate = true;
      // A soft contact patch so floor work and planted feet read as grounded.
      floorPaint.width = floorPaint.height = 64;
      const ctx = floorPaint.getContext('2d')!;
      const shade = ctx.createRadialGradient(32, 32, 0, 32, 32, 32);
      const line = '#' + new Color().setStyle(colors.line || '#404040').getHexString();
      shade.addColorStop(0, line + 'c0');
      shade.addColorStop(0.5, line + '70');
      shade.addColorStop(1, line + '00');
      ctx.fillStyle = shade;
      ctx.fillRect(0, 0, 64, 64);
      floorTexture.needsUpdate = true;
    },
    pose(progress: number, muscleView = false) {
      // Reuse the loaded figure and atlas for an unobstructed view, even
      // when the working surface faces the floor or rests against a pad.
      if (standing !== muscleView) {
        standing = muscleView;
        for (const item of propsAndLines) item.visible = !standing;
        floor.position.set(standing ? 0 : x, standing ? 0.003 : -0.002, standing ? 0 : z);
        floor.scale.setScalar((standing ? 1 : size) * 0.8);
        if (standing) {
          pelvis.position.copy(rest);
          for (const { bone } of channels) bone.quaternion.identity();
        }
        // Leave space between the arms and trunk, and between the thighs.
        // Restore even joints with no animation channel when leaving the view.
        for (const { side, arm, thigh, foot } of stance) {
          const spread = standing ? side * 4 * Math.PI / 180 : 0;
          arm.rotation.set(0, 0, spread * 3);
          thigh.rotation.set(0, 0, spread);
          foot.rotation.set(0, 0, -spread);
        }
      }
      if (standing) return;
      // Loops wrap to sample zero. Holds span one interval fewer and end on their last sample.
      const phase = loop ? progress % 1 : Math.min(progress, 1);
      const frame = phase * (loop ? positions.length : last);
      const i = Math.min(Math.floor(frame), last) % positions.length;
      const next = loop ? (i + 1) % positions.length : Math.min(i + 1, last);
      const t = frame - Math.floor(frame);
      pelvis.position.lerpVectors(positions[i]!, positions[next]!, t);
      for (const { bone, samples } of channels) bone.quaternion.slerpQuaternions(samples[i]!, samples[next]!, t);
      for (const { prop, samples } of swivels) prop.quaternion.slerpQuaternions(samples[i]!, samples[next]!, t);
      gear.pose(phase);
      if (fixtures) {
        pelvis.updateWorldMatrix(true, true);
        fixtures.pose(i, next, t);
      }
      cable?.update();
    },
    dispose() {
      cable?.dispose();
      fixtures?.dispose();
      surface.dispose();
      texture.dispose();
      floorTexture.dispose();
      floor.geometry.dispose();
      (floor.material as MeshBasicMaterial).dispose();
      athlete.skeleton.dispose();
      athlete.geometry.dispose();
      skin.dispose();
      gear.dispose();
    },
  };
}

type Demo = Awaited<ReturnType<typeof loadDemo>>;
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)');

function mount(canvas: HTMLCanvasElement, scrub: HTMLInputElement, demo: Demo, preview: number | undefined,
               setPlaying: (value: boolean) => void, setLost: (value: boolean) => void) {
  const scene = new Scene();
  const { size } = demo;
  const center = demo.center.clone();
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
  // Reduced motion opens on a representative pose. A movement that plays once still
  // starts from its setup, even if that pose is partway through.
  let previewing = !playing && !demo.loop;
  let progress = playing ? 0 : stillPosition({ loop: demo.loop, preview });
  // Keep the working arm or lead leg nearest the camera in the side presets.
  let yaw = demo.views.yaw('3/4');
  let target = yaw;
  let savedView: { yaw: number; target: number } | undefined;
  let paired = false;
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
  function display(angle: number, rise: number, offset = 0) {
    camera.position.set(center.x + 4 * Math.sin(angle), center.y + rise, center.z + 4 * Math.cos(angle));
    camera.lookAt(center);
    if (offset) camera.translateX(offset);
    demo.silhouette(renderer, camera);
    renderer.render(scene, camera);
  }
  function preset(view: View) {
    paired = view === 'both';
    camera.zoom = savedView ? size / (paired ? 2 * pairedHalfWidth : 1) : 1;
    camera.updateProjectionMatrix();
    return view === 'both' ? 0 : demo.views.yaw(view, !!savedView);
  }
  function draw(now: number) {
    frame = 0;
    const dt = last ? Math.min(now - last, 100) : 0;
    last = now;
    if (playing && !savedView) {
      progress += dt / demo.duration;
      if (demo.loop) progress %= 1;
      else if (progress >= 1) {
        progress = 1;
        playing = false;
        setPlaying(false);
      }
    }
    scrub.value = String(Math.round(progress * 1000));
    demo.pose(progress, !!savedView);
    // Fixed elevation keeps feet, head and both ends of the bar inside the viewport.
    yaw += (target - yaw) * (1 - Math.exp(-dt / 72));
    if (motion.matches || Math.abs(target - yaw) < 0.002) yaw = target;
    if (paired) {
      // Draw the same rig twice in one context. Keep the full canvas
      // coordinates so the silhouette mask lines up in both halves.
      const half = Math.ceil(canvas.clientWidth / 2);
      renderer.setScissorTest(true);
      try {
        renderer.setScissor(0, 0, half, canvas.clientHeight);
        display(yaw, defaultRise, pairedHalfWidth);
        renderer.setScissor(half, 0, half, canvas.clientHeight);
        display(yaw + Math.PI, defaultRise, -pairedHalfWidth);
      } finally {
        renderer.setScissorTest(false);
      }
    } else display(yaw, savedView ? defaultRise : demo.views.rise);
    if ((playing && !savedView) || target !== yaw) schedule();
    else last = 0;
  }
  function play(value: boolean) {
    // Replaying a finished hold starts its setup again.
    if (value && !demo.loop && (previewing || progress >= 1)) progress = 0;
    if (value) previewing = false;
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
    toggle(resume = false) { play(resume || !playing); },
    seek(value: number) { progress = value; previewing = false; play(false); },
    inspect(enabled: boolean) {
      if (enabled) {
        savedView = { yaw, target };
        yaw = target = preset(demo.views.standing);
        center.set(0, 0.923, 0);
      } else if (savedView) {
        ({ yaw, target } = savedView);
        savedView = undefined;
        paired = false;
        center.copy(demo.center);
        camera.zoom = 1;
        camera.updateProjectionMatrix();
      }
      suspend();
    },
    drag(delta: number) {
      yaw -= delta * 2 * Math.PI / canvas.clientWidth;
      target = yaw;
      schedule();
    },
    orbit(angle: View) {
      const diff = preset(angle) - yaw;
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

export function ExerciseViewer({ demo, preview, label, onError }: {
  demo: Demo; preview?: number; label: string; onError: () => void;
}) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const scrub = useRef<HTMLInputElement>(null);
  const controls = useRef<ReturnType<typeof mount> | null>(null);
  const pointer = useRef<{ id: number; x: number; dragging: boolean } | null>(null);
  const [playing, setPlaying] = useState(() => !reduced().matches);
  const [angle, setAngle] = useState<View | null>('3/4');
  const exerciseAngle = useRef<View | null>('3/4');
  const [inspecting, setInspecting] = useState(false);
  const moving = playing && !inspecting;
  const [lost, setLost] = useState(false);
  function inspect(enabled: boolean) {
    if (enabled) exerciseAngle.current = angle;
    setAngle(enabled ? demo.views.standing : exerciseAngle.current);
    controls.current?.inspect(enabled);
    setInspecting(enabled);
  }
  useEffect(() => {
    try {
      controls.current = mount(canvas.current!, scrub.current!, demo, preview, setPlaying, setLost);
    } catch {
      onError();
    }
    return () => {
      controls.current?.dispose();
      controls.current = null;
    };
  }, [demo, preview, onError]);
  return (
    <div className="flex flex-col gap-2 rounded-2xl border border-line bg-base p-2">
      <div className="relative">
        <canvas
          ref={canvas} aria-label={inspecting ? 'muscle view · ' + demo.muscles.join(', ') : label} role="img"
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
        <button type="button" aria-label={moving ? 'pause demo' : 'resume demo'}
          className="h-11 w-16 rounded-xl bg-raised text-sm font-semibold" onClick={() => {
            if (inspecting) inspect(false);
            controls.current?.toggle(inspecting);
          }}>
          {moving ? 'pause' : 'play'}
        </button>
        <input type="range" aria-label="demo position" min="0" max="1000" defaultValue="0"
          ref={scrub} className="h-11 min-w-0 flex-1 accent-hit"
          onInput={(e) => {
            if (inspecting) inspect(false);
            controls.current?.seek(e.currentTarget.valueAsNumber / 1000);
          }} />
      </div>
      <div className="flex gap-1" role="group" aria-label="view angle">
        {(inspecting ? muscleViews : exerciseViews).map((name) => (
          <button key={name} type="button" aria-pressed={angle === name}
            aria-label={name === 'both' ? 'front and back' : undefined}
            className="h-11 flex-1 rounded-full bg-raised text-sm font-semibold aria-pressed:bg-ink aria-pressed:text-on-ink"
            onClick={() => { controls.current?.orbit(name); setAngle(name); }}>
            {name}
          </button>
        ))}
      </div>
      <div className="flex items-center justify-between gap-2 pl-1 text-xs text-dim">
        <p>drag to rotate{demo.muscles.length > 0 && <> · <span className="text-hit">{demo.muscles.join(', ')}</span></>}</p>
        {demo.muscles.length > 0 && (
          <button type="button" aria-pressed={inspecting} onClick={() => inspect(!inspecting)}
            className="h-11 shrink-0 rounded-xl border border-line px-3 font-semibold text-ink aria-pressed:bg-ink aria-pressed:text-on-ink">
            muscle view
          </button>
        )}
      </div>
    </div>
  );
}
