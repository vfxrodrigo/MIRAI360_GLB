import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { DRACOLoader } from 'three/examples/jsm/loaders/DRACOLoader.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import './style.css';

type NavMode = 'orbit' | 'walk';

interface Viewpoint {
  name: string;
  position: THREE.Vector3;
  target: THREE.Vector3;
  fov: number;
}

class MiraiGLBViewer {
  private container: HTMLElement;
  private renderer: THREE.WebGLRenderer;
  private scene: THREE.Scene;
  private camera: THREE.PerspectiveCamera;
  private orbit: OrbitControls;
  private loader: GLTFLoader;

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

  constructor() {
    this.container = document.getElementById('canvas-container')!;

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
    this.scene.background = new THREE.Color(0x11151d);

    const pmrem = new THREE.PMREMGenerator(this.renderer);
    const envTex = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
    this.scene.environment = envTex;
    this.scene.environmentIntensity = 0.8;
    pmrem.dispose();

    // Camera
    this.camera = new THREE.PerspectiveCamera(55, window.innerWidth / window.innerHeight, 0.05, 1000);
    this.camera.position.set(4.5, 2.2, 5.5);

    // OrbitControls
    this.orbit = new OrbitControls(this.camera, this.renderer.domElement);
    this.orbit.enableDamping = true;
    this.orbit.dampingFactor = 0.06;
    this.orbit.maxDistance = 200;
    this.orbit.target.set(0, 1.3, 0);

    // GLTF + Draco Loader
    this.loader = new GLTFLoader();
    const draco = new DRACOLoader();
    draco.setDecoderPath('https://www.gstatic.com/draco/versioned/decoders/1.5.7/');
    this.loader.setDRACOLoader(draco);

    this.bindEvents();
    this.bindUI();

    // Load model from URL param (?model=...) or show architectural demo room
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

    // Floor
    const floorMat = new THREE.MeshStandardMaterial({ color: 0x2b303a, roughness: 0.45, metalness: 0.05 });
    const floor = new THREE.Mesh(new THREE.PlaneGeometry(10, 10), floorMat);
    floor.rotation.x = -Math.PI / 2;
    floor.receiveShadow = true;
    group.add(floor);

    // Back & Side Walls
    const wallMat = new THREE.MeshStandardMaterial({ color: 0xd8dce3, roughness: 0.85, metalness: 0.0 });
    const backWall = new THREE.Mesh(new THREE.BoxGeometry(10, 3.6, 0.2), wallMat);
    backWall.position.set(0, 1.8, -5);
    backWall.receiveShadow = true;
    group.add(backWall);

    const leftWall = new THREE.Mesh(new THREE.BoxGeometry(0.2, 3.6, 10), wallMat);
    leftWall.position.set(-5, 1.8, 0);
    leftWall.receiveShadow = true;
    group.add(leftWall);

    // Architectural Pedestal + Glass Sculpture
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

    // Emissive Lightbox Panel (Mirai360 stand style)
    const lightbox = new THREE.Mesh(
      new THREE.BoxGeometry(2.6, 1.6, 0.08),
      new THREE.MeshStandardMaterial({
        color: 0x1c2838,
        emissive: 0x38bdf8,
        emissiveIntensity: 0.5,
        roughness: 0.3,
      })
    );
    lightbox.position.set(0, 1.9, -4.85);
    group.add(lightbox);

    // Lights
    const keyLight = new THREE.DirectionalLight(0xfff4e6, 2.2);
    keyLight.position.set(5, 7, 5);
    keyLight.castShadow = true;
    keyLight.shadow.mapSize.set(2048, 2048);
    keyLight.shadow.bias = -0.0005;
    group.add(keyLight);

    const fillLight = new THREE.HemisphereLight(0xdbeafe, 0x1e293b, 0.6);
    group.add(fillLight);

    this.setSceneRoot(group, 'Cena de Demonstração (Arraste um .glb)');
    this.viewpoints = [
      { name: 'Vista Geral', position: new THREE.Vector3(4.5, 2.2, 5.5), target: new THREE.Vector3(0, 1.3, -1), fov: 55 },
      { name: 'Altura do Olho (1.65m)', position: new THREE.Vector3(0, 1.65, 3.8), target: new THREE.Vector3(0, 1.5, -1), fov: 60 },
      { name: 'Detalhe Vidro PBR', position: new THREE.Vector3(1.8, 1.75, 0.8), target: new THREE.Vector3(0, 1.5, -1), fov: 45 },
    ];
    this.renderViewpointsUI();
  }

  private setSceneRoot(root: THREE.Object3D, name: string): void {
    if (this.currentRoot) {
      this.scene.remove(this.currentRoot);
    }
    this.currentRoot = root;
    this.scene.add(root);
    this.sceneNameEl.textContent = name;
    this.updateSceneStats(root);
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

    this.sceneStatsEl.innerHTML =
      `Malhas: <strong>${meshes}</strong> · Triângulos: <strong>${Math.round(triangles).toLocaleString('pt-BR')}</strong><br/>` +
      `Materiais com Lightmap: <strong>${lightmapped}</strong>`;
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

  private loadModelFromFile(file: File): void {
    const url = URL.createObjectURL(file);
    this.showLoading(`Carregando ${file.name}...`);
    this.loader.load(
      url,
      (gltf) => {
        URL.revokeObjectURL(url);
        this.onGltfLoaded(gltf.scene, gltf.cameras, file.name);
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
  }

  private onGltfLoaded(root: THREE.Group, cameras: THREE.Camera[], label: string): void {
    root.traverse((obj) => {
      if ((obj as THREE.Mesh).isMesh) {
        obj.castShadow = true;
        obj.receiveShadow = true;
      }
    });

    this.setSceneRoot(root, label);
    this.frameObject(root);

    // Extract embedded cameras as Viewpoints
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
    const dist = Math.max(maxDim * 1.4, 2.0);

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
    });

    // Keyboard controls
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

    // Mouse look in Walk mode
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

    // Drag & Drop .glb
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
      const file = e.dataTransfer?.files?.[0];
      if (file && (file.name.toLowerCase().endsWith('.glb') || file.name.toLowerCase().endsWith('.gltf'))) {
        this.loadModelFromFile(file);
      }
    });
  }

  private bindUI(): void {
    this.btnOrbit.addEventListener('click', () => this.setNavMode('orbit'));
    this.btnWalk.addEventListener('click', () => this.setNavMode('walk'));

    const fileInput = document.getElementById('file-input') as HTMLInputElement;
    document.getElementById('btn-open-file')!.addEventListener('click', () => fileInput.click());
    fileInput.addEventListener('change', () => {
      const file = fileInput.files?.[0];
      if (file) this.loadModelFromFile(file);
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

    // Visual controls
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
    const t = 1 - Math.pow(1 - this.activeTransition.progress, 3); // easeOutCubic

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

  private animate = (): void => {
    requestAnimationFrame(this.animate);
    const dt = Math.min(this.clock.getDelta(), 0.1);

    this.updateTransition(dt);
    this.updateWalkMovement(dt);

    if (this.navMode === 'orbit' && !this.activeTransition) {
      this.orbit.update();
    }

    this.renderer.render(this.scene, this.camera);
  };
}

new MiraiGLBViewer();
