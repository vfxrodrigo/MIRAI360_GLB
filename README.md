# MIRAI360 GLB — Architectural & Exhibition 3D Viewer

Pipeline completo de exportação **Autodesk 3ds Max (Corona Render / V-Ray) → `.glb` + `_metadata.json`** e visualização web fotorrealista em tempo real com **Three.js WebGPU (SSGI + Multi-Scale GTAO)** e **WebGL (N8AO + GPU Path Tracer)**.

## Como Iniciar Localmente
Dê um duplo clique em **`Abrir_Mirai360_Viewer.bat`** na raiz do projeto (ou execute `npm run dev` dentro de `viewer/`):
- **WebGPU Real-Time GI (Recomendado):** `http://localhost:5173/webgpu.html`
- **WebGL + Path Tracer GPU:** `http://localhost:5173/`

## Estrutura do Repositório
- `max-exporter/Mirai360_GLB_Exporter_v2.ms` — Exportador principal 3ds Max (Corona/V-Ray → `.glb` + `_metadata.json` com crop físico de bitmaps, grupos de luzes instanciadas, presets de vidro/cromado e câmeras).
- `max-exporter/Mirai360_GLB_Lightmap_Baker_v3.ms` — Baker experimental de Lightmaps (UV2 + Corona/V-Ray).
- `viewer/` — Aplicação web (Vite + TypeScript + Three.js WebGPU/WebGL).
- `.agents/skills/max-to-glb/SKILL.md` — Especificação técnica e regras de produção 3ds Max → GLB.
- `.agents/skills/mirai360-glb-progress/SKILL.md` — Histórico completo de arquitetura e progresso do projeto.
- `RESOURCE/` — Scripts MAXScript de referência.
