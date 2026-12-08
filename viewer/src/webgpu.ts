import * as THREE from 'three/webgpu';
import {
  pass,
  mrt,
  output,
  emissive,
  normalView,
  diffuseColor,
  vec4,
  uniform,
} from 'three/tsl';
import { ssgi } from 'three/examples/jsm/tsl/display/SSGINode.js';
import { ao as gtao } from 'three/examples/jsm/tsl/display/GTAONode.js';
import { denoise } from 'three/examples/jsm/tsl/display/DenoiseNode.js';
import { fxaa } from 'three/examples/jsm/tsl/display/FXAANode.js';
import { bloom } from 'three/examples/jsm/tsl/display/BloomNode.js';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { DRACOLoader } from 'three/examples/jsm/loaders/DRACOLoader.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import { mergeGeometries } from 'three/examples/jsm/utils/BufferGeometryUtils.js';
import { MeshBVH } from 'three-mesh-bvh';
import './style.css';

interface MiraiLightMeta {
  handle?: number;
  instanceGroup?: string;
  name: string;
  shape?: string;
  pos: [number, number, number];
  dir?: [number, number, number];
  width?: number;
  height?: number;
  coneAngle?: number;
  rgb: [number, number, number];
  intensity: number;
  visible?: boolean;
  bloom?: boolean;
}

interface MiraiMetadata {
  bboxMin?: [number, number, number];
  bboxMax?: [number, number, number];
  emissiveMaterials?: string[];
  materialPresets?: {
    glass?: string[];
    chrome?: string[];
  };
  lights?: MiraiLightMeta[];
}

interface LightSetControl {
  id: string;
  label: string;
  lights: THREE.SpotLight[];
  emitters: THREE.Object3D[];
  sprites: THREE.Sprite[];
  baseIntensity: number;
  baseConeDeg: number;
}

async function initWebGPUViewer() {
  const container = document.getElementById('canvas-container')!;
  const sceneNameEl = document.getElementById('scene-name')!;
  const sceneStatsEl = document.getElementById('scene-stats')!;
  const dropOverlay = document.getElementById('drop-overlay')!;
  const loadingOverlay = document.getElementById('loading-overlay')!;
  const loadingText = document.getElementById('loading-text')!;
  const settingsPanel = document.getElementById('settings-panel')!;
  const btnSettings = document.getElementById('btn-toggle-settings')!;
  const lightsPanel = document.getElementById('lights-panel')!;
  const lightsSetsList = document.getElementById('lights-sets-list')!;
  const btnLights = document.getElementById('btn-toggle-lights')!;

  let currentStreakCount = 4;
  let currentGlareSize = 1.0;
  let activeLightSets: LightSetControl[] = [];
  let streakTexture: THREE.CanvasTexture | null = null;

  function createStreakTexture(rays: number): THREE.CanvasTexture {
    const size = 256;
    const canvas = document.createElement('canvas');
    canvas.width = size;
    canvas.height = size;
    const ctx = canvas.getContext('2d')!;
    const cx = size / 2;
    const cy = size / 2;

    // Halo central suave
    const grad = ctx.createRadialGradient(cx, cy, 0, cx, cy, cx * 0.45);
    grad.addColorStop(0, 'rgba(255,255,255,0.95)');
    grad.addColorStop(0.25, 'rgba(255,255,255,0.45)');
    grad.addColorStop(1, 'rgba(255,255,255,0.0)');
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, size, size);

    // Raios ópticos estilo Corona Bloom & Glare (Streaks)
    if (rays >= 2) {
      const halfRays = Math.floor(rays / 2);
      ctx.save();
      ctx.translate(cx, cy);
      for (let i = 0; i < halfRays; i++) {
        ctx.save();
        ctx.rotate((Math.PI * i) / halfRays + Math.PI / 12);
        const rayGrad = ctx.createLinearGradient(-cx, 0, cx, 0);
        rayGrad.addColorStop(0, 'rgba(255,255,255,0)');
        rayGrad.addColorStop(0.42, 'rgba(255,255,255,0.22)');
        rayGrad.addColorStop(0.5, 'rgba(255,255,255,0.85)');
        rayGrad.addColorStop(0.58, 'rgba(255,255,255,0.22)');
        rayGrad.addColorStop(1, 'rgba(255,255,255,0)');
        ctx.fillStyle = rayGrad;
        ctx.fillRect(-cx, -2.2, size, 4.4);
        ctx.restore();
      }
      ctx.restore();
    }

    const tex = new THREE.CanvasTexture(canvas);
    tex.colorSpace = THREE.SRGBColorSpace;
    tex.needsUpdate = true;
    return tex;
  }

  streakTexture = createStreakTexture(currentStreakCount);

  const renderer = new THREE.WebGPURenderer({ antialias: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
  renderer.setSize(window.innerWidth, window.innerHeight);
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.0;
  renderer.shadowMap.enabled = true;
  container.appendChild(renderer.domElement);

  function bakeStaticShadows() {
    sunLight.shadow.autoUpdate = false;
    sunLight.shadow.needsUpdate = true;
    activeLightSets.forEach((set) => {
      set.lights.forEach((l) => {
        if (l.castShadow) {
          l.shadow.autoUpdate = false;
          l.shadow.needsUpdate = true;
        }
      });
    });
  }

  await renderer.init();
  const isWebGPU = (renderer.backend as { isWebGPUBackend?: boolean })?.isWebGPUBackend === true;
  sceneNameEl.textContent = isWebGPU
    ? 'WebGPU Nativo Ativo (Arraste .glb + .json)'
    : 'WebGL2 Fallback (WebGPU indisponível)';

  const scene = new THREE.Scene();
  scene.background = new THREE.Color(0x0f131b);

  const pmrem = new THREE.PMREMGenerator(renderer);
  scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
  scene.environmentIntensity = 0.7;
  pmrem.dispose();

  const camera = new THREE.PerspectiveCamera(55, window.innerWidth / window.innerHeight, 0.05, 500);
  camera.position.set(4.5, 2.2, 5.5);

  const orbit = new OrbitControls(camera, renderer.domElement);
  orbit.enableDamping = true;
  orbit.dampingFactor = 0.06;
  orbit.target.set(0, 1.3, 0);

  // Studio Lights
  const sunLight = new THREE.DirectionalLight(0xfff7ed, 1.4);
  sunLight.position.set(8, 12, 8);
  sunLight.castShadow = true;
  sunLight.shadow.mapSize.set(2048, 2048);
  sunLight.shadow.bias = -0.0004;
  scene.add(sunLight);
  scene.add(sunLight.target);

  const hemiLight = new THREE.HemisphereLight(0xe2ecff, 0x1c2230, 0.45);
  scene.add(hemiLight);

  const metadataLightsGroup = new THREE.Group();
  scene.add(metadataLightsGroup);

  // TSL Post-Processing: MRT (Color + Diffuse + Normal + Emissive) -> GTAO + SSGI -> Bloom CONFINADO ao canal emissive!
  const postProcessing = new THREE.PostProcessing(renderer);
  const scenePass = pass(scene, camera);
  scenePass.setMRT(
    mrt({
      output: output,
      diffuseColor: diffuseColor,
      normal: normalView,
      emissive: emissive,
    })
  );

  const scenePassColor = scenePass.getTextureNode('output');
  const scenePassDiffuse = scenePass.getTextureNode('diffuseColor');
  const scenePassDepth = scenePass.getTextureNode('depth');
  const scenePassNormal = scenePass.getTextureNode('normal');
  const scenePassEmissive = scenePass.getTextureNode('emissive');

  // 1. Multi-Scale GTAO (4 camadas simultâneas: 1-15cm, 15-35cm, 35-80cm, 80-160cm) com +25% qualidade (16 samples/camada)
  const gtao1 = gtao(scenePassDepth, scenePassNormal, camera);
  gtao1.samples.value = 16;
  gtao1.radius.value = 0.08; // Layer 1: 1-15 cm (contato fino)

  const gtao2 = gtao(scenePassDepth, scenePassNormal, camera);
  gtao2.samples.value = 16;
  gtao2.radius.value = 0.25; // Layer 2: 15-35 cm (mobiliário)

  const gtao3 = gtao(scenePassDepth, scenePassNormal, camera);
  gtao3.samples.value = 16;
  gtao3.radius.value = 0.60; // Layer 3: 35-80 cm (quinas e volume amplo)

  const gtao4 = gtao(scenePassDepth, scenePassNormal, camera);
  gtao4.samples.value = 16;
  gtao4.radius.value = 1.20; // Layer 4: 80-160 cm (profundidade geral do ambiente)

  const ao1Int = uniform(1.85);
  const ao2Int = uniform(1.55);
  const ao3Int = uniform(1.25);
  const ao4Int = uniform(1.00);

  const combinedAO = (gtao1.getTextureNode() as unknown as ReturnType<typeof vec4>).r.pow(ao1Int)
    .mul((gtao2.getTextureNode() as unknown as ReturnType<typeof vec4>).r.pow(ao2Int))
    .mul((gtao3.getTextureNode() as unknown as ReturnType<typeof vec4>).r.pow(ao3Int))
    .mul((gtao4.getTextureNode() as unknown as ReturnType<typeof vec4>).r.pow(ao4Int));

  const denoisedAO = denoise(vec4(combinedAO, combinedAO, combinedAO, 1.0), scenePassDepth, scenePassNormal, camera);
  denoisedAO.radius.value = 6;
  denoisedAO.lumaPhi.value = 5;
  denoisedAO.depthPhi.value = 5;
  denoisedAO.normalPhi.value = 5;

  // 2. SSGI para rebatimento de cor (GI) + Denoiser espacial
  const giPass = ssgi(scenePassColor, scenePassDepth, scenePassNormal, camera);
  giPass.sliceCount.value = 3;
  giPass.stepCount.value = 12;
  giPass.useTemporalFiltering = false;

  const denoisedGI = denoise(giPass, scenePassDepth, scenePassNormal, camera) as unknown as ReturnType<typeof vec4>;
  const denoisedAOVec = denoisedAO as unknown as ReturnType<typeof vec4>;

  const giIntensity = uniform(1.2);
  const gi = denoisedGI.rgb.mul(giIntensity);

  // Restrição: objetos transparentes/vidro (alpha < 0.95) não recebem escurecimento de AO
  const aoFactor = scenePassColor.a.lessThan(0.95).select(1.0, denoisedAOVec.r);

  const composite = vec4(
    scenePassColor.rgb.mul(aoFactor).add(scenePassDiffuse.rgb.mul(gi)),
    scenePassColor.a
  );

  // Bloom 100% CONFINADO ao canal emissive (apenas LightMtl e luzes visíveis — ZERO vazamento no balcão/paredes!)
  const bloomNode = bloom(scenePassEmissive, 0.45, 0.45, 0.05);
  const withBloom = composite.add(bloomNode);

  // FXAA sem jitter de câmera (imagem totalmente firme e limpa)
  postProcessing.outputNode = fxaa(withBloom);

  // GLTF + Draco
  const loader = new GLTFLoader();
  const draco = new DRACOLoader();
  draco.setDecoderPath('https://www.gstatic.com/draco/versioned/decoders/1.5.7/');
  loader.setDRACOLoader(draco);

  let currentRoot: THREE.Object3D | null = null;

  function setRoot(root: THREE.Object3D, label: string) {
    if (currentRoot) scene.remove(currentRoot);
    currentRoot = root;
    scene.add(root);
    sceneNameEl.textContent = `${label} · ${isWebGPU ? 'WebGPU' : 'WebGL2'}`;

    const box = new THREE.Box3().setFromObject(root);
    if (!box.isEmpty()) {
      const size = box.getSize(new THREE.Vector3());
      const center = box.getCenter(new THREE.Vector3());
      const maxDim = Math.max(size.x, size.y, size.z, 2);
      const dist = maxDim * 1.35;
      camera.position.set(center.x + dist * 0.65, center.y + dist * 0.45, center.z + dist * 0.75);
      orbit.target.copy(center);
      orbit.update();

      sunLight.position.set(center.x + maxDim * 0.9, center.y + maxDim * 1.4, center.z + maxDim * 0.8);
      sunLight.target.position.copy(center);
      sunLight.target.updateMatrixWorld();
      const half = maxDim * 0.85;
      sunLight.shadow.camera.left = -half;
      sunLight.shadow.camera.right = half;
      sunLight.shadow.camera.top = half;
      sunLight.shadow.camera.bottom = -half;
      sunLight.shadow.camera.updateProjectionMatrix();
      bakeStaticShadows();
    }

    let meshes = 0;
    let tris = 0;
    root.traverse((o) => {
      if ((o as THREE.Mesh).isMesh) {
        meshes++;
        const g = (o as THREE.Mesh).geometry;
        tris += g.index ? g.index.count / 3 : (g.attributes.position?.count ?? 0) / 3;
      }
    });
    sceneStatsEl.innerHTML = `Malhas: <strong>${meshes}</strong> · Triângulos: <strong>${Math.round(tris).toLocaleString('pt-BR')}</strong>`;
  }

  function applyNativeMaterialPresets(root: THREE.Object3D, presets?: MiraiMetadata['materialPresets']) {
    const glassSet = new Set((presets?.glass ?? []).map((n) => n.toLowerCase()));
    const chromeSet = new Set((presets?.chrome ?? []).map((n) => n.toLowerCase()));

    // Vidro CRISTAL (sem véu branco leitoso): difuso escuro + opacidade baixa + clearcoat/reflexo forte
    const nativeGlass = new THREE.MeshPhysicalMaterial({
      name: 'Mirai_Native_Glass',
      color: 0x0a141c,
      roughness: 0.02,
      metalness: 0.08,
      transparent: true,
      opacity: 0.14,
      clearcoat: 1.0,
      clearcoatRoughness: 0.01,
      reflectivity: 1.0,
      envMapIntensity: 3.0,
      side: THREE.DoubleSide,
      depthWrite: true, // Evita herdar o AO escuro dos objetos abaixo do vidro!
    });

    const nativeChrome = new THREE.MeshPhysicalMaterial({
      name: 'Mirai_Native_Chrome',
      color: 0xf2f5f8,
      roughness: 0.05,
      metalness: 1.0,
      envMapIntensity: 2.6,
      clearcoat: 1.0,
      clearcoatRoughness: 0.03,
    });

    let glassCount = 0;
    let chromeCount = 0;

    root.traverse((obj) => {
      if (!(obj as THREE.Mesh).isMesh) return;
      const mesh = obj as THREE.Mesh;
      const replaceMat = (m: THREE.Material): THREE.Material => {
        const low = (m.name || '').toLowerCase();
        const phys = m as THREE.MeshPhysicalMaterial;
        const isGlass =
          glassSet.has(low) ||
          low.includes('vidro') ||
          low.includes('glass') ||
          (typeof phys.transmission === 'number' && phys.transmission > 0.2);

        if (isGlass) {
          glassCount++;
          return nativeGlass;
        }

        const isChrome =
          chromeSet.has(low) ||
          low.includes('crom') ||
          low.includes('chrom') ||
          low.includes('inox') ||
          (typeof phys.metalness === 'number' && phys.metalness >= 0.85 && typeof phys.roughness === 'number' && phys.roughness <= 0.35);

        if (isChrome) {
          chromeCount++;
          return nativeChrome;
        }

        // Carpetes, tapetes e tecidos foscos: zera specularIntensity para eliminar 100% dos reflexos de luzes!
        const isMatteFabric =
          low.includes('carpet') ||
          low.includes('tapete') ||
          low.includes('tecido') ||
          low.includes('fabric') ||
          (typeof phys.roughness === 'number' && phys.roughness >= 0.88 && (phys.metalness ?? 0) < 0.1);

        if (isMatteFabric && (m as THREE.MeshStandardMaterial).isMeshStandardMaterial) {
          const std = m as THREE.MeshStandardMaterial;
          const mattePhys = new THREE.MeshPhysicalMaterial({
            name: std.name,
            color: std.color.clone(),
            map: std.map,
            normalMap: std.normalMap,
            normalScale: std.normalScale.clone(),
            roughness: 1.0,
            metalness: 0.0,
            specularIntensity: 0.0, // Elimina 100% do brilho especular das luzes no carpete!
            envMapIntensity: 0.15,
          });
          return mattePhys;
        }
        return m;
      };

      if (Array.isArray(mesh.material)) {
        mesh.material = mesh.material.map(replaceMat);
      } else if (mesh.material) {
        mesh.material = replaceMat(mesh.material);
      }
    });

    console.log(`[Mirai360 WebGPU] Materiais nativos aplicados -> Vidro: ${glassCount}, Cromado: ${chromeCount}`);
  }

  function renderLightSetsUI() {
    lightsSetsList.innerHTML = '';
    if (activeLightSets.length === 0) {
      lightsPanel.hidden = true;
      btnLights.classList.remove('active');
      return;
    }

    lightsPanel.hidden = false;
    btnLights.classList.add('active');

    activeLightSets.forEach((set) => {
      const card = document.createElement('div');
      card.style.cssText = 'padding:10px; border-radius:8px; border:1px solid rgba(255,255,255,0.1); background:rgba(255,255,255,0.04);';

      const header = document.createElement('label');
      header.style.cssText = 'display:flex; align-items:center; justify-content:space-between; font-size:12px; font-weight:600; margin-bottom:8px; cursor:pointer;';
      const title = document.createElement('span');
      const isHiddenLight = set.emitters.length === 0;
      title.textContent = `${set.label} (${set.lights.length})${isHiddenLight ? ' · invisível' : ''}`;
      const toggle = document.createElement('input');
      toggle.type = 'checkbox';
      toggle.checked = true;
      toggle.addEventListener('change', () => {
        const on = toggle.checked;
        set.lights.forEach((l) => (l.visible = on));
        set.emitters.forEach((e) => (e.visible = on));
        set.sprites.forEach((s) => (s.visible = on));
        bakeStaticShadows();
      });
      header.appendChild(title);
      header.appendChild(toggle);
      card.appendChild(header);

      // Slider Intensidade
      const rowInt = document.createElement('label');
      rowInt.className = 'control-row';
      rowInt.style.marginBottom = '8px';
      const valInt = document.createElement('strong');
      valInt.textContent = set.baseIntensity.toFixed(1);
      const spanInt = document.createElement('span');
      spanInt.append('Intensidade ', valInt);
      const inpInt = document.createElement('input');
      inpInt.type = 'range';
      inpInt.min = '0';
      inpInt.max = String(Math.max(40, set.baseIntensity * 4));
      inpInt.step = '0.5';
      inpInt.value = String(set.baseIntensity);
      inpInt.addEventListener('input', () => {
        const v = parseFloat(inpInt.value);
        valInt.textContent = v.toFixed(1);
        set.lights.forEach((l) => (l.intensity = v));
      });
      rowInt.appendChild(spanInt);
      rowInt.appendChild(inpInt);
      card.appendChild(rowInt);

      // Slider Cone Angle
      const rowCone = document.createElement('label');
      rowCone.className = 'control-row';
      rowCone.style.marginBottom = '0';
      const valCone = document.createElement('strong');
      valCone.textContent = `${Math.round(set.baseConeDeg)}°`;
      const spanCone = document.createElement('span');
      spanCone.append('Cone Angle ', valCone);
      const inpCone = document.createElement('input');
      inpCone.type = 'range';
      inpCone.min = '10';
      inpCone.max = '85';
      inpCone.step = '1';
      inpCone.value = String(Math.round(set.baseConeDeg));
      inpCone.addEventListener('input', () => {
        const deg = parseFloat(inpCone.value);
        valCone.textContent = `${Math.round(deg)}°`;
        const rad = THREE.MathUtils.degToRad(deg);
        set.lights.forEach((l) => (l.angle = rad));
        bakeStaticShadows();
      });
      rowCone.appendChild(spanCone);
      rowCone.appendChild(inpCone);
      card.appendChild(rowCone);

      lightsSetsList.appendChild(card);
    });
  }

  function applyMetadata(meta: MiraiMetadata) {
    if (currentRoot && meta.materialPresets) {
      applyNativeMaterialPresets(currentRoot, meta.materialPresets);
    }
    while (metadataLightsGroup.children.length > 0) {
      metadataLightsGroup.remove(metadataLightsGroup.children[0]);
    }
    activeLightSets = [];
    if (!meta.lights || !currentRoot) {
      renderLightSetsUI();
      return;
    }

    let scale = 0.01;
    if (meta.bboxMin && meta.bboxMax) {
      const glbBox = new THREE.Box3().setFromObject(currentRoot);
      const glbSize = glbBox.getSize(new THREE.Vector3());
      const maxSpan = Math.max(
        Math.abs(meta.bboxMax[0] - meta.bboxMin[0]),
        Math.abs(meta.bboxMax[1] - meta.bboxMin[1]),
        Math.abs(meta.bboxMax[2] - meta.bboxMin[2])
      );
      const glbSpan = Math.max(glbSize.x, glbSize.y, glbSize.z);
      if (maxSpan > 0.0001 && glbSpan > 0.0001) scale = glbSpan / maxSpan;
    }

    const setMap = new Map<string, LightSetControl>();
    const MAX_SHADOW_SPOTS = 12; // Limite seguro de shadow maps simultâneos em WebGPU
    let shadowCount = 0;

    meta.lights.forEach((l) => {
      const groupId = l.instanceGroup || `Unique_${l.name}`;
      const col = new THREE.Color(l.rgb[0] / 255, l.rgb[1] / 255, l.rgb[2] / 255);
      const pos = new THREE.Vector3(l.pos[0] * scale, l.pos[2] * scale, -l.pos[1] * scale);
      const dir = l.dir
        ? new THREE.Vector3(l.dir[0], l.dir[2], -l.dir[1]).normalize()
        : new THREE.Vector3(0, -1, 0);

      const coneDeg = Math.min(Math.max(l.coneAngle ?? 55, 10), 85);
      const baseInt = Math.min(Math.max(l.intensity * 0.25, 1.5), 25);

      const spot = new THREE.SpotLight(col, baseInt, 22, THREE.MathUtils.degToRad(coneDeg), 0.55, 1.6);
      spot.position.copy(pos);
      spot.target.position.copy(pos).add(dir.clone().multiplyScalar(3.0));
      if (shadowCount < MAX_SHADOW_SPOTS) {
        spot.castShadow = true;
        spot.shadow.mapSize.set(1024, 1024);
        spot.shadow.bias = -0.0005;
        spot.shadow.normalBias = 0.02;
        spot.shadow.radius = 3;
        shadowCount++;
      }
      metadataLightsGroup.add(spot);
      metadataLightsGroup.add(spot.target);

      let setCtrl = setMap.get(groupId);
      if (!setCtrl) {
        setCtrl = {
          id: groupId,
          label: l.name.replace(/_\d+$/, ''),
          lights: [],
          emitters: [],
          sprites: [],
          baseIntensity: baseInt,
          baseConeDeg: coneDeg,
        };
        setMap.set(groupId, setCtrl);
      }
      setCtrl.lights.push(spot);

      // Emissor visual (entra no canal emissive -> Bloom confinado) + Glare Streaks SOMENTE se a luz for visível!
      if (l.visible !== false && l.bloom !== false) {
        const w = Math.min(Math.max((l.width ?? 12) * scale, 0.04), 0.45);
        const h = Math.min(Math.max((l.height ?? 12) * scale, 0.04), 0.45);
        const geom =
          l.shape === 'rectangle'
            ? new THREE.PlaneGeometry(w, h)
            : new THREE.CircleGeometry(w * 0.5, 16);

        const emMat = new THREE.MeshStandardMaterial({
          color: col,
          emissive: col,
          emissiveIntensity: 2.0,
          roughness: 0.2,
          side: THREE.DoubleSide,
        });
        const fixture = new THREE.Mesh(geom, emMat);
        fixture.position.copy(pos);
        fixture.lookAt(pos.clone().add(dir));
        metadataLightsGroup.add(fixture);
        setCtrl.emitters.push(fixture);

        // Corona-style Glare Streak Sprite (100% confinado às luzes visíveis!)
        if (streakTexture) {
          const spMat = new THREE.SpriteMaterial({
            map: streakTexture,
            color: col,
            transparent: true,
            blending: THREE.AdditiveBlending,
            depthWrite: false,
            opacity: 0.85,
          });
          const sprite = new THREE.Sprite(spMat);
          sprite.position.copy(pos);
          const sScale = Math.max(w, 0.12) * 3.8 * currentGlareSize;
          sprite.scale.set(sScale, sScale, 1);
          metadataLightsGroup.add(sprite);
          setCtrl.sprites.push(sprite);
        }
      }
    });

    activeLightSets = Array.from(setMap.values());
    renderLightSetsUI();
    bakeStaticShadows();
  }

  function loadFiles(files: FileList | File[]) {
    const arr = Array.from(files);
    const glb = arr.find((f) => f.name.toLowerCase().endsWith('.glb') || f.name.toLowerCase().endsWith('.gltf'));
    const json = arr.find((f) => f.name.toLowerCase().endsWith('.json'));

    if (glb) {
      loadingText.textContent = `Carregando ${glb.name}...`;
      loadingOverlay.hidden = false;
      const url = URL.createObjectURL(glb);
      loader.load(
        url,
        (gltf) => {
          URL.revokeObjectURL(url);
          gltf.scene.traverse((o) => {
            if ((o as THREE.Mesh).isMesh) {
              o.castShadow = true;
              o.receiveShadow = true;
            }
          });
          setRoot(gltf.scene, glb.name);
          applyNativeMaterialPresets(gltf.scene);
          if (json) json.text().then((t) => applyMetadata(JSON.parse(t) as MiraiMetadata));
          loadingOverlay.hidden = true;
        },
        undefined,
        () => {
          URL.revokeObjectURL(url);
          loadingOverlay.hidden = true;
        }
      );
    } else if (json) {
      json.text().then((t) => applyMetadata(JSON.parse(t) as MiraiMetadata));
    }
  }

  // Demo scene
  const demo = new THREE.Group();
  const floor = new THREE.Mesh(
    new THREE.PlaneGeometry(10, 10),
    new THREE.MeshStandardMaterial({ color: 0x323846, roughness: 0.45 })
  );
  floor.rotation.x = -Math.PI / 2;
  floor.receiveShadow = true;
  demo.add(floor);

  const wall = new THREE.Mesh(
    new THREE.BoxGeometry(8, 3.2, 0.2),
    new THREE.MeshStandardMaterial({ color: 0xe2e8f0, roughness: 0.85 })
  );
  wall.position.set(0, 1.6, -3.5);
  wall.receiveShadow = true;
  demo.add(wall);

  const redAccent = new THREE.Mesh(
    new THREE.BoxGeometry(1.6, 2.0, 1.6),
    new THREE.MeshStandardMaterial({ color: 0x0ea5e9, roughness: 0.35 })
  );
  redAccent.position.set(-1.5, 1.0, -1.5);
  redAccent.castShadow = true;
  redAccent.receiveShadow = true;
  demo.add(redAccent);

  const box2 = new THREE.Mesh(
    new THREE.BoxGeometry(1.2, 1.2, 1.2),
    new THREE.MeshStandardMaterial({ color: 0xf8fafc, roughness: 0.6 })
  );
  box2.position.set(1.2, 0.6, -1.2);
  box2.castShadow = true;
  box2.receiveShadow = true;
  demo.add(box2);
  setRoot(demo, 'Demo WebGPU SSGI (Arraste um .glb)');

  // UI bindings
  const fileInput = document.getElementById('file-input') as HTMLInputElement;
  document.getElementById('btn-open-file')!.addEventListener('click', () => fileInput.click());
  fileInput.addEventListener('change', () => {
    if (fileInput.files?.length) loadFiles(fileInput.files);
    fileInput.value = '';
  });
  document.getElementById('btn-reset-view')!.addEventListener('click', () => {
    if (currentRoot) setRoot(currentRoot, sceneNameEl.textContent?.split(' · ')[0] || 'Cena');
  });
  btnSettings.addEventListener('click', () => {
    settingsPanel.hidden = !settingsPanel.hidden;
    btnSettings.classList.toggle('active', !settingsPanel.hidden);
  });
  btnLights.addEventListener('click', () => {
    lightsPanel.hidden = !lightsPanel.hidden;
    btnLights.classList.toggle('active', !lightsPanel.hidden);
  });
  document.getElementById('btn-bake-shadows')!.addEventListener('click', () => {
    bakeStaticShadows();
  });

  // ============================================================================
  // SKYLIGHT 3D VERTEX BAKE (1× no loading -> iluminação estática 360° a 60 FPS)
  // ============================================================================
  async function bakeStaticSkylight() {
    if (!currentRoot) return;
    loadingOverlay.hidden = false;
    loadingText.textContent = 'Montando BVH 3D para Skylight Bake...';
    await new Promise((r) => setTimeout(r, 30));

    currentRoot.updateMatrixWorld(true);
    const opaqueMeshes: THREE.Mesh[] = [];
    const worldGeoms: THREE.BufferGeometry[] = [];

    currentRoot.traverse((obj) => {
      if (!(obj as THREE.Mesh).isMesh) return;
      const mesh = obj as THREE.Mesh;
      const mats = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
      // Pula vidros/transparentes no Skylight Bake
      if (mats.some((m) => m && m.transparent)) return;
      if (!mesh.geometry?.attributes?.position) return;

      opaqueMeshes.push(mesh);
      const cloned = mesh.geometry.clone();
      const nonIdx = cloned.index ? cloned.toNonIndexed() : cloned;
      nonIdx.applyMatrix4(mesh.matrixWorld);
      // Mantém apenas position para o BVH ser leve e rápido
      for (const key of Object.keys(nonIdx.attributes)) {
        if (key !== 'position') nonIdx.deleteAttribute(key);
      }
      worldGeoms.push(nonIdx);
    });

    if (worldGeoms.length === 0) {
      loadingOverlay.hidden = true;
      return;
    }

    const merged = mergeGeometries(worldGeoms, false);
    worldGeoms.forEach((g) => g.dispose());
    if (!merged) {
      loadingOverlay.hidden = true;
      return;
    }

    const bvh = new MeshBVH(merged, { maxLeafTris: 10 });

    // 16 direções estratificadas no hemisfério superior (Skylight 360°)
    const rayDirs: THREE.Vector3[] = [];
    const rings = 4;
    const sectors = 4;
    for (let r = 0; r < rings; r++) {
      const phi = ((r + 0.5) / rings) * (Math.PI * 0.48);
      for (let s = 0; s < sectors; s++) {
        const theta = ((s + 0.5) / sectors) * Math.PI * 2 + r * 0.4;
        rayDirs.push(new THREE.Vector3(Math.sin(phi) * Math.cos(theta), Math.cos(phi), Math.sin(phi) * Math.sin(theta)).normalize());
      }
    }

    const box = new THREE.Box3().setFromObject(currentRoot);
    const maxDist = Math.max(box.getSize(new THREE.Vector3()).length() * 0.35, 2.5);
    const ray = new THREE.Ray();
    const vPos = new THREE.Vector3();
    const vNorm = new THREE.Vector3();
    const normalMatrix = new THREE.Matrix3();
    const tangent = new THREE.Vector3();
    const bitangent = new THREE.Vector3();
    const worldDir = new THREE.Vector3();

    let totalVerts = 0;
    opaqueMeshes.forEach((m) => (totalVerts += m.geometry.attributes.position.count));
    let doneVerts = 0;
    let lastYield = performance.now();

    for (const mesh of opaqueMeshes) {
      const geom = mesh.geometry;
      if (!geom.attributes.normal) geom.computeVertexNormals();
      const posAttr = geom.attributes.position;
      const normAttr = geom.attributes.normal;
      const count = posAttr.count;
      const colors = new Float32Array(count * 3);
      normalMatrix.getNormalMatrix(mesh.matrixWorld);

      for (let i = 0; i < count; i++) {
        vPos.fromBufferAttribute(posAttr, i).applyMatrix4(mesh.matrixWorld);
        vNorm.fromBufferAttribute(normAttr, i).applyMatrix3(normalMatrix).normalize();

        // Base ortonormal ao redor da normal do vértice
        const up = Math.abs(vNorm.y) < 0.9 ? new THREE.Vector3(0, 1, 0) : new THREE.Vector3(1, 0, 0);
        tangent.crossVectors(up, vNorm).normalize();
        bitangent.crossVectors(vNorm, tangent).normalize();

        let visibleHits = 0;
        for (let r = 0; r < rayDirs.length; r++) {
          const d = rayDirs[r];
          worldDir
            .set(0, 0, 0)
            .addScaledVector(tangent, d.x)
            .addScaledVector(vNorm, d.y)
            .addScaledVector(bitangent, d.z)
            .normalize();

          ray.origin.copy(vPos).addScaledVector(vNorm, 0.015);
          ray.direction.copy(worldDir);

          const hit = bvh.raycastFirst(ray, THREE.DoubleSide, 0.005, maxDist);
          if (!hit) visibleHits++;
        }

        // Visibilidade suave da Skylight (0.22 nos cantos profundos até 1.0 aberto)
        const sky = 0.22 + 0.78 * (visibleHits / rayDirs.length);
        colors[i * 3] = sky;
        colors[i * 3 + 1] = sky;
        colors[i * 3 + 2] = sky;
        doneVerts++;

        if (i % 512 === 0 && performance.now() - lastYield > 25) {
          const pct = Math.round((doneVerts / totalVerts) * 100);
          loadingText.textContent = `Assando Skylight 3D (Estática)... ${pct}%`;
          await new Promise((res) => setTimeout(res, 0));
          lastYield = performance.now();
        }
      }

      geom.setAttribute('color', new THREE.BufferAttribute(colors, 3));
      const mats = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
      mats.forEach((m) => {
        if (m) {
          m.vertexColors = true;
          m.needsUpdate = true;
        }
      });
    }

    merged.dispose();
    loadingOverlay.hidden = true;
    bakeStaticShadows();
  }

  document.getElementById('btn-bake-skylight')!.addEventListener('click', () => {
    bakeStaticSkylight();
  });
  document.getElementById('btn-fullscreen')!.addEventListener('click', () => {
    if (!document.fullscreenElement) document.documentElement.requestFullscreen().catch(() => {});
    else document.exitFullscreen().catch(() => {});
  });

  const bindRange = (id: string, valId: string, cb: (v: number) => void) => {
    const el = document.getElementById(id) as HTMLInputElement;
    const out = document.getElementById(valId)!;
    el.addEventListener('input', () => {
      const v = parseFloat(el.value);
      out.textContent = v.toFixed(2);
      cb(v);
    });
  };
  bindRange('ctrl-gi', 'val-gi', (v) => (giIntensity.value = v));
  bindRange('ctrl-ao1', 'val-ao1', (v) => (ao1Int.value = v));
  bindRange('ctrl-ao2', 'val-ao2', (v) => (ao2Int.value = v));
  bindRange('ctrl-ao3', 'val-ao3', (v) => (ao3Int.value = v));
  bindRange('ctrl-ao4', 'val-ao4', (v) => (ao4Int.value = v));
  bindRange('ctrl-exposure', 'val-exposure', (v) => (renderer.toneMappingExposure = v));
  bindRange('ctrl-env', 'val-env', (v) => (scene.environmentIntensity = v));
  bindRange('ctrl-sun', 'val-sun', (v) => (sunLight.intensity = v));
  bindRange('ctrl-bloom', 'val-bloom', (v) => (bloomNode.strength.value = v));
  bindRange('ctrl-streaks', 'val-streaks', (v) => {
    currentStreakCount = Math.round(v);
    document.getElementById('val-streaks')!.textContent = String(currentStreakCount);
    const oldTex = streakTexture;
    streakTexture = createStreakTexture(currentStreakCount);
    activeLightSets.forEach((set) => {
      set.sprites.forEach((sp) => {
        sp.material.map = streakTexture;
        sp.material.needsUpdate = true;
      });
    });
    oldTex?.dispose();
  });
  bindRange('ctrl-glare-size', 'val-glare-size', (v) => {
    const ratio = v / currentGlareSize;
    currentGlareSize = v;
    activeLightSets.forEach((set) => {
      set.sprites.forEach((sp) => {
        sp.scale.multiplyScalar(ratio);
      });
    });
  });

  // Drag & Drop
  let dragCount = 0;
  window.addEventListener('dragenter', (e) => {
    e.preventDefault();
    dragCount++;
    dropOverlay.hidden = false;
  });
  window.addEventListener('dragover', (e) => e.preventDefault());
  window.addEventListener('dragleave', (e) => {
    e.preventDefault();
    if (--dragCount <= 0) {
      dragCount = 0;
      dropOverlay.hidden = true;
    }
  });
  window.addEventListener('drop', (e) => {
    e.preventDefault();
    dragCount = 0;
    dropOverlay.hidden = true;
    if (e.dataTransfer?.files?.length) loadFiles(e.dataTransfer.files);
  });

  window.addEventListener('resize', () => {
    camera.aspect = window.innerWidth / window.innerHeight;
    camera.updateProjectionMatrix();
    renderer.setSize(window.innerWidth, window.innerHeight);
  });

  renderer.setAnimationLoop(() => {
    orbit.update();
    postProcessing.render();
  });
}

initWebGPUViewer().catch((err) => {
  console.error('Erro WebGPU:', err);
  const el = document.getElementById('scene-name');
  if (el) el.textContent = 'Erro ao iniciar WebGPU (veja o console)';
});
