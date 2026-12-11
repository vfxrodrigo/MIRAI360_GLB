# MIRAI360 GLB — Architectural & Exhibition 3D Pipeline

Pipeline completo de exportação **Autodesk 3ds Max (Corona Render / V-Ray) → `.glb` + `_metadata.json`** e visualização web fotorrealista em tempo real com **Three.js WebGPU (SSGI + 4-Layer Multi-Scale GTAO + Area Lights + Slicer Top/Down)**, **WebGL (N8AO + GPU Path Tracer)** e **RTX OptiX Lightmap Baker** opcional.

## Como Iniciar Localmente
Dê um duplo clique em **`Abrir_Mirai360_Viewer.bat`** na raiz do projeto (ou execute `npm.cmd run dev` dentro de `viewer/`):
- **WebGPU Real-Time GI (Principal):** `http://localhost:5173/webgpu.html`
- **WebGL + Path Tracer GPU:** `http://localhost:5173/`

## Destaques Técnicos
- **Exportador 3ds Max v3 (`max-exporter/Mirai360_GLB_Exporter_v3.ms`) + Compressor Web (`Comprimir_GLB_Web.bat`):**
  - **Compressão Web Draco 14-bit + WebP 2K integrada:** reduz cenas de `274 MB` (`3,58M` triângulos) para **`4,7 MB` (`-98,3%`)** em `~6,7s`, re-instanciando malhas repetidas automaticamente (`dedup`). O `v2.ms` original permanece preservado.
  - Detecção e inversão automática **Glossiness ↔ Roughness** (valor + bitmap limitado a `1024px`) e proteção contra `baseColor` escuro multiplicando texturas difusas.
  - Transparência e mapas de opacidade em escala de cinza com **linearização Gamma 2.2** (`0%–100%`) + suporte a *Object Properties → Visibility*.
  - Conversão de splines renderizáveis (fitas de LED com `LightMtl`), crop físico de texturas (`pasteBitmap`), proxies e scatters.
  - Exportação de `_metadata.json` com sets de luzes instanciadas (`rectangle`, `disc`, `sphere`, Kelvin → RGB, visíveis e invisíveis) e câmeras físicas com conversão exata de lente/FOV.
- **Viewer WebGPU (`viewer/webgpu.html` + `viewer/src/webgpu.ts`):**
  - **SSGI + 4 camadas simultâneas de GTAO** (`1–15 cm`, `15–35 cm`, `35–80 cm`, `80–160 cm`) + `DenoiseNode`.
  - **MRT com Alpha Blending completo** em todos os buffers (`output`, `diffuseColor`, `normal`, `emissive`) para nuances reais de transparência.
  - **Studio HDRI procedural de alto contraste** para metais/cromados realistas e preset de vidro cristal sem artefatos de profundidade (`depthWrite: false`).
  - **Luzes de Área reais (`RectAreaLight` LTC)** por formato do 3ds Max, **Câmeras do projeto**, **Slicer Top/Down (`0%–100%`)**, **Bloom HDR confinado (`0–5.0`) + Glow Tamanho**, **FXAA + Sharpening (`0–2.5`)** e **Pan no botão do meio (bolinha do mouse)**.
- **RTX OptiX Lightmap Baker (`baker/`):**
  - `Assar_Lightmap_RTX.bat`, `baker/mirai_optix_baker.py` e `baker/bake_from_open_blend.py` (empacotamento UV2 Box-6 via NumPy em ~0,5s para milhões de triângulos + Cycles OptiX + AI Denoiser).

## Documentação e Skills
- `.agents/skills/max-to-glb/SKILL.md` — Especificação técnica e regras de produção 3ds Max → GLB.
- `.agents/skills/mirai360-glb-progress/SKILL.md` — Arquitetura completa e descobertas críticas de engenharia do projeto.
