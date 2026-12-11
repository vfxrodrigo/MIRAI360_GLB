---
name: mirai360-glb-progress
description: Histórico completo, descobertas técnicas críticas e arquitetura consolidada do projeto MIRAI360_GLB (Exportador 3ds Max v2 + RTX OptiX Baker + Viewer WebGPU SSGI/Multi-Scale GTAO/MRT Alpha/Area Lights/Slicer + Viewer WebGL/Path Tracer).
---

# Mirai360 GLB — Arquitetura, Descobertas e Progresso Consolidado

Repositório oficial: `https://github.com/vfxrodrigo/MIRAI360_GLB`

---

## 1. Visão Geral da Arquitetura

O projeto **Mirai360 GLB** implementa um pipeline ponta a ponta de **Autodesk 3ds Max (Corona Render / V-Ray) → `.glb` + `_metadata.json` → Visualizador Web Fotorrealista em Tempo Real (WebGPU + WebGL)** e **RTX OptiX Lightmap Baker** opcional.

```
[3ds Max 2023–2026 (Corona 14 / V-Ray)]
        │
        ▼  max-exporter/Mirai360_GLB_Exporter_v2.ms
[.glb (glTF 2.0) + <nome>_metadata.json + textures/]
        │
        ├──► (Opcional) baker/mirai_optix_baker.py & bake_from_open_blend.py
        │    [NumPy Box-6 UV2 (~0.5s) + Cycles OptiX RTX -> _baked_uv2.glb + _lightmap_atlas.png]
        │
        ▼  viewer/ (Vite + TypeScript + Three.js r187+ WebGPU / WebGL)
[http://localhost:5173/webgpu.html — WebGPU SSGI + 4-Layer GTAO + Area Lights + Slicer + Cameras]
[http://localhost:5173/            — WebGL + N8AO + Selective Bloom + GPU Path Tracer]
```

---

## 2. Descobertas Técnicas Críticas (Hard-Won Engineering Lessons)

1. **`_CoronaPhysicalMtl` em Modo Glossiness (`roughnessMode == 1`):**
   - No Corona 14, quando `roughnessMode == 1`, o valor de **Glossiness** é armazenado dentro da propriedade `#baseRoughness` (`0.0 = 100% fosco/carpete`, `1.0 = espelho/vidro`). É obrigatório inverter (`1.0 - origMat.baseRoughness`) e inverter fisicamente o bitmap `baseRoughnessTexmap` (`InvertBitmapToRoughness`), caso contrário pisos de carpete ficam espelhados e metais/vidros ficam foscos.
2. **Transparência / Opacidade no `glTFMaterial` do 3ds Max 2024:**
   - Os índices reais de `gMat.alphaMode` são **`1 = OPAQUE`**, **`2 = MASK`** e **`3 = BLEND`** (não existe `#alpha` escalar).
   - O `GLTF_Export` lê a **escala de cinza RGB (canal R)** de `gMat.AlphaMap` (e **não** o canal Alpha de um PNG!).
   - Para fidelidade idêntica ao Corona Render: linearizar com **Gamma 2.2** (`lum = (pow lumRaw 2.2) * opScalar`, `reuseCache: false`), gravar em `_gray_alpha.png` e garantir `gMat.baseColorMap` na **mesma resolução `w × h`** do `AlphaMap` (se `baseColorMap` for 4×4, o `GLTF_Export` faz downscale do `AlphaMap` para 4×4 e apaga recortes/listras).
   - Suporte a *Object Properties → Visibility (`< 1.0`)* via `(getVisController c).value` convertido em `AlphaMap` + `alphaMode = 3` (`BLEND`).
3. **Three.js WebGPU `MRTNode` e Objetos Transparentes (`NoBlending` Bug):**
   - Por padrão no `MRTNode` do Three.js WebGPU (`three.tsl.js`), apenas o buffer `output` usa `MaterialBlending`; os buffers `diffuseColor`, `normal` e `emissive` usam **`NoBlending` (`100%` opaco)**!
   - Sem configurar `sceneMRT.setBlendMode('diffuseColor' | 'normal' | 'emissive', sceneMRT.getBlendMode('output'))` e passar `diffuseColor.a` no canal alfa dos 4 buffers, qualquer objeto com `1%–5%` de opacidade sobrescreve `100%` das normais e do difuso, fazendo o SSGI/GTAO pintar uma parede cinza opaca por cima dele.
4. **Vidro em WebGPU (`depthWrite: false` + `renderOrder: 10`):**
   - Usar `depthWrite: true` em vidro transparente faz o tampo da mesa gravar no Z-buffer antes da base/pé dependendo do ângulo da câmera, deixando os objetos embaixo pretos. Com `depthWrite: false`, `renderOrder = 10` e `castShadow/receiveShadow = false`, os objetos sob o vidro mantêm a cor exata em qualquer ângulo.
5. **Reflexos Metálicos / Cromados Realistas (Studio HDRI de Alto Contraste):**
   - O `RoomEnvironment` padrão do Three.js é cinza uniforme, deixando metais (`metalness = 1.0`) com aparência branca/fosca. Substituído por `createStudioEnvironment()` (estúdio escuro com softboxes HDR verticais/teto e chão quente), gerando reflexos cromados/acetinados idênticos ao Corona.
6. **Slicer Top/Down no `WebGPURenderer` (`THREE.ClippingGroup` sem Freeze de Recompilação):**
   - No `WebGPURenderer`, `material.clippingPlanes` legado do WebGL não recorta `NodeMaterial` com `PostProcessing`; é necessário envolver a cena em um **`THREE.ClippingGroup`** nativo (`three/webgpu`).
   - **Otimização crítica (`0 ms`):** manter `clippingGroup.enabled = true` permanentemente desde o carregamento inicial e, em `100%`, apenas mover o uniform `slicePlane.constant = modelMaxY + 10.0`. Alternar `enabled` (`true ↔ false`) força recompilação WGSL de todos os 150+ materiais da cena (freeze de 10–15s).
9. **Multiplicação `baseColorFactor × baseColorTexture` no glTF 2.0 (Ripados/Madeiras Pretos):**
   - Materiais no 3ds Max frequentemente têm `baseColor` preto escondido atrás de um `Bitmap` em `100%`. Como o glTF multiplica cor × textura, o exportador deve interpolar `gMat.baseColor` para branco `(255, 255, 255)` proporcionalmente ao `baseMapAmount`.
10. **Compressão Web Extrema (`274,65 MB → 4,74 MB`, `-98,3%` em `6,7s`):**
    - `Mirai360_GLB_Exporter_v3.ms` + `viewer/scripts/compress-glb.mjs` + `Comprimir_GLB_Web.bat` limitam mapas de Roughness a `1024px` na origem e aplicam `dedup()` (re-instanciando puffs/cadeiras repetidos), texturas **WebP (`EXT_texture_webp`)** e geometria **Draco 14-bit (`KHR_draco_mesh_compression`)**.
7. **Lentes e FOV de Câmeras (`3ds Max Horizontal FOV → Three.js Vertical FOV`):**
   - O 3ds Max usa **FOV Horizontal** (e nas `PhysicalCamera` com `specify_fov == false` usa `2 * atan(film_width_mm / (2 * focal_length_mm))`), enquanto o Three.js usa **FOV Vertical**. A conversão exata no Viewer é `vFov = 2 * atan(tan(hFov / 2) / camera.aspect)`.
8. **Limite de Texturas por Shader Stage no WebGPU (`maxSampledTexturesPerShaderStage = 16`):**
   - Manter no máximo 8 shadow maps no Skylight GPU Dome + 4 shadow maps em SpotLights + 1 SunLight = 13 texturas (evita tela preta por estouro do limite de 16).

---

## 3. Componentes do Sistema

### A) Exportador 3ds Max — `max-exporter/Mirai360_GLB_Exporter_v2.ms`
- Fluxo 100% não-destrutivo sobre clones temporários (`getHandleByAnim`, aliases `nome__M<handle>`, preservação de `Multi/Sub-Object`, `CoronaLayeredMtl`/`Blend`).
- Conversão automática de splines renderizáveis (fitas de LED com `CoronaLightMtl`) em Mesh.
- Crop físico de texturas (`pasteBitmap`), auto-bake procedural (`renderMap`), detecção e inversão automática **Glossiness ↔ Roughness** (valor + bitmap) e opacidade em escala de cinza linearizada Gamma 2.2 + *Object Properties Visibility*.
- Exportação de `<nome>_metadata.json` com `bboxMin`/`bboxMax`, sets de luzes instanciadas (visíveis e invisíveis, com formato real `rectangle`/`disc`/`sphere`, Kelvin → RGB, direção e dimensões), `emissiveMaterials`, `materialPresets` (`glass`, `chrome`) e `cameras` com cálculo de lente física.

### B) Viewer WebGPU — `viewer/webgpu.html` + `viewer/src/webgpu.ts`
- **Navegação CAD/3ds Max:** Órbita no botão esquerdo, **Pan clicando e segurando a bolinha do mouse (botão do meio)**, Zoom na rolagem.
- **Iluminação Global em Tempo Real:** `SSGINode` + **4 camadas simultâneas de Multi-Scale GTAO** (`1–15 cm`, `15–35 cm`, `35–80 cm`, `80–160 cm`) com checkbox individual + `DenoiseNode` espacial.
- **MRT com Alpha Blending Completo:** nuances reais de transparência de `0%` a `100%` sem interferência do SSGI/GTAO.
- **Luzes Nativas por Formato Real (Painel `Luzes`):**
  - `THREE.RectAreaLight` (LTC nativo WebGPU) para **Retângulo**, **Quadrado** e **Disco** (com slider **Tamanho Área `0.20×–3.00×`** e **Intensidade** sincronizada com o brilho do emissor).
  - `THREE.PointLight` para **Esfera** e `THREE.SpotLight` com **Cone Angle** para **Spot**.
- **Câmeras da Cena (Painel `Câmeras`):** acesso direto às câmeras do 3ds Max com conversão exata de lente/FOV.
- **Slicer Top/Down (`0%–100%`):** corte arquitetônico em tempo real medindo automaticamente a altura (`minY..maxY`) do modelo 3D via `THREE.ClippingGroup`.
- **Bloom HDR Confinado + Nitidez (Sharpening):**
  - Bloom 100% restrito ao canal `emissive` com boost HDR `3.5×`, intensidade até `5.00` e controle de **Glow Tamanho** (`0.0–1.2`).
  - Pós-processamento **FXAA + Unsharp Mask Sharpening** em TSL (`0.00` a `2.50`).
- **Suporte a Lightmap Atlas RTX:** arrastar `<nome>_baked_uv2.glb` + `<nome>_lightmap_atlas.png` aplica automaticamente o Lightmap em UV2 (`flipY = false`), desliga a Luz Estúdio, ajusta o Ambiente e habilita o slider **Força Lightmap**.

### C) RTX OptiX Lightmap Baker — `baker/`
- `baker/mirai_optix_baker.py` & `Assar_Lightmap_RTX.bat`: baker headless via Bforartists/Blender CLI.
- `baker/bake_from_open_blend.py`: baker direto da cena iluminada aberta no Bforartists/Blender usando **NumPy Box-6 UV2 Atlas Packer (~0,5s mesmo em cenas de 4,5M+ triângulos)** + `join()` + Cycles OptiX + AI Denoiser.
