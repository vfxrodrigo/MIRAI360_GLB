import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { DRACOLoader } from 'three/examples/jsm/loaders/DRACOLoader.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import { EffectComposer } from 'three/examples/jsm/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/examples/jsm/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/examples/jsm/postprocessing/UnrealBloomPass.js';
import { ShaderPass } from 'three/examples/jsm/postprocessing/ShaderPass.js';
import { OutputPass } from 'three/examples/jsm/postprocessing/OutputPass.js';
// @ts-expect-error n8ao ships JS without full TS declarations
import { N8AOPass } from 'n8ao';
import { WebGLPathTracer, GradientEquirectTexture } from 'three-gpu-pathtracer';
import './style.css';

type NavMode = 'orbit' | 'walk';

const BLOOM_LAYER = 1;

interface Viewpoint {
  name: string;
  position: THREE.Vector3;
  target: THREE.Vector3;
  fov: number;
}

interface MiraiMetadata {
  generator?: string;
  units?: string;
  bboxMin?: [number, number, number];
  bboxMax?: [number, number, number];
  lightmaps?: Record<string, string>;
  lights?: Array<{
    handle: number;
    name: string;
    class: string;
    pos: [number, number, number];
    rgb: [number, number, number];
    intensity: number;
    size?: number;
    visible?: boolean;
    bloom?: boolean;
  }>;
  emissiveMaterials?: string[];
  cameras?: Array<{
    handle: number;
    name: string;
    pos: [number, number, number];
    target: [number, number, number];
    fov: number;
    freeCamera?: boolean;
  }>;
}

class MiraiGLBViewer {
  private container: HTMLElement;
  private renderer: THREE.WebGLRenderer;
  private bloomComposer: EffectComposer;
  private finalComposer: EffectComposer;
  private bloomPass: UnrealBloomPass;
  private aoPass: N8AOPass;
  private mixPass: ShaderPass;
  private pathTracer: WebGLPathTracer;
  private pathTracerEnabled = false;
  private pathTracerDirty = true;
  private denoiseScene: THREE.Scene;
  private denoiseCam: THREE.OrthographicCamera;
  private denoiseMat: THREE.ShaderMaterial;
  private pmremEnvTex: THREE.Texture | null = null;
  private ptEnvTex: GradientEquirectTexture;
  private bloomLayer = new THREE.Layers();
  private darkMaterial = new THREE.MeshBasicMaterial({ color: 0x000000 });
  private savedMaterials = new Map<string, THREE.Material | THREE.Material[]>();
  private savedBackground: THREE.Color | THREE.Texture | null = null;

  private scene: THREE.Scene;
  private camera: THREE.PerspectiveCamera;
  private orbit: OrbitControls;
  private loader: GLTFLoader;

  private studioRig: THREE.Group;
  private sunLight: THREE.DirectionalLight;
  private shadowGround: THREE.Mesh;
  private metadataLightsGroup: THREE.Group;
  private currentRoot: THREE.Object3D | null = null;

  private navMode: NavMode = 'orbit';
  private walkSpeed = 3.0;
  private keys = new Set<string>();
  private isDraggingLook = false;
  private prevMouse = { x: 0, y: 0 };
  private yaw = 0;
  private pitch = 0;

  private viewpoints: Viewpoint[] = [];
  private activeTransition: {
    startPos: THREE.Vector3;
    endPos: THREE.Vector3;
    startTarget: THREE.Vector3;
    endTarget: THREE.Vector3;
    startFov: number;
    endFov: number;
    progress: number;
  } | null = null;

  private clock = new THREE.Clock();

  // DOM refs
  private sceneNameEl = document.getElementById('scene-name')!;
  private viewpointsPanel = document.getElementById('viewpoints-panel')!;
  private viewpointsList = document.getElementById('viewpoints-list')!;
  private settingsPanel = document.getElementById('settings-panel')!;
  private walkHint = document.getElementById('walk-hint')!;
  private dropOverlay = document.getElementById('drop-overlay')!;
  private loadingOverlay = document.getElementById('loading-overlay')!;
  private loadingText = document.getElementById('loading-text')!;
  private sceneStatsEl = document.getElementById('scene-stats')!;
  private btnOrbit = document.getElementById('btn-mode-orbit')!;
  private btnWalk = document.getElementById('btn-mode-walk')!;
  private btnSettings = document.getElementById('btn-toggle-settings')!;
  private btnPathTracer = document.getElementById('btn-pathtracer')!;
  private ptBadge = document.getElementById('pt-badge')!;
  private ptSamplesEl = document.getElementById('pt-samples')!;

  constructor() {
    this.container = document.getElementById('canvas-container')!;
    this.bloomLayer.set(BLOOM_LAYER);

    // Renderer
    this.renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: 'high-performance' });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    this.renderer.setSize(window.innerWidth, window.innerHeight);
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.toneMappingExposure = 1.0;
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    this.container.appendChild(this.renderer.domElement);

    // Scene & Environment
    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(0x0f131b);

    const pmrem = new THREE.PMREMGenerator(this.renderer);
    this.pmremEnvTex = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
    this.scene.environment = this.pmremEnvTex;
    this.scene.environmentIntensity = 0.8;
    pmrem.dispose();

    // Ambiente equiretangular dedicado para o Path Tracer GPU (não aceita PMREM)
    this.ptEnvTex = new GradientEquirectTexture();
    this.ptEnvTex.topColor.set(0xdbeafe);
    this.ptEnvTex.bottomColor.set(0x262b36);
    this.ptEnvTex.update();

    // Camera
    this.camera = new THREE.PerspectiveCamera(55, window.innerWidth / window.innerHeight, 0.05, 1000);
    this.camera.position.set(4.5, 2.2, 5.5);

    // Selective Bloom Pipeline (apenas objetos na BLOOM_LAYER recebem bloom + streaks)
    const renderScene = new RenderPass(this.scene, this.camera);
    this.bloomPass = new UnrealBloomPass(
      new THREE.Vector2(window.innerWidth, window.innerHeight),
      0.45, // strength (intensidade)
      0.45, // radius (tamanho)
      0.15  // threshold baixo porque apenas as luzes são renderizadas neste pass
    );

    this.bloomComposer = new EffectComposer(this.renderer);
    this.bloomComposer.renderToScreen = false;
    this.bloomComposer.addPass(renderScene);
    this.bloomComposer.addPass(this.bloomPass);

    this.mixPass = new ShaderPass(
      new THREE.ShaderMaterial({
        uniforms: {
          baseTexture: { value: null },
          bloomTexture: { value: this.bloomComposer.renderTarget2.texture },
          uStreakCount: { value: 6.0 },
          uStreakLength: { value: 0.45 },
          uStreakStrength: { value: 0.45 },
          uAspect: { value: window.innerWidth / window.innerHeight },
        },
        vertexShader: `
          varying vec2 vUv;
          void main() {
            vUv = uv;
            gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
          }
        `,
        fragmentShader: `
          uniform sampler2D baseTexture;
          uniform sampler2D bloomTexture;
          uniform float uStreakCount;
          uniform float uStreakLength;
          uniform float uStreakStrength;
          uniform float uAspect;
          varying vec2 vUv;

          void main() {
            vec4 baseCol = texture2D(baseTexture, vUv);
            vec4 bloomCol = texture2D(bloomTexture, vUv);
            vec3 streakSum = vec3(0.0);

            int rays = int(uStreakCount + 0.5);
            if (rays >= 2 && uStreakStrength > 0.001) {
              int halfRays = rays / 2;
              float stepLen = 0.012 * (0.4 + uStreakLength);
              for (int r = 0; r < 6; r++) {
                if (r >= halfRays) break;
                float angle = (3.14159265 * float(r)) / float(halfRays);
                vec2 dir = vec2(cos(angle) / uAspect, sin(angle));
                for (int s = 1; s <= 5; s++) {
                  float dist = float(s) * stepLen;
                  float w = (1.0 - float(s) / 6.0) * 0.18;
                  streakSum += texture2D(bloomTexture, vUv + dir * dist).rgb * w;
                  streakSum += texture2D(bloomTexture, vUv - dir * dist).rgb * w;
                }
              }
              streakSum *= uStreakStrength;
            }

            gl_FragColor = vec4(baseCol.rgb + bloomCol.rgb + streakSum, baseCol.a);
          }
        `,
        defines: {},
      }),
      'baseTexture'
    );
    this.mixPass.needsSwap = true;

    this.aoPass = new N8AOPass(this.scene, this.camera, window.innerWidth, window.innerHeight);
    this.aoPass.configuration.aoRadius = 1.2;
    this.aoPass.configuration.distanceFalloff = 1.0;
    this.aoPass.configuration.intensity = 1.8;
    this.aoPass.configuration.halfRes = false;

    this.finalComposer = new EffectComposer(this.renderer);
    this.finalComposer.addPass(renderScene);
    this.finalComposer.addPass(this.aoPass);
    this.finalComposer.addPass(this.mixPass);
    this.finalComposer.addPass(new OutputPass());

    // GPU Path Tracer sob demanda (three-gpu-pathtracer) otimizado para interatividade
    this.pathTracer = new WebGLPathTracer(this.renderer);
    this.pathTracer.bounces = 3;
    this.pathTracer.renderScale = 1.0;
    this.pathTracer.dynamicLowRes = true;
    this.pathTracer.lowResScale = 0.5;
    this.pathTracer.renderDelay = 0;
    this.pathTracer.filterGlossyFactor = 0.5;
    this.pathTracer.multipleImportanceSampling = true;
    this.pathTracer.renderToCanvas = false;

    // Edge-Aware Bilateral Denoiser em tempo real para o Path Tracer
    this.denoiseScene = new THREE.Scene();
    this.denoiseCam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
    this.denoiseMat = new THREE.ShaderMaterial({
      uniforms: {
        tDiffuse: { value: null },
        uResolution: { value: new THREE.Vector2(window.innerWidth, window.innerHeight) },
        uStrength: { value: 0.75 },
        uSamples: { value: 1.0 },
      },
      vertexShader: `
        varying vec2 vUv;
        void main() {
          vUv = uv;
          gl_Position = vec4(position.xy, 0.0, 1.0);
        }
      `,
      fragmentShader: `
        uniform sampler2D tDiffuse;
        uniform vec2 uResolution;
        uniform float uStrength;
        uniform float uSamples;
        varying vec2 vUv;

        void main() {
          vec4 center = texture2D(tDiffuse, vUv);
          // Reduz automaticamente o denoiser conforme os samples convergem (mantendo nitidez final)
          float adaptive = uStrength * clamp(1.0 - (uSamples - 12.0) / 90.0, 0.15, 1.0);
          if (adaptive <= 0.01) {
            gl_FragColor = center;
            return;
          }

          vec2 texel = 1.0 / uResolution;
          float sigmaColor = 0.18 * (0.4 + adaptive);
          vec3 sum = center.rgb;
          float wSum = 1.0;

          for (int x = -2; x <= 2; x++) {
            for (int y = -2; y <= 2; y++) {
              if (x == 0 && y == 0) continue;
              vec2 off = vec2(float(x), float(y)) * texel * 1.35;
              vec3 sampleCol = texture2D(tDiffuse, vUv + off).rgb;
              float distSq = float(x * x + y * y);
              float wSpatial = exp(-distSq / 4.5);
              vec3 diff = sampleCol - center.rgb;
              float colorDistSq = dot(diff, diff);
              float wColor = exp(-colorDistSq / (2.0 * sigmaColor * sigmaColor));
              float w = wSpatial * wColor;
              sum += sampleCol * w;
              wSum += w;
            }
          }

          vec3 denoised = sum / wSum;
          gl_FragColor = vec4(mix(center.rgb, denoised, adaptive), center.a);
        }
      `,
    });
    this.denoiseScene.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), this.denoiseMat));

    // Studio Light Rig + Ground Shadow Catcher
    this.studioRig = new THREE.Group();
    this.sunLight = new THREE.DirectionalLight(0xfff7ed, 1.4);
    this.sunLight.position.set(8, 12, 8);
    this.sunLight.castShadow = true;
    this.sunLight.shadow.mapSize.set(2048, 2048);
    this.sunLight.shadow.bias = -0.0004;
    this.sunLight.shadow.normalBias = 0.02;
    this.studioRig.add(this.sunLight);
    this.studioRig.add(this.sunLight.target);

    const hemiLight = new THREE.HemisphereLight(0xe2ecff, 0x1c2230, 0.5);
    this.studioRig.add(hemiLight);

    this.shadowGround = new THREE.Mesh(
      new THREE.PlaneGeometry(200, 200),
      new THREE.ShadowMaterial({ opacity: 0.35 })
    );
    this.shadowGround.rotation.x = -Math.PI / 2;
    this.shadowGround.receiveShadow = true;
    this.studioRig.add(this.shadowGround);
    this.scene.add(this.studioRig);

    this.metadataLightsGroup = new THREE.Group();
    this.scene.add(this.metadataLightsGroup);

    // OrbitControls
    this.orbit = new OrbitControls(this.camera, this.renderer.domElement);
    this.orbit.enableDamping = true;
    this.orbit.dampingFactor = 0.06;
    this.orbit.maxDistance = 300;
    this.orbit.target.set(0, 1.3, 0);
    this.orbit.mouseButtons = {
      LEFT: THREE.MOUSE.ROTATE,
      MIDDLE: THREE.MOUSE.PAN,
      RIGHT: THREE.MOUSE.PAN,
    };
    this.orbit.addEventListener('change', () => {
      if (this.pathTracerEnabled) this.pathTracer.updateCamera();
    });

    // GLTF + Draco Loader
    this.loader = new GLTFLoader();
    const draco = new DRACOLoader();
    draco.setDecoderPath('https://www.gstatic.com/draco/versioned/decoders/1.5.7/');
    this.loader.setDRACOLoader(draco);

    this.bindEvents();
    this.bindUI();

    const params = new URLSearchParams(window.location.search);
    const modelUrl = params.get('model');
    if (modelUrl) {
      this.loadModelFromUrl(modelUrl, modelUrl.split('/').pop() || 'Modelo GLB');
    } else {
      this.buildDemoRoom();
    }

    this.animate();
  }

  private buildDemoRoom(): void {
    const group = new THREE.Group();
    group.name = 'DemoRoom';

    const floorMat = new THREE.MeshStandardMaterial({ color: 0x2b303a, roughness: 0.45, metalness: 0.05 });
    const floor = new THREE.Mesh(new THREE.PlaneGeometry(10, 10), floorMat);
    floor.rotation.x = -Math.PI / 2;
    floor.receiveShadow = true;
    group.add(floor);

    const wallMat = new THREE.MeshStandardMaterial({ color: 0xd8dce3, roughness: 0.85, metalness: 0.0 });
    const backWall = new THREE.Mesh(new THREE.BoxGeometry(10, 3.6, 0.2), wallMat);
    backWall.position.set(0, 1.8, -5);
    backWall.receiveShadow = true;
    group.add(backWall);

    const leftWall = new THREE.Mesh(new THREE.BoxGeometry(0.2, 3.6, 10), wallMat);
    leftWall.position.set(-5, 1.8, 0);
    leftWall.receiveShadow = true;
    group.add(leftWall);

    const plinth = new THREE.Mesh(
      new THREE.BoxGeometry(1.4, 0.9, 1.4),
      new THREE.MeshStandardMaterial({ color: 0x1e2430, roughness: 0.35, metalness: 0.2 })
    );
    plinth.position.set(0, 0.45, -1);
    plinth.castShadow = true;
    plinth.receiveShadow = true;
    group.add(plinth);

    const glassMat = new THREE.MeshPhysicalMaterial({
      color: 0x88ddff,
      roughness: 0.08,
      metalness: 0.0,
      transmission: 0.92,
      ior: 1.5,
      thickness: 0.6,
    });
    const sculpture = new THREE.Mesh(new THREE.TorusKnotGeometry(0.45, 0.14, 128, 32), glassMat);
    sculpture.position.set(0, 1.55, -1);
    sculpture.castShadow = true;
    group.add(sculpture);

    // Apenas o painel emissivo entra na BLOOM_LAYER
    const lightbox = new THREE.Mesh(
      new THREE.BoxGeometry(2.6, 1.6, 0.08),
      new THREE.MeshStandardMaterial({
        color: 0x1c2838,
        emissive: 0x38bdf8,
        emissiveIntensity: 1.0,
        roughness: 0.3,
      })
    );
    lightbox.position.set(0, 1.9, -4.85);
    lightbox.layers.enable(BLOOM_LAYER);
    group.add(lightbox);

    this.setSceneRoot(group, 'Cena de Demonstração (Arraste .glb + _metadata.json)');
    this.fitStudioLightingToObject(group);
    this.viewpoints = [
      { name: 'Vista Geral', position: new THREE.Vector3(4.5, 2.2, 5.5), target: new THREE.Vector3(0, 1.3, -1), fov: 55 },
      { name: 'Altura do Olho (1.65m)', position: new THREE.Vector3(0, 1.65, 3.8), target: new THREE.Vector3(0, 1.5, -1), fov: 60 },
      { name: 'Detalhe Vidro PBR', position: new THREE.Vector3(1.8, 1.75, 0.8), target: new THREE.Vector3(0, 1.5, -1), fov: 45 },
    ];
    this.renderViewpointsUI();
  }

  private fitStudioLightingToObject(object: THREE.Object3D): void {
    const box = new THREE.Box3().setFromObject(object);
    if (box.isEmpty()) return;

    const size = box.getSize(new THREE.Vector3());
    const center = box.getCenter(new THREE.Vector3());
    const maxDim = Math.max(size.x, size.y, size.z, 2);

    this.shadowGround.position.set(center.x, box.min.y - 0.005, center.z);
    this.sunLight.position.set(center.x + maxDim * 0.9, center.y + maxDim * 1.4, center.z + maxDim * 0.8);
    this.sunLight.target.position.copy(center);
    this.sunLight.target.updateMatrixWorld();

    const half = maxDim * 0.85;
    this.sunLight.shadow.camera.left = -half;
    this.sunLight.shadow.camera.right = half;
    this.sunLight.shadow.camera.top = half;
    this.sunLight.shadow.camera.bottom = -half;
    this.sunLight.shadow.camera.near = 0.5;
    this.sunLight.shadow.camera.far = maxDim * 4;
    this.sunLight.shadow.camera.updateProjectionMatrix();
  }

  private applyMetadataJson(meta: MiraiMetadata): void {
    // Limpa luzes anteriores
    while (this.metadataLightsGroup.children.length > 0) {
      this.metadataLightsGroup.remove(this.metadataLightsGroup.children[0]);
    }

    // Calcula escala exata comparando a Bounding Box do JSON (3ds Max) com a Bounding Box real do GLB
    let scale = 1.0;
    if (meta.bboxMin && meta.bboxMax && this.currentRoot) {
      const glbBox = new THREE.Box3().setFromObject(this.currentRoot);
      const glbSize = glbBox.getSize(new THREE.Vector3());
      const maxDx = Math.abs(meta.bboxMax[0] - meta.bboxMin[0]);
      const maxDy = Math.abs(meta.bboxMax[1] - meta.bboxMin[1]);
      const maxDz = Math.abs(meta.bboxMax[2] - meta.bboxMin[2]);
      const maxSpan = Math.max(maxDx, maxDy, maxDz);
      const glbSpan = Math.max(glbSize.x, glbSize.y, glbSize.z);
      if (maxSpan > 0.0001 && glbSpan > 0.0001) {
        scale = glbSpan / maxSpan;
      }
    } else if (meta.units !== 'meters') {
      scale = 0.01;
    }

    // 1. Reconstruir luzes exportadas do 3ds Max + emissor visual com Bloom seletivo (BLOOM_LAYER)
    if (meta.lights && meta.lights.length > 0) {
      meta.lights.forEach((l) => {
        const color = new THREE.Color(l.rgb[0] / 255, l.rgb[1] / 255, l.rgb[2] / 255);
        // Conversão 3ds Max (Z-up) -> glTF/Three.js (Y-up): [x, z, -y]
        const pos = new THREE.Vector3(l.pos[0] * scale, l.pos[2] * scale, -l.pos[1] * scale);

        // A luz SEMPRE ilumina o ambiente (mesmo com visibilidade direta desligada no Max)
        const intensity = Math.min(Math.max(l.intensity * 0.08, 0.3), 12);
        const pt = new THREE.PointLight(color, intensity, 16, 1.8);
        pt.position.copy(pos);
        this.metadataLightsGroup.add(pt);

        // Emissor visual + Bloom SOMENTE se a luz estiver visível diretamente (visible !== false && bloom !== false)
        const showGlow = l.visible !== false && l.bloom !== false;
        if (showGlow) {
          const radius = Math.min(Math.max((l.size ?? 15) * scale * 0.25, 0.03), 0.16);
          const bulb = new THREE.Mesh(
            new THREE.SphereGeometry(radius, 12, 12),
            new THREE.MeshBasicMaterial({ color })
          );
          bulb.position.copy(pos);
          bulb.layers.enable(BLOOM_LAYER);
          this.metadataLightsGroup.add(bulb);
        }
      });
    }

    // 2. Habilitar Bloom seletivo apenas nos materiais emissivos listados no JSON
    if (meta.emissiveMaterials && meta.emissiveMaterials.length > 0 && this.currentRoot) {
      const emissiveSet = new Set(meta.emissiveMaterials);
      this.currentRoot.traverse((obj) => {
        if ((obj as THREE.Mesh).isMesh) {
          const mesh = obj as THREE.Mesh;
          const mats = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
          if (mats.some((m) => m && emissiveSet.has(m.name))) {
            mesh.layers.enable(BLOOM_LAYER);
          }
        }
      });
    }

    // 3. Reconstruir câmeras do 3ds Max como Viewpoints
    if (meta.cameras && meta.cameras.length > 0) {
      meta.cameras.forEach((c) => {
        this.viewpoints.push({
          name: c.name,
          position: new THREE.Vector3(c.pos[0] * scale, c.pos[2] * scale, -c.pos[1] * scale),
          target: new THREE.Vector3(c.target[0] * scale, c.target[2] * scale, -c.target[1] * scale),
          fov: c.fov || 55,
        });
      });
      this.renderViewpointsUI();
    }

    if (this.currentRoot) {
      this.updateSceneStats(this.currentRoot);
    }
  }

  private setSceneRoot(root: THREE.Object3D, name: string): void {
    if (this.currentRoot) {
      this.scene.remove(this.currentRoot);
    }
    this.currentRoot = root;
    this.scene.add(root);
    this.sceneNameEl.textContent = name;
    this.pathTracerDirty = true;
    if (this.pathTracerEnabled) this.setPathTracerEnabled(false);
    this.updateSceneStats(root);
  }

  private setPathTracerEnabled(enabled: boolean): void {
    this.pathTracerEnabled = enabled;
    this.btnPathTracer.classList.toggle('active', enabled);
    this.ptBadge.hidden = !enabled;

    if (enabled) {
      // Path Tracer exige ambiente equiretangular (não PMREM) e não suporta ShadowMaterial
      this.shadowGround.visible = false;
      this.scene.environment = this.ptEnvTex;

      if (this.pathTracerDirty) {
        this.showLoading('Preparando cena para Render GPU (Path Tracer)...');
        requestAnimationFrame(() => {
          try {
            this.pathTracer.setScene(this.scene, this.camera);
            this.pathTracerDirty = false;
          } catch (e) {
            console.error('Erro ao inicializar Path Tracer:', e);
            this.pathTracerEnabled = false;
            this.btnPathTracer.classList.remove('active');
            this.ptBadge.hidden = true;
            this.shadowGround.visible = true;
            this.scene.environment = this.pmremEnvTex;
            const msg = e instanceof Error ? e.message : String(e);
            alert(`Não foi possível iniciar o Path Tracer GPU:\n${msg}`);
          } finally {
            this.hideLoading();
          }
        });
      } else {
        this.pathTracer.updateCamera();
      }
    } else {
      this.shadowGround.visible = true;
      this.scene.environment = this.pmremEnvTex;
    }
  }

  private updateSceneStats(root: THREE.Object3D): void {
    let meshes = 0;
    let triangles = 0;
    let lightmapped = 0;

    root.traverse((obj) => {
      if ((obj as THREE.Mesh).isMesh) {
        const mesh = obj as THREE.Mesh;
        meshes++;
        const geom = mesh.geometry;
        if (geom.index) {
          triangles += geom.index.count / 3;
        } else if (geom.attributes.position) {
          triangles += geom.attributes.position.count / 3;
        }
        const mats = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
        for (const m of mats) {
          if (m && 'lightMap' in m && (m as THREE.MeshStandardMaterial).lightMap) {
            lightmapped++;
          }
        }
      }
    });

    const jsonLights = this.metadataLightsGroup.children.filter((c) => (c as THREE.Light).isLight).length;
    this.sceneStatsEl.innerHTML =
      `Malhas: <strong>${meshes}</strong> · Triângulos: <strong>${Math.round(triangles).toLocaleString('pt-BR')}</strong><br/>` +
      `Lightmaps: <strong>${lightmapped}</strong> · Luzes JSON: <strong>${jsonLights}</strong>`;
  }

  private loadModelFromUrl(url: string, label: string): void {
    this.showLoading(`Carregando ${label}...`);
    this.loader.load(
      url,
      (gltf) => {
        this.onGltfLoaded(gltf.scene, gltf.cameras, label);
        this.hideLoading();
      },
      (progress) => {
        if (progress.total > 0) {
          const pct = Math.round((progress.loaded / progress.total) * 100);
          this.loadingText.textContent = `Carregando ${label}... ${pct}%`;
        }
      },
      (err) => {
        console.error('Erro ao carregar GLB:', err);
        this.hideLoading();
        alert('Não foi possível carregar o arquivo .glb. Verifique o console para detalhes.');
      }
    );
  }

  private loadFiles(files: FileList | File[]): void {
    const arr = Array.from(files);
    const glbFile = arr.find((f) => f.name.toLowerCase().endsWith('.glb') || f.name.toLowerCase().endsWith('.gltf'));
    const jsonFile = arr.find((f) => f.name.toLowerCase().endsWith('.json'));
    const imageFiles = arr.filter((f) => /\.(jpe?g|png|webp)$/i.test(f.name));

    const applyImagesAndMeta = (metaText?: string) => {
      let parsedMeta: MiraiMetadata | null = null;
      if (metaText) {
        try {
          parsedMeta = JSON.parse(metaText) as MiraiMetadata;
          this.applyMetadataJson(parsedMeta);
        } catch (e) {
          console.warn('Erro ao ler metadata JSON:', e);
        }
      }
      if (imageFiles.length > 0) {
        this.applyLightmapFiles(imageFiles, parsedMeta?.lightmaps);
      }
    };

    if (glbFile) {
      const url = URL.createObjectURL(glbFile);
      this.showLoading(`Carregando ${glbFile.name}...`);
      this.loader.load(
        url,
        (gltf) => {
          URL.revokeObjectURL(url);
          this.onGltfLoaded(gltf.scene, gltf.cameras, glbFile.name);
          if (jsonFile) {
            jsonFile.text().then((txt) => applyImagesAndMeta(txt));
          } else {
            applyImagesAndMeta();
          }
          this.hideLoading();
        },
        undefined,
        (err) => {
          URL.revokeObjectURL(url);
          console.error('Erro ao carregar GLB:', err);
          this.hideLoading();
          alert('Erro ao abrir o arquivo .glb.');
        }
      );
    } else if (jsonFile) {
      jsonFile.text().then((txt) => applyImagesAndMeta(txt));
    } else if (imageFiles.length > 0) {
      applyImagesAndMeta();
    }
  }

  private applyLightmapFiles(imageFiles: File[], lightmapMap?: Record<string, string>): void {
    if (!this.currentRoot) return;
    const texLoader = new THREE.TextureLoader();

    // Indexa arquivos pelo nome base (ex.: "Parede_1_lm.jpg")
    const fileByName = new Map<string, File>();
    imageFiles.forEach((f) => fileByName.set(f.name.toLowerCase(), f));

    let applied = 0;
    const pendingLoads: Promise<void>[] = [];

    this.currentRoot.traverse((obj) => {
      if (!(obj as THREE.Mesh).isMesh) return;
      const mesh = obj as THREE.Mesh;

      // 1. Tenta casar pelo mapa do JSON (lightmaps[mesh.name]) ou pelo padrão <mesh.name>_lm.jpg
      let matchedFile: File | undefined;
      if (lightmapMap && lightmapMap[mesh.name]) {
        const base = lightmapMap[mesh.name].split('/').pop()?.toLowerCase() ?? '';
        matchedFile = fileByName.get(base);
      }
      if (!matchedFile) {
        const candidate = `${mesh.name.toLowerCase()}_lm.jpg`;
        matchedFile = fileByName.get(candidate) || fileByName.get(`${mesh.name.toLowerCase()}_lm.png`);
      }
      if (!matchedFile) return;

      // Garante UV2 (uv1 no Three.js) para o lightMap
      if (!mesh.geometry.attributes.uv1 && mesh.geometry.attributes.uv) {
        mesh.geometry.setAttribute('uv1', mesh.geometry.attributes.uv);
      }

      const blobUrl = URL.createObjectURL(matchedFile);
      const p = new Promise<void>((resolve) => {
        texLoader.load(
          blobUrl,
          (tex) => {
            URL.revokeObjectURL(blobUrl);
            tex.flipY = false;
            tex.colorSpace = THREE.SRGBColorSpace;
            tex.channel = 1; // UV Channel 2

            const mats = Array.isArray(mesh.material) ? mesh.material : [mesh.material];
            mats.forEach((m) => {
              if (m && 'lightMap' in m) {
                const std = m as THREE.MeshStandardMaterial;
                std.lightMap = tex;
                std.lightMapIntensity = 1.15;
                std.needsUpdate = true;
              }
            });
            applied++;
            resolve();
          },
          undefined,
          () => {
            URL.revokeObjectURL(blobUrl);
            resolve();
          }
        );
      });
      pendingLoads.push(p);
    });

    Promise.all(pendingLoads).then(() => {
      if (applied > 0 && this.currentRoot) {
        // Reduz luz artificial de estúdio para destacar o GI assado do Corona/V-Ray
        this.sunLight.intensity = 0.25;
        const sunSlider = document.getElementById('ctrl-sun') as HTMLInputElement | null;
        const sunVal = document.getElementById('val-sun');
        if (sunSlider) sunSlider.value = '0.25';
        if (sunVal) sunVal.textContent = '0.25';

        // Gera Reflection Probe interno (CubeCamera) no centro do estande para reflexos realistas
        this.captureInternalReflectionProbe(this.currentRoot);
        this.updateSceneStats(this.currentRoot);
      }
    });
  }

  private captureInternalReflectionProbe(root: THREE.Object3D): void {
    const box = new THREE.Box3().setFromObject(root);
    if (box.isEmpty()) return;
    const center = box.getCenter(new THREE.Vector3());

    const cubeRT = new THREE.WebGLCubeRenderTarget(256, {
      generateMipmaps: true,
      minFilter: THREE.LinearMipmapLinearFilter,
    });
    const cubeCam = new THREE.CubeCamera(0.1, 200, cubeRT);
    cubeCam.position.copy(center);
    cubeCam.update(this.renderer, this.scene);

    const pmrem = new THREE.PMREMGenerator(this.renderer);
    const envRT = pmrem.fromCubemap(cubeRT.texture);
    this.scene.environment = envRT.texture;
    this.scene.environmentIntensity = 0.65;
    pmrem.dispose();
    cubeRT.dispose();
  }

  private onGltfLoaded(root: THREE.Group, cameras: THREE.Camera[], label: string): void {
    root.traverse((obj) => {
      if ((obj as THREE.Mesh).isMesh) {
        obj.castShadow = true;
        obj.receiveShadow = true;
      }
    });

    while (this.metadataLightsGroup.children.length > 0) {
      this.metadataLightsGroup.remove(this.metadataLightsGroup.children[0]);
    }

    this.setSceneRoot(root, label);
    this.fitStudioLightingToObject(root);
    this.frameObject(root);

    this.viewpoints = [];
    cameras.forEach((cam, idx) => {
      const worldPos = new THREE.Vector3();
      const worldDir = new THREE.Vector3(0, 0, -1);
      cam.updateWorldMatrix(true, false);
      cam.getWorldPosition(worldPos);
      worldDir.applyQuaternion(cam.getWorldQuaternion(new THREE.Quaternion()));
      const target = worldPos.clone().add(worldDir.multiplyScalar(3));
      const fov = (cam as THREE.PerspectiveCamera).fov || 55;
      this.viewpoints.push({
        name: cam.name || `Câmera ${idx + 1}`,
        position: worldPos,
        target,
        fov,
      });
    });

    this.renderViewpointsUI();
  }

  private frameObject(object: THREE.Object3D): void {
    const box = new THREE.Box3().setFromObject(object);
    if (box.isEmpty()) return;

    const size = box.getSize(new THREE.Vector3());
    const center = box.getCenter(new THREE.Vector3());
    const maxDim = Math.max(size.x, size.y, size.z);
    const dist = Math.max(maxDim * 1.35, 2.0);

    this.camera.position.set(center.x + dist * 0.65, center.y + dist * 0.45, center.z + dist * 0.75);
    this.orbit.target.copy(center);
    this.orbit.update();
    this.syncWalkOrientationFromCamera();
  }

  private renderViewpointsUI(): void {
    this.viewpointsList.innerHTML = '';
    if (this.viewpoints.length === 0) {
      this.viewpointsPanel.hidden = true;
      return;
    }

    this.viewpointsPanel.hidden = false;
    this.viewpoints.forEach((vp) => {
      const btn = document.createElement('button');
      btn.className = 'viewpoint-btn';
      btn.textContent = vp.name;
      btn.addEventListener('click', () => this.goToViewpoint(vp));
      this.viewpointsList.appendChild(btn);
    });
  }

  private goToViewpoint(vp: Viewpoint): void {
    this.activeTransition = {
      startPos: this.camera.position.clone(),
      endPos: vp.position.clone(),
      startTarget: this.orbit.target.clone(),
      endTarget: vp.target.clone(),
      startFov: this.camera.fov,
      endFov: vp.fov,
      progress: 0,
    };
  }

  private setNavMode(mode: NavMode): void {
    this.navMode = mode;
    this.btnOrbit.classList.toggle('active', mode === 'orbit');
    this.btnWalk.classList.toggle('active', mode === 'walk');
    this.orbit.enabled = mode === 'orbit';
    this.walkHint.hidden = mode !== 'walk';

    if (mode === 'walk') {
      this.syncWalkOrientationFromCamera();
    } else {
      const dir = new THREE.Vector3(0, 0, -1).applyQuaternion(this.camera.quaternion);
      this.orbit.target.copy(this.camera.position).add(dir.multiplyScalar(3));
      this.orbit.update();
    }
  }

  private syncWalkOrientationFromCamera(): void {
    const euler = new THREE.Euler().setFromQuaternion(this.camera.quaternion, 'YXZ');
    this.yaw = euler.y;
    this.pitch = euler.x;
  }

  private bindEvents(): void {
    window.addEventListener('resize', () => {
      this.camera.aspect = window.innerWidth / window.innerHeight;
      this.camera.updateProjectionMatrix();
      this.renderer.setSize(window.innerWidth, window.innerHeight);
      this.bloomComposer.setSize(window.innerWidth, window.innerHeight);
      this.finalComposer.setSize(window.innerWidth, window.innerHeight);
      this.mixPass.material.uniforms.uAspect.value = window.innerWidth / window.innerHeight;
      this.denoiseMat.uniforms.uResolution.value.set(window.innerWidth, window.innerHeight);
      if (this.pathTracerEnabled) this.pathTracer.updateCamera();
    });

    window.addEventListener('keydown', (e) => {
      const key = e.key.toLowerCase();
      this.keys.add(key);

      if (key === '1') this.setNavMode('orbit');
      if (key === '2') this.setNavMode('walk');
      if (key === 'r' && this.currentRoot) this.frameObject(this.currentRoot);
      if (key === 'f') this.toggleFullscreen();
    });

    window.addEventListener('keyup', (e) => {
      this.keys.delete(e.key.toLowerCase());
    });

    const dom = this.renderer.domElement;
    dom.addEventListener('pointerdown', (e) => {
      if (this.navMode === 'walk') {
        this.isDraggingLook = true;
        this.prevMouse = { x: e.clientX, y: e.clientY };
      }
    });

    window.addEventListener('pointermove', (e) => {
      if (this.navMode === 'walk' && this.isDraggingLook) {
        const dx = e.clientX - this.prevMouse.x;
        const dy = e.clientY - this.prevMouse.y;
        this.prevMouse = { x: e.clientX, y: e.clientY };

        const sensitivity = 0.003;
        this.yaw -= dx * sensitivity;
        this.pitch = THREE.MathUtils.clamp(this.pitch - dy * sensitivity, -Math.PI / 2.1, Math.PI / 2.1);

        const euler = new THREE.Euler(this.pitch, this.yaw, 0, 'YXZ');
        this.camera.quaternion.setFromEuler(euler);
      }
    });

    window.addEventListener('pointerup', () => {
      this.isDraggingLook = false;
    });

    let dragCounter = 0;
    window.addEventListener('dragenter', (e) => {
      e.preventDefault();
      dragCounter++;
      this.dropOverlay.hidden = false;
    });

    window.addEventListener('dragover', (e) => e.preventDefault());

    window.addEventListener('dragleave', (e) => {
      e.preventDefault();
      dragCounter--;
      if (dragCounter <= 0) {
        dragCounter = 0;
        this.dropOverlay.hidden = true;
      }
    });

    window.addEventListener('drop', (e) => {
      e.preventDefault();
      dragCounter = 0;
      this.dropOverlay.hidden = true;
      if (e.dataTransfer?.files && e.dataTransfer.files.length > 0) {
        this.loadFiles(e.dataTransfer.files);
      }
    });
  }

  private bindUI(): void {
    this.btnOrbit.addEventListener('click', () => this.setNavMode('orbit'));
    this.btnWalk.addEventListener('click', () => this.setNavMode('walk'));
    this.btnPathTracer.addEventListener('click', () => this.setPathTracerEnabled(!this.pathTracerEnabled));

    const fileInput = document.getElementById('file-input') as HTMLInputElement;
    document.getElementById('btn-open-file')!.addEventListener('click', () => fileInput.click());
    fileInput.addEventListener('change', () => {
      if (fileInput.files && fileInput.files.length > 0) {
        this.loadFiles(fileInput.files);
      }
      fileInput.value = '';
    });

    document.getElementById('btn-reset-view')!.addEventListener('click', () => {
      if (this.currentRoot) this.frameObject(this.currentRoot);
    });

    this.btnSettings.addEventListener('click', () => {
      const nextHidden = !this.settingsPanel.hidden;
      this.settingsPanel.hidden = nextHidden;
      this.btnSettings.classList.toggle('active', !nextHidden);
    });

    document.getElementById('btn-fullscreen')!.addEventListener('click', () => this.toggleFullscreen());

    const toneSelect = document.getElementById('ctrl-tonemapping') as HTMLSelectElement;
    toneSelect.addEventListener('change', () => {
      const map: Record<string, THREE.ToneMapping> = {
        aces: THREE.ACESFilmicToneMapping,
        agx: THREE.AgXToneMapping,
        neutral: THREE.NeutralToneMapping,
        none: THREE.NoToneMapping,
      };
      this.renderer.toneMapping = map[toneSelect.value] ?? THREE.ACESFilmicToneMapping;
    });

    const expSlider = document.getElementById('ctrl-exposure') as HTMLInputElement;
    const expVal = document.getElementById('val-exposure')!;
    expSlider.addEventListener('input', () => {
      const v = parseFloat(expSlider.value);
      this.renderer.toneMappingExposure = v;
      expVal.textContent = v.toFixed(2);
    });

    const envSlider = document.getElementById('ctrl-env') as HTMLInputElement;
    const envVal = document.getElementById('val-env')!;
    envSlider.addEventListener('input', () => {
      const v = parseFloat(envSlider.value);
      this.scene.environmentIntensity = v;
      envVal.textContent = v.toFixed(2);
    });

    const lmSlider = document.getElementById('ctrl-lightmap') as HTMLInputElement;
    const lmVal = document.getElementById('val-lightmap')!;
    lmSlider.addEventListener('input', () => {
      const v = parseFloat(lmSlider.value);
      lmVal.textContent = v.toFixed(2);
      this.scene.traverse((obj) => {
        if ((obj as THREE.Mesh).isMesh) {
          const mats = Array.isArray((obj as THREE.Mesh).material)
            ? ((obj as THREE.Mesh).material as THREE.Material[])
            : [(obj as THREE.Mesh).material as THREE.Material];
          mats.forEach((m) => {
            if (m && 'lightMapIntensity' in m) {
              (m as THREE.MeshStandardMaterial).lightMapIntensity = v;
            }
          });
        }
      });
    });

    const bloomSlider = document.getElementById('ctrl-bloom') as HTMLInputElement;
    const bloomVal = document.getElementById('val-bloom')!;
    bloomSlider.addEventListener('input', () => {
      const v = parseFloat(bloomSlider.value);
      this.bloomPass.strength = v;
      this.mixPass.material.uniforms.uStreakStrength.value = v;
      bloomVal.textContent = v.toFixed(2);
    });

    const radiusSlider = document.getElementById('ctrl-bloom-radius') as HTMLInputElement;
    const radiusVal = document.getElementById('val-bloom-radius')!;
    radiusSlider.addEventListener('input', () => {
      const v = parseFloat(radiusSlider.value);
      this.bloomPass.radius = v;
      this.mixPass.material.uniforms.uStreakLength.value = v;
      radiusVal.textContent = v.toFixed(2);
    });

    const streakSlider = document.getElementById('ctrl-streak-count') as HTMLInputElement;
    const streakVal = document.getElementById('val-streak-count')!;
    streakSlider.addEventListener('input', () => {
      const v = parseInt(streakSlider.value, 10);
      this.mixPass.material.uniforms.uStreakCount.value = v;
      streakVal.textContent = String(v);
    });

    const aoSlider = document.getElementById('ctrl-ao') as HTMLInputElement;
    const aoVal = document.getElementById('val-ao')!;
    aoSlider.addEventListener('input', () => {
      const v = parseFloat(aoSlider.value);
      this.aoPass.configuration.intensity = v;
      aoVal.textContent = v.toFixed(2);
    });

    const denoiseSlider = document.getElementById('ctrl-denoise') as HTMLInputElement;
    const denoiseVal = document.getElementById('val-denoise')!;
    denoiseSlider.addEventListener('input', () => {
      const v = parseFloat(denoiseSlider.value);
      this.denoiseMat.uniforms.uStrength.value = v;
      denoiseVal.textContent = v.toFixed(2);
    });

    const sunSlider = document.getElementById('ctrl-sun') as HTMLInputElement;
    const sunVal = document.getElementById('val-sun')!;
    sunSlider.addEventListener('input', () => {
      const v = parseFloat(sunSlider.value);
      this.sunLight.intensity = v;
      sunVal.textContent = v.toFixed(2);
    });

    const speedSlider = document.getElementById('ctrl-speed') as HTMLInputElement;
    const speedVal = document.getElementById('val-speed')!;
    speedSlider.addEventListener('input', () => {
      this.walkSpeed = parseFloat(speedSlider.value);
      speedVal.textContent = this.walkSpeed.toFixed(1);
    });
  }

  private toggleFullscreen(): void {
    if (!document.fullscreenElement) {
      document.documentElement.requestFullscreen().catch(() => {});
    } else {
      document.exitFullscreen().catch(() => {});
    }
  }

  private showLoading(text: string): void {
    this.loadingText.textContent = text;
    this.loadingOverlay.hidden = false;
  }

  private hideLoading(): void {
    this.loadingOverlay.hidden = true;
  }

  private updateWalkMovement(dt: number): void {
    if (this.navMode !== 'walk') return;

    const forward = new THREE.Vector3(0, 0, -1).applyQuaternion(this.camera.quaternion);
    forward.y = 0;
    forward.normalize();

    const right = new THREE.Vector3(1, 0, 0).applyQuaternion(this.camera.quaternion);
    right.y = 0;
    right.normalize();

    const move = new THREE.Vector3();
    if (this.keys.has('w') || this.keys.has('arrowup')) move.add(forward);
    if (this.keys.has('s') || this.keys.has('arrowdown')) move.sub(forward);
    if (this.keys.has('d') || this.keys.has('arrowright')) move.add(right);
    if (this.keys.has('a') || this.keys.has('arrowleft')) move.sub(right);
    if (this.keys.has('e')) move.y += 1;
    if (this.keys.has('q')) move.y -= 1;

    if (move.lengthSq() > 0) {
      move.normalize().multiplyScalar(this.walkSpeed * dt);
      this.camera.position.add(move);
    }
  }

  private updateTransition(dt: number): void {
    if (!this.activeTransition) return;

    this.activeTransition.progress = Math.min(1, this.activeTransition.progress + dt * 1.8);
    const t = 1 - Math.pow(1 - this.activeTransition.progress, 3);

    this.camera.position.lerpVectors(this.activeTransition.startPos, this.activeTransition.endPos, t);
    this.orbit.target.lerpVectors(this.activeTransition.startTarget, this.activeTransition.endTarget, t);
    this.camera.fov = THREE.MathUtils.lerp(this.activeTransition.startFov, this.activeTransition.endFov, t);
    this.camera.updateProjectionMatrix();
    this.camera.lookAt(this.orbit.target);

    if (this.activeTransition.progress >= 1) {
      this.syncWalkOrientationFromCamera();
      this.activeTransition = null;
    }
  }

  private renderSelectiveBloom(): void {
    // Escurece tudo que NÃO está na BLOOM_LAYER
    this.savedBackground = this.scene.background;
    this.scene.background = new THREE.Color(0x000000);
    this.scene.traverse((obj) => {
      if ((obj as THREE.Mesh).isMesh && !this.bloomLayer.test(obj.layers)) {
        const mesh = obj as THREE.Mesh;
        this.savedMaterials.set(mesh.uuid, mesh.material);
        mesh.material = this.darkMaterial;
      }
    });

    this.bloomComposer.render();

    // Restaura materiais e fundo
    this.scene.background = this.savedBackground;
    this.scene.traverse((obj) => {
      if ((obj as THREE.Mesh).isMesh && this.savedMaterials.has(obj.uuid)) {
        const mesh = obj as THREE.Mesh;
        mesh.material = this.savedMaterials.get(mesh.uuid)!;
        this.savedMaterials.delete(mesh.uuid);
      }
    });

    this.finalComposer.render();
  }

  private animate = (): void => {
    requestAnimationFrame(this.animate);
    const dt = Math.min(this.clock.getDelta(), 0.1);

    this.updateTransition(dt);
    this.updateWalkMovement(dt);

    if (this.navMode === 'orbit' && !this.activeTransition) {
      this.orbit.update();
    }

    if (this.pathTracerEnabled && !this.pathTracerDirty) {
      this.pathTracer.renderSample();
      const samples = Math.floor(this.pathTracer.samples);
      this.ptSamplesEl.textContent = String(samples);

      // Aplica o Denoiser bilateral em tempo real sobre a saída do Path Tracer
      const ptTarget = (this.pathTracer as unknown as { _pathTracer?: { target?: THREE.WebGLRenderTarget } })._pathTracer?.target;
      if (ptTarget?.texture) {
        this.denoiseMat.uniforms.tDiffuse.value = ptTarget.texture;
        this.denoiseMat.uniforms.uSamples.value = Math.max(1, samples);
        this.renderer.setRenderTarget(null);
        this.renderer.render(this.denoiseScene, this.denoiseCam);
      } else {
        this.pathTracer.renderToCanvas = true;
      }
    } else {
      this.renderSelectiveBloom();
    }
  };
}

new MiraiGLBViewer();
