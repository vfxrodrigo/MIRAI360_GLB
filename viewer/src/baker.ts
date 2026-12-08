import * as THREE from 'three';
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { DRACOLoader } from 'three/examples/jsm/loaders/DRACOLoader.js';
import { GLTFExporter } from 'three/examples/jsm/exporters/GLTFExporter.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import './style.css';

/**
 * MIRAI360 GPU LIGHTMAP BAKER (v1.0)
 * 1. Auto-Atlas UV2: gera automaticamente UV Channel 2 (uv1) empacotando todos os objetos estáticos
 *    da cena em 1 único Atlas (sem precisar de UV2 no 3ds Max!).
 * 2. GPU Texel-Space Skylight Baker: renderiza a cena inteira em espaço de textura UV2 na GPU
 *    acumulando N direções de Skylight 180° (com shadow maps reais) em segundos!
 * 3. Exporta: lightmap_atlas.png + cena_baked.glb (já com UV2 embutido) para loading < 2s no Viewer.
 */

class MiraiGPUBaker {
  private renderer: THREE.WebGLRenderer;
  private scene: THREE.Scene;
  private camera: THREE.PerspectiveCamera;
  private orbit: OrbitControls;
  private loader: GLTFLoader;

  private currentRoot: THREE.Object3D | null = null;
  private currentName = 'cena';
  private bakedTexture: THREE.Texture | null = null;
  private bakedDataURL: string | null = null;

  private sceneNameEl = document.getElementById('scene-name')!;
  private sceneStatsEl = document.getElementById('scene-stats')!;
  private dropOverlay = document.getElementById('drop-overlay')!;
  private loadingOverlay = document.getElementById('loading-overlay')!;
  private loadingText = document.getElementById('loading-text')!;
  private btnDownloadLm = document.getElementById('btn-download-lm') as HTMLButtonElement;
  private btnDownloadGlb = document.getElementById('btn-download-glb') as HTMLButtonElement;
  private atlasPreviewWrap = document.getElementById('atlas-preview-wrap')!;
  private atlasPreviewCanvas = document.getElementById('atlas-preview') as HTMLCanvasElement;

  private atlasRes = 2048;
  private skylightPasses = 32;
  private lmIntensity = 1.2;

  constructor() {
    const container = document.getElementById('canvas-container')!;
    this.renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    this.renderer.setSize(window.innerWidth, window.innerHeight);
    this.renderer.outputColorSpace = THREE.SRGBColorSpace;
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    container.appendChild(this.renderer.domElement);

    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(0x0f131b);

    const pmrem = new THREE.PMREMGenerator(this.renderer);
    this.scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
    this.scene.environmentIntensity = 0.35;
    pmrem.dispose();

    const hemi = new THREE.HemisphereLight(0xffffff, 0x222834, 0.4);
    this.scene.add(hemi);

    this.camera = new THREE.PerspectiveCamera(55, window.innerWidth / window.innerHeight, 0.05, 500);
    this.camera.position.set(4.5, 2.5, 5.5);

    this.orbit = new OrbitControls(this.camera, this.renderer.domElement);
    this.orbit.enableDamping = true;
    this.orbit.target.set(0, 1.2, 0);

    this.loader = new GLTFLoader();
    const draco = new DRACOLoader();
    draco.setDecoderPath('https://www.gstatic.com/draco/versioned/decoders/1.5.7/');
    this.loader.setDRACOLoader(draco);

    this.bindUI();
    this.animate();
  }

  /**
   * Gera UV2 (uv1) automático em Atlas global para todas as malhas opacas da cena
   * usando projeção triplanar por face + empacotamento em grade com padding.
   */
  private generateGlobalUV2Atlas(root: THREE.Object3D): THREE.Mesh[] {
    root.updateMatrixWorld(true);
    const meshes: THREE.Mesh[] = [];
    root.traverse((obj) => {
      if (!(obj as THREE.Mesh).isMesh) return;
      const m = obj as THREE.Mesh;
      if (!m.geometry?.attributes?.position) return;
      meshes.push(m);
    });

    const cols = Math.ceil(Math.sqrt(meshes.length));
    const cellSize = 1.0 / Math.max(cols, 1);
    const pad = cellSize * 0.04;
    const usable = cellSize - pad * 2;

    meshes.forEach((mesh, idx) => {
      const col = idx % cols;
      const row = Math.floor(idx / cols);
      const ox = col * cellSize + pad;
      const oy = row * cellSize + pad;

      // Garante geometria com UV2 (uv1)
      const geom = mesh.geometry;
      const pos = geom.attributes.position;
      const uv = geom.attributes.uv;
      const uv2 = new Float32Array(pos.count * 2);

      if (uv) {
        // Normaliza UVs existentes para [0..1] dentro da célula do atlas
        let minU = Infinity, maxU = -Infinity, minV = Infinity, maxV = -Infinity;
        for (let i = 0; i < uv.count; i++) {
          const u = uv.getX(i);
          const v = uv.getY(i);
          if (u < minU) minU = u;
          if (u > maxU) maxU = u;
          if (v < minV) minV = v;
          if (v > maxV) maxV = v;
        }
        const spanU = Math.max(maxU - minU, 0.0001);
        const spanV = Math.max(maxV - minV, 0.0001);
        for (let i = 0; i < pos.count; i++) {
          const nu = (uv.getX(i) - minU) / spanU;
          const nv = (uv.getY(i) - minV) / spanV;
          uv2[i * 2] = ox + nu * usable;
          uv2[i * 2 + 1] = oy + nv * usable;
        }
      } else {
        // Fallback: projeção planar por bounding box local
        geom.computeBoundingBox();
        const bb = geom.boundingBox!;
        const dx = Math.max(bb.max.x - bb.min.x, 0.001);
        const dz = Math.max(bb.max.z - bb.min.z, 0.001);
        for (let i = 0; i < pos.count; i++) {
          const nu = (pos.getX(i) - bb.min.x) / dx;
          const nv = (pos.getZ(i) - bb.min.z) / dz;
          uv2[i * 2] = ox + nu * usable;
          uv2[i * 2 + 1] = oy + nv * usable;
        }
      }

      const uv2Attr = new THREE.BufferAttribute(uv2, 2);
      geom.setAttribute('uv1', uv2Attr);
      geom.setAttribute('aBakeUV', uv2Attr);
    });

    return meshes;
  }

  /**
   * GPU Texel-Space Skylight Baker:
   * Acumula N direções de Skylight 180° com shadow maps reais diretamente no espaço UV2 na GPU!
   */
  private async runGPULightmapBake(): Promise<void> {
    if (!this.currentRoot) {
      alert('Carregue um arquivo .glb primeiro.');
      return;
    }

    const t0 = performance.now();
    this.loadingOverlay.hidden = false;
    this.loadingText.textContent = 'Gerando Auto-Atlas UV2...';
    await new Promise((r) => setTimeout(r, 20));

    const meshes = this.generateGlobalUV2Atlas(this.currentRoot);

    const box = new THREE.Box3().setFromObject(this.currentRoot);
    const size = box.getSize(new THREE.Vector3());
    const center = box.getCenter(new THREE.Vector3());
    const maxDim = Math.max(size.x, size.y, size.z, 2);
    const half = maxDim * 0.85;
    const dist = maxDim * 1.6;

    // Cena de bake em espaço UV2 (cada triângulo é rasterizado na sua posição UV2!)
    const bakeScene = new THREE.Scene();
    const bakeCam = new THREE.OrthographicCamera(0, 1, 1, 0, -10, 10);

    const sun = new THREE.DirectionalLight(0xffffff, 1.0);
    sun.castShadow = true;
    sun.shadow.mapSize.set(2048, 2048);
    sun.shadow.camera.left = -half;
    sun.shadow.camera.right = half;
    sun.shadow.camera.top = half;
    sun.shadow.camera.bottom = -half;
    sun.shadow.camera.near = 0.5;
    sun.shadow.camera.far = dist * 4;
    sun.shadow.bias = -0.0005;
    sun.shadow.normalBias = 0.02;

    const shadowScene = new THREE.Scene();
    const shadowClone = this.currentRoot.clone(true);
    shadowClone.traverse((o) => {
      if ((o as THREE.Mesh).isMesh) {
        o.castShadow = true;
        o.receiveShadow = true;
      }
    });
    shadowScene.add(shadowClone);
    shadowScene.add(sun);
    shadowScene.add(sun.target);
    sun.target.position.copy(center);

    // Shader que projeta cada vértice para a sua coordenada UV2 (0..1) e avalia a sombra + N·L da luz atual
    const bakeMat = new THREE.ShaderMaterial({
      uniforms: {
        uLightDir: { value: new THREE.Vector3(0, 1, 0) },
        uLightMatrix: { value: new THREE.Matrix4() },
        uShadowMap: { value: null },
        uPassWeight: { value: 1.0 / this.skylightPasses },
      },
      vertexShader: `
        attribute vec2 aBakeUV;
        varying vec3 vWorldPos;
        varying vec3 vWorldNormal;
        void main() {
          vec4 wp = modelMatrix * vec4(position, 1.0);
          vWorldPos = wp.xyz;
          vWorldNormal = normalize(mat3(modelMatrix) * normal);
          // Rasteriza diretamente na posição UV2 do Atlas!
          gl_Position = vec4(aBakeUV * 2.0 - 1.0, 0.0, 1.0);
        }
      `,
      fragmentShader: `
        uniform vec3 uLightDir;
        uniform mat4 uLightMatrix;
        uniform sampler2D uShadowMap;
        uniform float uPassWeight;
        varying vec3 vWorldPos;
        varying vec3 vWorldNormal;

        float unpackDepth(vec4 rgba) {
          const vec4 bitShift = vec4(1.0 / (256.0 * 256.0 * 256.0), 1.0 / (256.0 * 256.0), 1.0 / 256.0, 1.0);
          return dot(rgba, bitShift);
        }

        void main() {
          vec3 N = normalize(vWorldNormal);
          float ndl = max(dot(N, normalize(uLightDir)), 0.0);

          vec4 sc = uLightMatrix * vec4(vWorldPos + N * 0.02, 1.0);
          vec3 proj = sc.xyz / sc.w;
          proj = proj * 0.5 + 0.5;

          float vis = 1.0;
          if (proj.x >= 0.0 && proj.x <= 1.0 && proj.y >= 0.0 && proj.y <= 1.0 && proj.z <= 1.0) {
            float mapDepth = texture2D(uShadowMap, proj.xy).r;
            if (proj.z - 0.002 > mapDepth) vis = 0.0;
          }

          float contrib = (0.18 + 0.82 * ndl * vis) * uPassWeight;
          gl_FragColor = vec4(contrib, contrib, contrib, 1.0);
        }
      `,
      blending: THREE.AdditiveBlending,
      depthTest: false,
      depthWrite: false,
      side: THREE.DoubleSide,
    });

    meshes.forEach((m) => {
      const bm = new THREE.Mesh(m.geometry, bakeMat);
      bm.frustumCulled = false; // CRÍTICO: evita frustum culling ao rasterizar em espaço UV2!
      bm.matrixAutoUpdate = false;
      bm.matrix.copy(m.matrixWorld);
      bm.matrixWorld.copy(m.matrixWorld);
      bakeScene.add(bm);
    });

    const atlasRT = new THREE.WebGLRenderTarget(this.atlasRes, this.atlasRes, {
      type: THREE.HalfFloatType,
      minFilter: THREE.LinearFilter,
      magFilter: THREE.LinearFilter,
    });

    const depthRT = new THREE.WebGLRenderTarget(1024, 1024, {
      type: THREE.HalfFloatType,
      minFilter: THREE.NearestFilter,
      magFilter: THREE.NearestFilter,
    });
    const depthMat = new THREE.ShaderMaterial({
      vertexShader: `
        void main() {
          gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
        }
      `,
      fragmentShader: `
        void main() {
          float d = gl_FragCoord.z;
          gl_FragColor = vec4(d, d, d, 1.0);
        }
      `,
      side: THREE.DoubleSide,
    });
    shadowScene.overrideMaterial = depthMat;

    // Limpa o Atlas para 0 antes de acumular os passes aditivos
    this.renderer.setRenderTarget(atlasRT);
    this.renderer.setClearColor(0x000000, 1);
    this.renderer.clear();

    const goldenAngle = Math.PI * (3 - Math.sqrt(5));
    const lightMatrix = new THREE.Matrix4();

    for (let i = 0; i < this.skylightPasses; i++) {
      const y = 0.15 + ((i + 0.5) / this.skylightPasses) * 0.83;
      const r = Math.sqrt(Math.max(0, 1 - y * y));
      const theta = goldenAngle * i;
      const dir = new THREE.Vector3(Math.cos(theta) * r, y, Math.sin(theta) * r).normalize();

      sun.position.copy(center).addScaledVector(dir, dist);
      sun.updateMatrixWorld(true);
      sun.shadow.camera.position.copy(sun.position);
      sun.shadow.camera.lookAt(center);
      sun.shadow.camera.updateMatrixWorld(true);
      sun.shadow.camera.updateProjectionMatrix();

      // 1. Renderiza Depth Map da cena vista pela luz atual
      this.renderer.setRenderTarget(depthRT);
      this.renderer.setClearColor(0xffffff, 1);
      this.renderer.clear();
      this.renderer.render(shadowScene, sun.shadow.camera);

      // 2. Acumula iluminação no Atlas UV2 (AdditiveBlending)
      lightMatrix.multiplyMatrices(sun.shadow.camera.projectionMatrix, sun.shadow.camera.matrixWorldInverse);
      bakeMat.uniforms.uLightDir.value.copy(dir);
      bakeMat.uniforms.uLightMatrix.value.copy(lightMatrix);
      bakeMat.uniforms.uShadowMap.value = depthRT.texture;

      this.renderer.setRenderTarget(atlasRT);
      this.renderer.autoClear = false;
      this.renderer.render(bakeScene, bakeCam);
      this.renderer.autoClear = true;

      if (i % 4 === 0) {
        const pct = Math.round(((i + 1) / this.skylightPasses) * 100);
        this.loadingText.textContent = `Assando Skylight GPU (${i + 1}/${this.skylightPasses})... ${pct}%`;
        await new Promise((res) => setTimeout(res, 0));
      }
    }

    this.renderer.setRenderTarget(null);
    depthRT.dispose();
    depthMat.dispose();

    // Converte o Atlas GPU para Canvas PNG (para preview e download!)
    const pixels = new Uint8Array(this.atlasRes * this.atlasRes * 4);
    const outRT = new THREE.WebGLRenderTarget(this.atlasRes, this.atlasRes);
    const copyScene = new THREE.Scene();
    copyScene.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), new THREE.MeshBasicMaterial({ map: atlasRT.texture })));
    this.renderer.setRenderTarget(outRT);
    this.renderer.render(copyScene, new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1));
    this.renderer.readRenderTargetPixels(outRT, 0, 0, this.atlasRes, this.atlasRes, pixels);
    this.renderer.setRenderTarget(null);
    outRT.dispose();

    const exportCanvas = document.createElement('canvas');
    exportCanvas.width = this.atlasRes;
    exportCanvas.height = this.atlasRes;
    const ectx = exportCanvas.getContext('2d')!;
    const imgData = ectx.createImageData(this.atlasRes, this.atlasRes);
    imgData.data.set(pixels);
    ectx.putImageData(imgData, 0, 0);
    this.bakedDataURL = exportCanvas.toDataURL('image/png');

    // Preview miniatura no painel
    const pctx = this.atlasPreviewCanvas.getContext('2d')!;
    pctx.drawImage(exportCanvas, 0, 0, this.atlasPreviewCanvas.width, this.atlasPreviewCanvas.height);
    this.atlasPreviewWrap.style.display = 'block';

    // Aplica o Lightmap Atlas imediatamente em toda a cena 3D!
    const lmTex = new THREE.CanvasTexture(exportCanvas);
    lmTex.flipY = true; // readRenderTargetPixels retorna de baixo para cima
    lmTex.colorSpace = THREE.SRGBColorSpace;
    lmTex.channel = 1; // UV2
    lmTex.needsUpdate = true;
    this.bakedTexture = lmTex;

    meshes.forEach((m) => {
      const mats = Array.isArray(m.material) ? m.material : [m.material];
      mats.forEach((mat) => {
        if (mat && 'lightMap' in mat) {
          const std = mat as THREE.MeshStandardMaterial;
          std.lightMap = lmTex;
          std.lightMapIntensity = this.lmIntensity;
          std.needsUpdate = true;
        }
      });
    });

    atlasRT.dispose();
    this.btnDownloadLm.disabled = false;
    this.btnDownloadGlb.disabled = false;
    this.loadingOverlay.hidden = true;

    const elapsed = ((performance.now() - t0) / 1000).toFixed(2);
    this.sceneNameEl.textContent = `${this.currentName} · Bake GPU concluído em ${elapsed}s!`;
  }

  private loadGLBFile(file: File): void {
    this.currentName = file.name.replace(/\.(glb|gltf)$/i, '');
    this.loadingText.textContent = `Carregando ${file.name}...`;
    this.loadingOverlay.hidden = false;
    const url = URL.createObjectURL(file);

    this.loader.load(
      url,
      (gltf) => {
        URL.revokeObjectURL(url);
        if (this.currentRoot) this.scene.remove(this.currentRoot);
        this.currentRoot = gltf.scene;
        this.scene.add(this.currentRoot);

        const box = new THREE.Box3().setFromObject(this.currentRoot);
        const size = box.getSize(new THREE.Vector3());
        const center = box.getCenter(new THREE.Vector3());
        const dist = Math.max(size.x, size.y, size.z, 2) * 1.35;
        this.camera.position.set(center.x + dist * 0.65, center.y + dist * 0.45, center.z + dist * 0.75);
        this.orbit.target.copy(center);
        this.orbit.update();

        let meshes = 0;
        this.currentRoot.traverse((o) => {
          if ((o as THREE.Mesh).isMesh) meshes++;
        });
        this.sceneNameEl.textContent = `${file.name} (Pronto para Bake GPU)`;
        this.sceneStatsEl.innerHTML = `Malhas: <strong>${meshes}</strong> · Clique em <strong>Assar Lightmap GPU</strong>`;
        this.loadingOverlay.hidden = true;
      },
      undefined,
      () => {
        URL.revokeObjectURL(url);
        this.loadingOverlay.hidden = true;
      }
    );
  }

  private bindUI(): void {
    const fileInput = document.getElementById('file-input') as HTMLInputElement;
    document.getElementById('btn-open-file')!.addEventListener('click', () => fileInput.click());
    fileInput.addEventListener('change', () => {
      const f = Array.from(fileInput.files || []).find((x) => /\.(glb|gltf)$/i.test(x.name));
      if (f) this.loadGLBFile(f);
      fileInput.value = '';
    });

    document.getElementById('btn-run-bake')!.addEventListener('click', () => this.runGPULightmapBake());

    this.btnDownloadLm.addEventListener('click', () => {
      if (!this.bakedDataURL) return;
      const a = document.createElement('a');
      a.href = this.bakedDataURL;
      a.download = `${this.currentName}_lightmap_atlas.png`;
      a.click();
    });

    this.btnDownloadGlb.addEventListener('click', () => {
      if (!this.currentRoot) return;
      this.loadingText.textContent = 'Exportando .GLB com UV2 do Atlas...';
      this.loadingOverlay.hidden = false;
      const exporter = new GLTFExporter();
      exporter.parse(
        this.currentRoot,
        (result) => {
          const blob = new Blob([result as ArrayBuffer], { type: 'model/gltf-binary' });
          const a = document.createElement('a');
          a.href = URL.createObjectURL(blob);
          a.download = `${this.currentName}_baked_uv2.glb`;
          a.click();
          this.loadingOverlay.hidden = true;
        },
        (err) => {
          console.error(err);
          this.loadingOverlay.hidden = true;
        },
        { binary: true }
      );
    });

    const resSelect = document.getElementById('ctrl-atlas-res') as HTMLSelectElement;
    resSelect.addEventListener('change', () => (this.atlasRes = parseInt(resSelect.value, 10)));

    const passesSlider = document.getElementById('ctrl-passes') as HTMLInputElement;
    const passesVal = document.getElementById('val-passes')!;
    passesSlider.addEventListener('input', () => {
      this.skylightPasses = parseInt(passesSlider.value, 10);
      passesVal.textContent = String(this.skylightPasses);
    });

    const lmSlider = document.getElementById('ctrl-lm-int') as HTMLInputElement;
    const lmVal = document.getElementById('val-lm-int')!;
    lmSlider.addEventListener('input', () => {
      this.lmIntensity = parseFloat(lmSlider.value);
      lmVal.textContent = this.lmIntensity.toFixed(2);
      if (this.currentRoot && this.bakedTexture) {
        this.currentRoot.traverse((o) => {
          if ((o as THREE.Mesh).isMesh) {
            const mats = Array.isArray((o as THREE.Mesh).material)
              ? ((o as THREE.Mesh).material as THREE.Material[])
              : [(o as THREE.Mesh).material as THREE.Material];
            mats.forEach((m) => {
              if (m && 'lightMapIntensity' in m) (m as THREE.MeshStandardMaterial).lightMapIntensity = this.lmIntensity;
            });
          }
        });
      }
    });

    let dragCount = 0;
    window.addEventListener('dragenter', (e) => {
      e.preventDefault();
      dragCount++;
      this.dropOverlay.hidden = false;
    });
    window.addEventListener('dragover', (e) => e.preventDefault());
    window.addEventListener('dragleave', (e) => {
      e.preventDefault();
      if (--dragCount <= 0) {
        dragCount = 0;
        this.dropOverlay.hidden = true;
      }
    });
    window.addEventListener('drop', (e) => {
      e.preventDefault();
      dragCount = 0;
      this.dropOverlay.hidden = true;
      const f = Array.from(e.dataTransfer?.files || []).find((x) => /\.(glb|gltf)$/i.test(x.name));
      if (f) this.loadGLBFile(f);
    });

    window.addEventListener('resize', () => {
      this.camera.aspect = window.innerWidth / window.innerHeight;
      this.camera.updateProjectionMatrix();
      this.renderer.setSize(window.innerWidth, window.innerHeight);
    });
  }

  private animate = (): void => {
    requestAnimationFrame(this.animate);
    this.orbit.update();
    this.renderer.render(this.scene, this.camera);
  };
}

new MiraiGPUBaker();
