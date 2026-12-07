import * as THREE from 'three/webgpu';
import {
  pass,
  mrt,
  output,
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
import './style.css';

interface MiraiMetadata {
  bboxMin?: [number, number, number];
  bboxMax?: [number, number, number];
  materialPresets?: {
    glass?: string[];
    chrome?: string[];
  };
  lights?: Array<{
    name: string;
    pos: [number, number, number];
    rgb: [number, number, number];
    intensity: number;
  }>;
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

  const renderer = new THREE.WebGPURenderer({ antialias: true });
  renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
  renderer.setSize(window.innerWidth, window.innerHeight);
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.0;
  renderer.shadowMap.enabled = true;
  container.appendChild(renderer.domElement);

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

  // TSL Post-Processing: MRT (Color + Diffuse + Normal) -> SSGI (4x16) -> Denoise -> Bloom -> FXAA (zero tremor)
  const postProcessing = new THREE.PostProcessing(renderer);
  const scenePass = pass(scene, camera);
  scenePass.setMRT(
    mrt({
      output: output,
      diffuseColor: diffuseColor,
      normal: normalView,
    })
  );

  const scenePassColor = scenePass.getTextureNode('output');
  const scenePassDiffuse = scenePass.getTextureNode('diffuseColor');
  const scenePassDepth = scenePass.getTextureNode('depth');
  const scenePassNormal = scenePass.getTextureNode('normal');

  // 1. GTAO dedicado em alta qualidade + Denoiser espacial forte (elimina flicker do AO ao girar!)
  const gtaoPass = gtao(scenePassDepth, scenePassNormal, camera);
  gtaoPass.samples.value = 16;
  gtaoPass.radius.value = 0.45;
  gtaoPass.scale.value = 1.0;

  const denoisedAO = denoise(gtaoPass.getTextureNode(), scenePassDepth, scenePassNormal, camera);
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
  const aoIntensity = uniform(1.4);

  const gi = denoisedGI.rgb.mul(giIntensity);
  const aoFactor = denoisedAOVec.r.pow(aoIntensity);

  const composite = vec4(
    scenePassColor.rgb.mul(aoFactor).add(scenePassDiffuse.rgb.mul(gi)),
    scenePassColor.a
  );

  const bloomNode = bloom(composite, 0.25, 0.4, 0.92);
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
      depthWrite: false,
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

  function applyMetadata(meta: MiraiMetadata) {
    if (currentRoot && meta.materialPresets) {
      applyNativeMaterialPresets(currentRoot, meta.materialPresets);
    }
    while (metadataLightsGroup.children.length > 0) {
      metadataLightsGroup.remove(metadataLightsGroup.children[0]);
    }
    if (!meta.lights || !currentRoot) return;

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

    meta.lights.forEach((l) => {
      const col = new THREE.Color(l.rgb[0] / 255, l.rgb[1] / 255, l.rgb[2] / 255);
      const pt = new THREE.PointLight(col, Math.min(Math.max(l.intensity * 0.08, 0.3), 10), 16, 1.8);
      pt.position.set(l.pos[0] * scale, l.pos[2] * scale, -l.pos[1] * scale);
      metadataLightsGroup.add(pt);
    });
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
  bindRange('ctrl-ao', 'val-ao', (v) => (aoIntensity.value = v));
  bindRange('ctrl-exposure', 'val-exposure', (v) => (renderer.toneMappingExposure = v));
  bindRange('ctrl-env', 'val-env', (v) => (scene.environmentIntensity = v));
  bindRange('ctrl-sun', 'val-sun', (v) => (sunLight.intensity = v));
  bindRange('ctrl-bloom', 'val-bloom', (v) => (bloomNode.strength.value = v));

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
