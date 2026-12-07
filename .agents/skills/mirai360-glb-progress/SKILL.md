---
name: mirai360-glb-progress
description: Histórico completo, arquitetura técnica consolidada e estado atual do projeto MIRAI360_GLB (Exportador 3ds Max v2/v3 + Viewer WebGPU SSGI/Multi-Scale GTAO + Viewer WebGL/Path Tracer).
---

# Mirai360 GLB — Arquitetura e Progresso Consolidado

Repositório oficial: `https://github.com/vfxrodrigo/MIRAI360_GLB`

---

## 1. Visão Geral da Arquitetura

O projeto **Mirai360 GLB** implementa um pipeline ponta a ponta de **3ds Max (Corona Render / V-Ray) → `.glb` + `_metadata.json` → Visualizador Web Fotorrealista em Tempo Real (WebGPU + WebGL)**, sem exigir lightmap bake manual para estandes dinâmicos.

```
[3ds Max 2023–2026 (Corona / V-Ray)]
        │
        ▼  max-exporter/Mirai360_GLB_Exporter_v2.ms
[.glb (glTF 2.0 + Draco) + <nome>_metadata.json + textures/]
        │
        ▼  viewer/ (Vite + TypeScript + Three.js WebGPU / WebGL)
[http://localhost:5173/webgpu.html  — WebGPU SSGI + 4-Layer GTAO + Light Sets + Confined Bloom]
[http://localhost:5173/             — WebGL + N8AO + Selective Bloom + GPU Path Tracer]
```

---

## 2. Exportador 3ds Max (`max-exporter/`)

### `Mirai360_GLB_Exporter_v2.ms` (Produção Principal)
Consolida as melhores práticas dos scripts de `RESOURCE/` e todas as lições de estabilidade do `MIRAI360_OMINI`:
- **Identidade segura de nós:** usa exclusivamente `getHandleByAnim` (nunca `.handle`, evitando colisão com `Teapot.handle`).
- **Fluxo não-destrutivo:** trabalha sobre clones temporários, apaga os clones no final e restaura a seleção e a UI mesmo em caso de erro.
- **Colisão de materiais:** gera aliases estáveis `nome__M<handle>` e preserva **Multi/Sub-Object** preenchendo slots vazios.
- **Materiais compostos:** desembrulha `CoronaLayeredMtl`, `VRayBlendMtl`, `Blend` e `Shell_Material` via `baseMtl`.
- **Crop físico de bitmaps (`Cropping/Placement`):** detecta `apply/clipu..h` (`Bitmaptexture`) e `cropOn/cropU..H` (`CoronaBitmap`) e recorta fisicamente em `_crop.png` com `pasteBitmap`.
- **Tradução PBR Corona (`CoronaLegacyMtl` & `CoronaPhysicalMtl`) / V-Ray:**
  - Respeita `levelDiffuse` / `baseLevel` e `levelReflect` (evita brilho artificial em materiais foscos e não atribui mapas de Glossiness sem inversão em materiais foscos).
  - Detecta **Vidro** (`refractionAmount > 0.25` ou nome `*vidro*`/`*glass*`) e **Cromado** (`metalnessMode == 1`, `baseIor >= 3`, `fresnelIor >= 3`, `*crom*`/`*chrom*`/`*inox*`), gravando em `materialPresets`.
  - **Light Materials (`CoronaLightMtl` / `VRayLightMtl`):** emissão calibrada em 35% + registro em `emissiveMaterials`.
  - **Folhagens:** `translucencyFraction > 0.05` → `doubleSided = on`.
- **Metadados JSON (`<nome>_metadata.json`):**
  - `bboxMin` / `bboxMax`: alinhamento automático de escala entre 3ds Max (qualquer unidade) e glTF (metros).
  - `lights`: `instanceGroup` (agrupamento real por `baseObject` handle), `shape` (`sphere`/`rectangle`/`disc`/`cylinder`), `pos`, `dir` (`-transform.row3`), `width`, `height`, `coneAngle` (da `directionality`), `rgb` (Kelvin → RGB físico Tanner Helland), `intensity`, `visible` (`visibleDirectly` / `not invisible`).
  - `emissiveMaterials`, `materialPresets` (`glass`, `chrome`) e `cameras` (livres e com alvo).

### `Mirai360_GLB_Lightmap_Baker_v3.ms` (Experimental — Estilo Shapespark)
- Geração automática de UV Channel 2 (`Unwrap_UVW` Flatten) + Render to Texture (`Corona_RawTotalLighting` / `VRayRawTotalLightingMap`) em `lightmaps/<objeto>_lm.jpg`.

---

## 3. Visualizador Web (`viewer/`)

Atalho executável Windows na raiz: **`Abrir_Mirai360_Viewer.bat`** (inicia Vite na porta `5173` e abre o navegador).

### A) Viewer WebGPU — `viewer/webgpu.html` + `viewer/src/webgpu.ts` (Motor Principal Atual)
- **WebGPURenderer + TSL MRT (`output`, `diffuseColor`, `normalView`, `emissive`)** com fallback automático para WebGL2.
- **4 Camadas Simultâneas de Ambient Occlusion (Multi-Scale GTAO):**
  - `AO 1 — Fino (1–15 cm)` (`radius: 0.08m`, `16 samples`, padrão `1.85`)
  - `AO 2 — Médio (15–35 cm)` (`radius: 0.25m`, `16 samples`, padrão `1.55`)
  - `AO 3 — Amplo (35–80 cm)` (`radius: 0.60m`, `16 samples`, padrão `1.25`)
  - `AO 4 — Ambiente (80–160 cm)` (`radius: 1.20m`, `16 samples`, padrão `1.00`)
  - Combinadas e limpas em tempo real pelo **`DenoiseNode`** guiado por Depth + Normal (sem flicker ao girar) + **`FXAANode`** (sem tremor de sub-pixel).
- **SSGI em tempo real (`SSGINode` + `DenoiseNode`):** rebatimento de luz/cor em tempo real com slider `GI (Rebatimento)`.
- **Materiais Nativos (`applyNativeMaterialPresets`):**
  - **Vidro Cristal:** `MeshPhysicalMaterial` (`color: 0x0a141c`, `opacity: 0.14`, `roughness: 0.02`, `clearcoat: 1.0`, `envMapIntensity: 3.0`, `depthWrite: true` para não herdar AO escuro de baixo).
  - **Cromado Espelhado:** `metalness: 1.0`, `roughness: 0.05`, `clearcoat: 1.0`, `envMapIntensity: 2.6`.
  - **Carpete / Tecidos 100% Foscos:** `specularIntensity: 0.0`, `roughness: 1.0`, `metalness: 0.0` (elimina pontos de reflexo especular das luzes no piso).
- **Sets de Luzes Instanciadas (Painel `Luzes`):**
  - Recria cada luz do `_metadata.json` como `THREE.SpotLight` nativa na direção real `dir`, agrupada por `instanceGroup`.
  - Controles ao vivo por set: **Ligar/Desligar**, **Intensidade** e **Cone Angle (`10°–85°`)**.
- **Bloom 100% Confinado + Corona Glare Streaks:**
  - `bloom(scenePassEmissive)` lê **apenas** o canal `emissive` (somente `LightMtl` e luzes visíveis — zero vazamento em balcões brancos ou paredes).
  - Sprites ópticos de **Glare Streaks** (0 a 12 raios + tamanho ajustável) aplicados exclusivamente nas luzes com `visible === true`.

### B) Viewer WebGL — `viewer/index.html` + `viewer/src/main.ts`
- **Navegação Shapespark:** Órbita (`1`), Caminhada WASD (`2`), Viewpoints embutidos, Tela Cheia (`F`), suporte a Lightmaps (`*_lm.jpg`) + Reflection Probe (`CubeCamera`).
- **Pós-processamento:** `N8AOPass`, Bloom Seletivo por `BLOOM_LAYER` com shader de streaks, e modo sob demanda **Render GPU (`three-gpu-pathtracer` + Denoiser bilateral)**.

---

## 4. Próximos Passos Sugeridos
1. **Calibração fina de materiais PBR:** adicionar presets nativos adicionais (madeira acetinada, acrílico, LED/neon) e controle de `roughness` / `glossiness` por grupo de material no Viewer.
2. **Navegação Caminhada (WASD) + Viewpoints** também na página `webgpu.html`.
3. **Empacotamento para entrega ao cliente:** modo "Apresentação" (ocultar HUD técnica e abrir direto em tela cheia com URL `?model=...`).
