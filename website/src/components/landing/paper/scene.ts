// Paper diorama for the hero: a paper train loops through three stops in the product colours.
// Techniques borrowed (not code) from the MIT papercraft skill: dead-matte wrap lighting, shadows tinted by the world
// instead of grey, thick cut cards with dark cut edges, pieces on hinges that settle with a spring, a long lens looking down.
import {
  BoxGeometry,
  CanvasTexture,
  CylinderGeometry,
  DirectionalLight,
  EdgesGeometry,
  ExtrudeGeometry,
  Group,
  HemisphereLight,
  LineBasicMaterial,
  LineSegments,
  Mesh,
  MeshLambertMaterial,
  NoToneMapping,
  type Object3D,
  PCFShadowMap,
  PerspectiveCamera,
  PlaneGeometry,
  RepeatWrapping,
  RingGeometry,
  SRGBColorSpace,
  Scene,
  Shape,
  Vector3,
  WebGLRenderer,
} from 'three';

export type ProductId = 'models' | 'containers' | 'runners';

export interface PaperScene {
  setProduct(id: ProductId): void;
  setTheme(): void;
  start(): void;
  stop(): void;
  /** One frame at the given size as a WebP data URL, for the static fallback image. */
  still(width: number, height: number): string;
  dispose(): void;
}

interface Palette {
  ground: string;
  groundPrint: string;
  ink: string;
  edge: string;
  cream: string;
  leaf: [string, string, string];
  hill: [string, string, string];
  sky: string;
  shade: string;
  key: string;
  models: string;
  containers: string;
  runners: string;
}

function palette(): Palette {
  const css = getComputedStyle(document.documentElement);
  const v = (name: string, fallback: string) => css.getPropertyValue(name).trim() || fallback;
  const dark = document.documentElement.classList.contains('dark');
  // Product colours come from the site tokens; the paper world around them is muted so the stops carry the colour.
  return dark
    ? {
        ground: '#34303f', groundPrint: '#3d3849', ink: '#16141c', edge: '#1d1a24', cream: '#e9e1d2',
        leaf: ['#5d7a5a', '#4b6650', '#6f8a63'], hill: ['#45405a', '#4e4864', '#58516f'],
        sky: '#d6d0ee', shade: '#3a3470', key: '#e6e0ff',
        models: v('--models', '#f5c2e7'), containers: v('--containers', '#89dceb'), runners: v('--runners', '#a6e3a1'),
      }
    : {
        ground: '#efe6d3', groundPrint: '#e5d9c1', ink: '#3a291c', edge: '#5a4632', cream: '#fbf6ec',
        leaf: ['#8fae6b', '#76995c', '#a3bd7a'], hill: ['#d9cdb2', '#cfc0a2', '#c4b493'],
        sky: '#fff6e6', shade: '#b07a4a', key: '#fff1d6',
        models: v('--models', '#c764ad'), containers: v('--containers', '#038cc3'), runners: v('--runners', '#368825'),
      };
}

// ---------- paper material ----------

const WRAP_LAMBERT = /* glsl */ `
varying vec3 vViewPosition;
uniform float uWrap;
struct LambertMaterial { vec3 diffuseColor; float specularStrength; };
void RE_Direct_Lambert( const in IncidentLight directLight, const in vec3 geometryPosition, const in vec3 geometryNormal, const in vec3 geometryViewDir, const in vec3 geometryClearcoatNormal, const in LambertMaterial material, inout ReflectedLight reflectedLight ) {
  float lit = saturate( ( dot( geometryNormal, directLight.direction ) + uWrap ) / ( 1.0 + uWrap ) );
  reflectedLight.directDiffuse += lit * directLight.color * BRDF_Lambert( material.diffuseColor );
}
void RE_IndirectDiffuse_Lambert( const in vec3 irradiance, const in vec3 geometryPosition, const in vec3 geometryNormal, const in vec3 geometryViewDir, const in vec3 geometryClearcoatNormal, const in LambertMaterial material, inout ReflectedLight reflectedLight ) {
  reflectedLight.indirectDiffuse += irradiance * BRDF_Lambert( material.diffuseColor );
}
#define RE_Direct RE_Direct_Lambert
#define RE_IndirectDiffuse RE_IndirectDiffuse_Lambert
`;

function paperTexture(base: string, seed: number): CanvasTexture {
  const size = 256;
  const c = document.createElement('canvas');
  c.width = c.height = size;
  const g = c.getContext('2d')!;
  g.fillStyle = base;
  g.fillRect(0, 0, size, size);
  let s = seed;
  const rnd = () => ((s = (s * 16807) % 2147483647) / 2147483647);
  // Mottle, then short fibres: quiet enough to read as cardstock, not felt.
  for (let i = 0; i < 900; i++) {
    g.fillStyle = `rgba(${rnd() > 0.5 ? '255,255,255' : '0,0,0'},${0.025 * rnd()})`;
    g.fillRect(rnd() * size, rnd() * size, 3 + rnd() * 6, 3 + rnd() * 6);
  }
  g.lineWidth = 0.6;
  for (let i = 0; i < 260; i++) {
    const x = rnd() * size, y = rnd() * size, a = rnd() * Math.PI, l = 3 + rnd() * 7;
    g.strokeStyle = `rgba(${rnd() > 0.4 ? '255,255,255' : '60,40,20'},${0.08 + 0.08 * rnd()})`;
    g.beginPath();
    g.moveTo(x, y);
    g.lineTo(x + Math.cos(a) * l, y + Math.sin(a) * l);
    g.stroke();
  }
  const t = new CanvasTexture(c);
  t.colorSpace = SRGBColorSpace;
  t.wrapS = t.wrapT = RepeatWrapping;
  return t;
}

// ---------- springs and hinges ----------

/** Damped spring; about 10 percent overshoot, settles in about a second. Retargeting mid-flight keeps velocity. */
class Spring {
  v = 0;
  constructor(public x: number, public target = x, private k = 170, private c = 15) {}
  step(dt: number) {
    for (let t = dt; t > 0; t -= 1 / 240) {
      const h = Math.min(t, 1 / 240);
      this.v += (this.k * (this.target - this.x) - this.c * this.v) * h;
      this.x += this.v * h;
    }
    return this.x;
  }
}

/** A piece on a fold line: p = 0 lies flat on the page, p = 1 stands. */
interface Hinge { pivot: Group; spring: Spring }

// ---------- builders ----------

interface Kit {
  pal: Palette;
  paper: CanvasTexture;
  mats: Map<string, MeshLambertMaterial>;
  lines: Map<string, LineBasicMaterial>;
  disposables: { dispose(): void }[];
}

function mat(kit: Kit, color: string): MeshLambertMaterial {
  let m = kit.mats.get(color);
  if (!m) {
    m = new MeshLambertMaterial({ color, map: kit.paper });
    m.onBeforeCompile = (shader) => {
      shader.uniforms.uWrap = { value: 0.3 };
      shader.fragmentShader = shader.fragmentShader.replace('#include <lights_lambert_pars_fragment>', WRAP_LAMBERT);
    };
    m.customProgramCacheKey = () => 'paper-wrap';
    kit.mats.set(color, m);
  }
  return m;
}

function edges(kit: Kit, mesh: Mesh, color = kit.pal.edge): Mesh {
  let lm = kit.lines.get(color);
  if (!lm) {
    lm = new LineBasicMaterial({ color });
    kit.lines.set(color, lm);
  }
  const geo = new EdgesGeometry(mesh.geometry, 30);
  kit.disposables.push(geo);
  mesh.add(new LineSegments(geo, lm));
  return mesh;
}

function shadowed<T extends Object3D>(o: T): T {
  o.traverse((c) => {
    if ((c as Mesh).isMesh) {
      c.castShadow = true;
      c.receiveShadow = true;
    }
  });
  return o;
}

/** A cut card: the outline extruded to card thickness, cut sides in the darker edge colour. */
function card(kit: Kit, shape: Shape, color: string, depth = 0.05): Mesh {
  const geo = new ExtrudeGeometry(shape, { depth, bevelEnabled: false, curveSegments: 10 });
  geo.translate(0, 0, -depth / 2);
  kit.disposables.push(geo);
  return shadowed(new Mesh(geo, [mat(kit, color), mat(kit, kit.pal.edge)]));
}

function box(kit: Kit, w: number, h: number, d: number, color: string, outline = true): Mesh {
  const geo = new BoxGeometry(w, h, d);
  geo.translate(0, h / 2, 0);
  kit.disposables.push(geo);
  const m = shadowed(new Mesh(geo, mat(kit, color)));
  return outline ? edges(kit, m) : m;
}

function roundRect(w: number, h: number, r: number, x = -w / 2, y = 0): Shape {
  const s = new Shape();
  s.moveTo(x + r, y);
  s.lineTo(x + w - r, y);
  s.quadraticCurveTo(x + w, y, x + w, y + r);
  s.lineTo(x + w, y + h - r);
  s.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  s.lineTo(x + r, y + h);
  s.quadraticCurveTo(x, y + h, x, y + h - r);
  s.lineTo(x, y + r);
  s.quadraticCurveTo(x, y, x + r, y);
  return s;
}

/** A chunky crown: a lumpy circle on a trunk, as one outline. */
function treeShape(r: number, trunk: number, seed: number): Shape {
  const s = new Shape();
  const lumps = 7;
  s.moveTo(-0.08, 0);
  s.lineTo(0.08, 0);
  s.lineTo(0.08, trunk);
  for (let i = 0; i <= lumps; i++) {
    const a = -Math.PI / 2 + 0.35 + (i / lumps) * (2 * Math.PI - 0.7);
    const rr = r * (0.9 + 0.12 * Math.sin(seed * 3 + i * 2.1));
    s.lineTo(Math.cos(a) * rr, trunk + r + Math.sin(a) * rr);
  }
  s.lineTo(-0.08, trunk);
  s.lineTo(-0.08, 0);
  return s;
}

/** A lumpy round print layer, centred on the origin. */
function blobShape(r: number, seed: number, lumps = 7): Shape {
  const s = new Shape();
  for (let i = 0; i <= lumps; i++) {
    const a = (i / lumps) * Math.PI * 2;
    const rr = r * (0.88 + 0.14 * Math.sin(seed * 5 + i * 2.3));
    if (i === 0) s.moveTo(Math.cos(a) * rr, Math.sin(a) * rr);
    else s.lineTo(Math.cos(a) * rr, Math.sin(a) * rr);
  }
  return s;
}

function hillShape(w: number, h: number, seed: number): Shape {
  const s = new Shape();
  s.moveTo(-w / 2, 0);
  const n = 6;
  for (let i = 0; i <= n; i++) {
    const x = -w / 2 + (i / n) * w;
    const y = h * (0.55 + 0.45 * Math.sin((i / n) * Math.PI)) * (0.85 + 0.15 * Math.sin(seed + i * 1.7));
    s.lineTo(x, y);
  }
  s.lineTo(w / 2, 0);
  return s;
}

// ---------- the world ----------

const A = 4.6; // track ellipse, x radius
const B = 2.5; // z radius (positive z faces the camera)
const STOP_T: Record<ProductId, number> = { models: Math.PI * 1.36, containers: Math.PI * 0.5, runners: Math.PI * 1.76 };
const ORDER: ProductId[] = ['models', 'containers', 'runners'];

const trackPoint = (t: number) => new Vector3(A * Math.cos(t), 0, B * Math.sin(t));
const trackSpeed = (t: number) => Math.hypot(A * Math.sin(t), B * Math.cos(t)); // |dP/dt|
const outward = (t: number) => new Vector3(Math.cos(t) / A, 0, Math.sin(t) / B).normalize();

interface World {
  root: Group;
  hinges: Hinge[];
  train: Group[];
  glow: Record<ProductId, { spring: Spring; apply(x: number): void }>;
  update(dt: number, time: number, active: ProductId): void;
}

function buildWorld(kit: Kit): World {
  const { pal } = kit;
  const root = new Group();
  const hinges: Hinge[] = [];

  const hinge = (child: Object3D, at: Vector3, yaw = 0): Hinge => {
    const yawG = new Group();
    yawG.position.copy(at);
    yawG.rotation.y = yaw;
    const pivot = new Group();
    yawG.add(pivot);
    pivot.add(child);
    root.add(yawG);
    const h = { pivot, spring: new Spring(1) };
    hinges.push(h);
    return h;
  };

  // The page: a printed ground running past every edge, with the track bed printed into it.
  const groundGeo = new PlaneGeometry(60, 40);
  groundGeo.rotateX(-Math.PI / 2);
  const uv = groundGeo.attributes.uv;
  for (let i = 0; i < uv.count; i++) uv.setXY(i, uv.getX(i) * 12, uv.getY(i) * 8);
  kit.disposables.push(groundGeo);
  const ground = new Mesh(groundGeo, mat(kit, pal.ground));
  ground.receiveShadow = true;
  root.add(ground);
  const bedGeo = new RingGeometry(0.82, 1.18, 96, 1);
  bedGeo.rotateX(-Math.PI / 2);
  bedGeo.scale(A, 1, B);
  kit.disposables.push(bedGeo);
  const bed = new Mesh(bedGeo, mat(kit, pal.groundPrint));
  bed.position.y = 0.004;
  bed.receiveShadow = true;
  root.add(bed);

  // Rails: sleepers as small cards, two rails as thin strips of ink.
  const sleeperGeo = new BoxGeometry(0.11, 0.04, 0.5);
  kit.disposables.push(sleeperGeo);
  let t = 0;
  while (t < Math.PI * 2) {
    const p = trackPoint(t);
    const s = new Mesh(sleeperGeo, mat(kit, pal.edge));
    s.position.set(p.x, 0.02, p.z);
    s.lookAt(p.clone().add(new Vector3(-A * Math.sin(t), 0, B * Math.cos(t))));
    s.receiveShadow = true;
    root.add(s);
    t += 0.34 / trackSpeed(t);
  }
  for (const off of [-0.17, 0.17]) {
    const g = new RingGeometry(1 + off / B - 0.006, 1 + off / B + 0.006, 160, 1);
    g.rotateX(-Math.PI / 2);
    g.scale(A, 1, B);
    kit.disposables.push(g);
    const rail = new Mesh(g, mat(kit, pal.ink));
    rail.position.y = 0.05;
    root.add(rail);
  }

  // Back hills: three stepped sails.
  pal.hill.forEach((c, i) => {
    const m = card(kit, hillShape(12 - i * 2.5, 1.25 - i * 0.28, i), c, 0.06);
    hinge(m, new Vector3(1.2 + (i - 1) * 1.4, 0, -5.4 + i * 0.7));
  });

  // Trees: crossed cards, slotted at 90 degrees, in small mixed groups.
  const trees: [number, number, number][] = [
    [-4.2, -2.4, 0.7], [-3.7, -4.4, 0.8], [-0.5, -3.9, 0.55], [2.2, -3.8, 0.75], [4.0, -3.6, 0.6],
    [6.6, -2.8, 0.85], [7.4, -1.2, 0.6], [7.0, 2.2, 0.75], [6.2, 3.4, 0.6], [-1.2, -0.4, 0.5], [1.4, -0.9, 0.45],
  ];
  trees.forEach(([x, z, r], i) => {
    const g = new Group();
    const shape = treeShape(r, r * 0.9, i);
    const a = card(kit, shape, pal.leaf[i % 3]);
    const b = card(kit, shape, pal.leaf[(i + 1) % 3]);
    b.rotation.y = Math.PI / 2;
    // Each plane carries a printed inner crown and a few leaf motifs on both faces: a small paper collage.
    for (const [plane, k] of [[a, i + 1], [b, i + 2]] as const) {
      for (const side of [1, -1]) {
        const inner = card(kit, blobShape(r * 0.62, i + side), pal.leaf[k % 3], 0.012);
        inner.position.set(r * 0.08 * side, r * 1.95, 0.035 * side);
        plane.add(inner);
        for (let l = 0; l < 3; l++) {
          const leaf = card(kit, blobShape(r * 0.16, i * 3 + l), pal.leaf[(k + 1) % 3], 0.01);
          leaf.position.set((l - 1) * r * 0.42, r * (1.6 + 0.35 * (l % 2)), 0.045 * side);
          plane.add(leaf);
        }
      }
    }
    g.add(a, b);
    hinge(g, new Vector3(x, 0, z), (i * 0.7) % 1.2);
  });

  // Bushes: two layered cards facing the camera, in small groups between the bigger pieces.
  const bushes: [number, number][] = [[-3.4, -2.9], [0.4, -3.1], [3.6, -2.7], [5.9, 0.4], [2.4, 0.2], [-2.6, 0.5], [6.4, -1.9], [5.6, 2.9], [1.0, 3.4]];
  bushes.forEach(([x, z], i) => {
    const g = new Group();
    const back = card(kit, hillShape(0.9, 0.42, i), pal.leaf[(i + 2) % 3], 0.04);
    const front = card(kit, hillShape(0.7, 0.3, i + 3), pal.leaf[i % 3], 0.04);
    front.position.set(0.12, 0, 0.09);
    g.add(back, front);
    hinge(g, new Vector3(x, 0, z), (i % 3) * 0.2 - 0.2);
  });

  // ----- Models stop: a platform and a chat bubble on a post that lights up.
  const mT = STOP_T.models;
  const mAt = trackPoint(mT).add(outward(mT).multiplyScalar(1.15));
  const mGroup = new Group();
  mGroup.add(box(kit, 1.5, 0.1, 0.9, pal.cream));
  const post = box(kit, 0.07, 0.95, 0.07, pal.edge, false);
  post.position.set(0.35, 0.1, -0.15);
  mGroup.add(post);
  const bubble = card(kit, roundRect(1.05, 0.66, 0.2, -0.52, 0.18), pal.models, 0.06);
  const tailShape = new Shape();
  tailShape.moveTo(-0.3, 0.2);
  tailShape.lineTo(-0.06, 0.2);
  tailShape.lineTo(-0.34, 0.0);
  tailShape.lineTo(-0.3, 0.2);
  bubble.add(card(kit, tailShape, pal.models, 0.06));
  // Its own material so only this bubble glows.
  const bubbleMat = mat(kit, pal.models).clone();
  bubbleMat.onBeforeCompile = mat(kit, pal.models).onBeforeCompile;
  bubbleMat.customProgramCacheKey = () => 'paper-wrap';
  kit.disposables.push(bubbleMat);
  bubble.material = [bubbleMat, mat(kit, pal.edge)];
  bubble.position.set(0.35, 0.95, -0.15);
  [-0.22, 0, 0.22].forEach((x) => {
    const dot = card(kit, roundRect(0.11, 0.11, 0.055), pal.cream, 0.02);
    dot.position.set(x, 0.45, 0.045);
    bubble.add(dot);
  });
  mGroup.add(bubble);
  const bench = box(kit, 0.5, 0.08, 0.18, pal.models);
  bench.position.set(-0.35, 0.28, 0.1);
  for (const x of [-0.2, 0.2]) {
    const legB = box(kit, 0.05, 0.18, 0.14, pal.edge, false);
    legB.position.set(x, -0.18, 0);
    bench.add(legB);
  }
  mGroup.add(bench);
  const lampPost = box(kit, 0.05, 0.8, 0.05, pal.ink, false);
  lampPost.position.set(-0.62, 0.1, -0.25);
  const lamp = box(kit, 0.16, 0.14, 0.16, pal.cream);
  lamp.position.y = 0.8;
  lampPost.add(lamp);
  mGroup.add(lampPost);
  hinge(mGroup, mAt, Math.atan2(outward(mT).x, outward(mT).z));

  // ----- Containers yard (inside the loop, near the camera): a platform with paper crates.
  const cT = STOP_T.containers;
  const cAt = trackPoint(cT).add(outward(cT).multiplyScalar(-1.25));
  const cGroup = new Group();
  cGroup.add(box(kit, 2.1, 0.08, 0.95, pal.cream));
  const crateColors = [pal.containers, pal.cream, pal.containers, pal.containers];
  const crates = crateColors.map((c, i) => {
    const crate = box(kit, 0.42, 0.42, 0.42, c);
    for (const y of [0.09, 0.27]) {
      const strap = box(kit, 0.44, 0.05, 0.44, pal.edge, false);
      strap.position.y = y;
      crate.add(strap);
    }
    crate.position.set(-0.7 + i * 0.47, 0.08, i % 2 ? 0.12 : -0.12);
    cGroup.add(crate);
    return { mesh: crate, spring: new Spring(0, 0, 260, 16), delay: i * 0.09 };
  });
  // A little gantry crane over the yard, its hook swinging slowly.
  for (const x of [-1.0, 1.0]) {
    const leg = box(kit, 0.07, 1.25, 0.07, pal.containers);
    leg.position.set(x, 0.08, -0.4);
    cGroup.add(leg);
  }
  const beam = box(kit, 2.15, 0.1, 0.12, pal.containers);
  beam.position.set(0, 1.3, -0.4);
  cGroup.add(beam);
  const hook = new Group();
  hook.position.set(0.25, 1.3, -0.4);
  const rope = box(kit, 0.02, 0.45, 0.02, pal.ink, false);
  rope.position.y = -0.45;
  const hookBlock = box(kit, 0.12, 0.1, 0.12, pal.ink, false);
  hookBlock.position.y = -0.55;
  hook.add(rope, hookBlock);
  cGroup.add(hook);
  hinge(cGroup, cAt, 0);

  // ----- Runners station: a little folded house and a job card that gets stamped.
  const rT = STOP_T.runners;
  const rAt = trackPoint(rT).add(outward(rT).multiplyScalar(1.2));
  const rGroup = new Group();
  rGroup.add(box(kit, 1.6, 0.1, 1.0, pal.cream));
  const house = box(kit, 0.75, 0.55, 0.6, pal.cream);
  house.position.set(-0.35, 0.1, -0.1);
  rGroup.add(house);
  const door = card(kit, roundRect(0.17, 0.3, 0.06), pal.runners, 0.012);
  door.position.set(0.12, 0, 0.305);
  house.add(door);
  for (const x of [-0.2, -0.04]) {
    const win = card(kit, roundRect(0.12, 0.12, 0.02), pal.ink, 0.012);
    win.position.set(x - 0.02, 0.28, 0.305);
    house.add(win);
  }
  const pole = box(kit, 0.035, 0.9, 0.035, pal.ink, false);
  pole.position.set(0.7, 0.1, -0.35);
  const flagShape = new Shape();
  flagShape.moveTo(0, 0);
  flagShape.lineTo(0.32, -0.09);
  flagShape.lineTo(0, -0.2);
  flagShape.lineTo(0, 0);
  const flag = card(kit, flagShape, pal.runners, 0.012);
  flag.position.set(0.02, 0.88, 0);
  pole.add(flag);
  rGroup.add(pole);
  const roofShape = new Shape();
  roofShape.moveTo(-0.46, 0);
  roofShape.lineTo(0.46, 0);
  roofShape.lineTo(0, 0.36);
  roofShape.lineTo(-0.46, 0);
  const roof = card(kit, roofShape, pal.runners, 0.66);
  roof.position.set(-0.35, 0.65, -0.1);
  rGroup.add(roof);
  const job = card(kit, roundRect(0.5, 0.62, 0.05), pal.cream, 0.03);
  job.position.set(0.42, 0.1, 0.1);
  [0.44, 0.33, 0.22].forEach((y, i) => {
    const line = box(kit, i === 0 ? 0.3 : 0.22, 0.035, 0.01, pal.edge, false);
    line.position.set(-0.04, y, 0.02);
    job.add(line);
  });
  rGroup.add(job);
  const markPivot = new Group();
  markPivot.position.set(0.12, 0.08, 0.02);
  const mark = card(kit, roundRect(0.18, 0.18, 0.09), pal.runners, 0.012);
  markPivot.add(mark);
  job.add(markPivot);
  const markSpring = new Spring(0, 0, 220, 16);
  const stamp = new Group();
  const handle = new Mesh(new CylinderGeometry(0.05, 0.05, 0.28, 12), mat(kit, pal.runners));
  handle.position.y = 0.24;
  const pad = new Mesh(new CylinderGeometry(0.12, 0.12, 0.08, 16), mat(kit, pal.edge));
  kit.disposables.push(handle.geometry, pad.geometry);
  stamp.add(shadowed(handle), shadowed(pad));
  stamp.position.set(0.42 + 0.21, 0.5, 0.25);
  rGroup.add(stamp);
  const stampSpring = new Spring(1, 1, 300, 18);
  hinge(rGroup, rAt, Math.atan2(outward(rT).x, outward(rT).z));

  // ----- Train: an engine and three wagons, one cargo per product.
  const train: Group[] = [];
  const engine = new Group();
  engine.add(box(kit, 0.95, 0.42, 0.5, pal.cream));
  const cab = box(kit, 0.36, 0.34, 0.5, pal.ink);
  cab.position.set(-0.3, 0.42, 0);
  const chimney = box(kit, 0.13, 0.22, 0.13, pal.ink, false);
  chimney.position.set(0.3, 0.42, 0);
  engine.add(cab, chimney);
  for (const z of [0.256, -0.256]) {
    const win = card(kit, roundRect(0.18, 0.14, 0.04), pal.cream, 0.01);
    win.position.set(-0.3, 0.56, z);
    win.rotation.y = z > 0 ? 0 : Math.PI;
    engine.add(win);
  }
  const buffer = box(kit, 0.06, 0.12, 0.54, pal.models, false);
  buffer.position.set(0.5, 0.04, 0);
  engine.add(buffer);
  train.push(engine);
  const cargo: [string, (g: Group) => void][] = [
    [pal.models, (g) => {
      const b = card(kit, roundRect(0.5, 0.32, 0.1), pal.models, 0.2);
      b.position.y = 0.22;
      g.add(b);
    }],
    [pal.containers, (g) => {
      const c = box(kit, 0.38, 0.38, 0.38, pal.containers);
      c.position.y = 0.16;
      g.add(c);
    }],
    [pal.runners, (g) => {
      const j = card(kit, roundRect(0.32, 0.4, 0.04), pal.cream, 0.03);
      j.position.y = 0.16;
      j.rotation.y = Math.PI / 2;
      const m = card(kit, roundRect(0.14, 0.14, 0.07), pal.runners, 0.012);
      m.position.set(0, 0.1, 0.02);
      j.add(m);
      g.add(j);
    }],
  ];
  for (const [, fill] of cargo) {
    const wagon = new Group();
    wagon.add(box(kit, 0.75, 0.16, 0.46, pal.edge));
    fill(wagon);
    train.push(wagon);
  }
  const wheelGeo = new CylinderGeometry(0.09, 0.09, 0.52, 14);
  wheelGeo.rotateX(Math.PI / 2);
  kit.disposables.push(wheelGeo);
  for (const car of train) {
    for (const x of [-0.26, 0.26]) {
      const w = new Mesh(wheelGeo, mat(kit, pal.ink));
      w.position.set(x, 0.05, 0);
      for (const z of [0.262, -0.262]) {
        const hub = card(kit, roundRect(0.08, 0.08, 0.04, -0.04, -0.04), pal.cream, 0.01);
        hub.position.set(x, 0.05, z);
        hub.rotation.y = z > 0 ? 0 : Math.PI;
        car.add(hub);
      }
      car.add(w);
    }
    car.children.forEach((c) => (c.position.y += 0.06));
    shadowed(car);
    root.add(car);
  }

  // Chimney smoke: paper puffs fold up at the chimney, drift back and rise, then fold away.
  const puffs = [0, 1, 2, 3].map((i) => {
    const pivot = new Group();
    const puff = card(kit, blobShape(0.12 + i * 0.025, i), pal.cream, 0.02);
    puff.position.y = 0.12;
    pivot.add(puff);
    root.add(pivot);
    return { pivot, phase: i / 4 };
  });

  // Paper birds crossing above the back of the world, wings on folds.
  const birds = [0, 1, 2].map((i) => {
    const bird = new Group();
    const wingShape = new Shape();
    wingShape.moveTo(0, 0);
    wingShape.lineTo(0.12, 0);
    wingShape.lineTo(0.02, 0.26);
    wingShape.lineTo(0, 0);
    const wings = [1, -1].map((side) => {
      const fold = new Group();
      const w = card(kit, wingShape, pal.cream, 0.008);
      w.rotation.x = -Math.PI / 2;
      w.scale.z = side;
      fold.add(w);
      bird.add(fold);
      return { fold, side };
    });
    root.add(bird);
    return { bird, wings, offset: i * 0.55, lane: i };
  });

  // A fence along the back: posts and two rails.
  for (let x = -1.5; x <= 6.2; x += 0.55) {
    const postF = box(kit, 0.06, 0.38, 0.06, pal.edge, false);
    postF.position.set(x, 0, -4.75);
    root.add(postF);
  }
  for (const y of [0.14, 0.3]) {
    const railF = box(kit, 7.8, 0.04, 0.03, pal.cream);
    railF.position.set(2.35, y, -4.75);
    root.add(railF);
  }

  // Flowers: small printed dots in the product colours near the bushes.
  [[0.6, -2.8], [3.9, -2.4], [6.1, 0.8], [1.4, 3.1]].forEach(([x, z], i) => {
    [0, 1, 2].forEach((k) => {
      const f = new Mesh(new CylinderGeometry(0.05, 0.05, 0.03, 8), mat(kit, [pal.models, pal.cream, pal.containers][(i + k) % 3]));
      kit.disposables.push(f.geometry);
      f.position.set(x + k * 0.13, 0.02, z + (k % 2) * 0.1);
      root.add(shadowed(f));
    });
  });

  const glow: World['glow'] = {
    models: {
      spring: new Spring(0, 0, 120, 14),
      apply: (x) => {
        bubbleMat.emissive.set(pal.models);
        bubbleMat.emissiveIntensity = 0.45 * Math.max(0, x);
        bubble.rotation.z = 0.06 * Math.sin(x * Math.PI);
      },
    },
    containers: { spring: new Spring(0, 0, 120, 14), apply: () => {} },
    runners: { spring: new Spring(0, 0, 120, 14), apply: () => {} },
  };

  let head = STOP_T.containers - 0.9; // the still and the live scene start from the same frame
  const speed = new Spring(1.1, 1.1, 6, 5); // world units per second, critically damped-ish
  let cratesFired = -1;
  let stampFired = -1;

  const place = () => {
    let tt = head;
    train.forEach((car, i) => {
      if (i > 0) tt -= 0.88 / trackSpeed(tt);
      const p = trackPoint(tt);
      car.position.set(p.x, 0, p.z);
      car.rotation.y = Math.atan2(-B * Math.cos(tt), -A * Math.sin(tt)); // local +x faces the direction of travel
    });
  };
  place();
  // The copy sits over the left of the frame: the world lives in the right part, the left stays plain paper.
  root.scale.setScalar(0.68);
  root.position.x = 2.5;

  return {
    root,
    hinges,
    train,
    glow,
    update(dt, time, active) {
      // Slow down through the active stop, then roll on.
      const gap = Math.atan2(Math.sin(STOP_T[active] - head), Math.cos(STOP_T[active] - head));
      const near = Math.abs(gap) < 0.45;
      speed.target = near ? 0.35 : 1.1;
      speed.step(dt);
      head += (speed.x * dt) / trackSpeed(head);
      place();

      for (const id of ORDER) {
        const g = glow[id];
        g.spring.target = id === active ? 1 : 0;
        g.apply(g.spring.step(dt));
      }
      // Containers: the crates hop in turn while the train is in the yard.
      if (active === 'containers' && near && time - cratesFired > 1.6) {
        cratesFired = time;
        crates.forEach((c) => {
          c.spring.v = 0;
          setTimeout(() => (c.spring.v = 3.2), c.delay * 1000);
        });
      }
      crates.forEach((c) => (c.mesh.position.y = 0.08 + Math.max(0, c.spring.step(dt)) * 0.25));
      // Runners: the stamp comes down and leaves a mark on the job card.
      if (active === 'runners' && near && time - stampFired > 2.4) {
        stampFired = time;
        stampSpring.target = 0;
        markSpring.x = 0;
        markSpring.target = 0;
        setTimeout(() => {
          stampSpring.target = 1;
          markSpring.target = 1;
        }, 260);
      }
      stamp.position.y = 0.16 + stampSpring.step(dt) * 0.34;
      markPivot.rotation.x = (1 - Math.min(1.1, markSpring.step(dt))) * (Math.PI / 2);
      mark.visible = markSpring.x > 0.02;
      // Smoke follows the engine's chimney.
      const top = new Vector3(0.3, 0.75, 0);
      engine.localToWorld(top);
      root.worldToLocal(top);
      for (const p of puffs) {
        p.phase = (p.phase + dt * 0.45) % 1;
        p.pivot.position.set(top.x, top.y + p.phase * 0.9, top.z);
        p.pivot.rotation.y = engine.rotation.y;
        p.pivot.children[0].position.x = -p.phase * 0.5;
        // Fold up quickly at the start, fold away at the end: paper turns on a crease, it never fades.
        const open = Math.min(1, p.phase * 8, (1 - p.phase) * 5);
        p.pivot.rotation.x = (1 - open) * (Math.PI / 2);
      }
      for (const b of birds) {
        const u = ((time * 0.05 + b.offset) % 1.4) - 0.2;
        b.bird.position.set(-3 + u * 11, 2.4 + b.lane * 0.3 + Math.sin(time * 1.3 + b.lane) * 0.08, -3.2 - b.lane * 0.6);
        b.bird.rotation.y = 0;
        const flap = Math.sin(time * 6 + b.lane * 2) * 0.5;
        for (const w of b.wings) w.fold.rotation.x = w.side * flap;
      }
      hook.rotation.z = Math.sin(time * 0.9) * 0.08;
      // Hinges settle with their springs; the models bubble bobs once when it lights.
      for (const h of hinges) h.pivot.rotation.x = (-Math.PI / 2 + 0.01) * (1 - h.spring.step(dt));
    },
  };
}

export function createPaperScene(canvas: HTMLCanvasElement, initial: ProductId = 'containers'): PaperScene {
  const renderer = new WebGLRenderer({ canvas, antialias: true, alpha: true, preserveDrawingBuffer: false });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio, 1.75));
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = PCFShadowMap;
  renderer.toneMapping = NoToneMapping;
  renderer.outputColorSpace = SRGBColorSpace;

  const scene = new Scene();
  // A long lens looking down into the world.
  const camera = new PerspectiveCamera(28, 16 / 9, 1, 80);
  camera.position.set(0.4, 10.2, 9.6);
  camera.lookAt(0, 0, -0.1);

  const key = new DirectionalLight('#ffffff', 2.4);
  key.position.set(-7, 9, 6);
  key.castShadow = true;
  key.shadow.mapSize.set(1024, 1024);
  Object.assign(key.shadow.camera, { left: -10, right: 10, top: 8, bottom: -8, near: 1, far: 30 });
  key.shadow.bias = -0.0006;
  key.shadow.normalBias = 0.02;
  key.shadow.radius = 4;
  const fill = new HemisphereLight('#ffffff', '#000000', 1.2);
  scene.add(key, fill);

  let kit: Kit | null = null;
  let world: World | null = null;
  let active: ProductId = initial;

  const build = () => {
    if (world) scene.remove(world.root);
    if (kit) {
      kit.disposables.forEach((d) => d.dispose());
      kit.mats.forEach((m) => m.dispose());
      kit.lines.forEach((m) => m.dispose());
      kit.paper.dispose();
    }
    const pal = palette();
    kit = { pal, paper: paperTexture('#ffffff', 7), mats: new Map(), lines: new Map(), disposables: [] };
    key.color.set(pal.key);
    // Shadows are lit by the sky and the world's own shade colour, never grey.
    fill.color.set(pal.sky);
    fill.groundColor.set(pal.shade);
    fill.intensity = document.documentElement.classList.contains('dark') ? 1.25 : 1.35;
    key.intensity = document.documentElement.classList.contains('dark') ? 2.0 : 2.2;
    world = buildWorld(kit);
    scene.add(world.root);
    world.update(0, 0, active);
  };
  build();

  const resize = (w: number, h: number) => {
    renderer.setSize(w, h, false);
    camera.aspect = w / h;
    camera.updateProjectionMatrix();
  };
  const fit = () => {
    const r = canvas.getBoundingClientRect();
    if (r.width > 0 && r.height > 0) resize(Math.round(r.width), Math.round(r.height));
  };
  const ro = new ResizeObserver(fit);
  ro.observe(canvas);
  fit();

  let raf = 0;
  let last = 0;
  let time = 0;
  const frame = (now: number) => {
    const dt = Math.min(0.05, last ? (now - last) / 1000 : 0);
    last = now;
    time += dt;
    world!.update(dt, time, active);
    renderer.render(scene, camera);
    raf = requestAnimationFrame(frame);
  };

  return {
    setProduct(id) {
      active = id;
    },
    setTheme: build,
    start() {
      if (raf) return;
      last = 0;
      raf = requestAnimationFrame(frame);
    },
    stop() {
      cancelAnimationFrame(raf);
      raf = 0;
    },
    still(width, height) {
      resize(width, height);
      renderer.render(scene, camera);
      const url = canvas.toDataURL('image/webp', 0.86);
      fit();
      return url;
    },
    dispose() {
      cancelAnimationFrame(raf);
      ro.disconnect();
      kit?.disposables.forEach((d) => d.dispose());
      kit?.mats.forEach((m) => m.dispose());
      kit?.lines.forEach((m) => m.dispose());
      kit?.paper.dispose();
      renderer.dispose();
    },
  };
}
