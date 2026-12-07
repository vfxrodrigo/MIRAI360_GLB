---
name: max-to-glb
description: Pipeline, regras de conversão e referência técnica dos scripts MAXScript (Corona Render e V-Ray) para exportação de cenas 3ds Max para .glb (glTF 2.0) no projeto Mirai360.
---

# 3ds Max para GLB — Pipeline e Referência de Scripts (Mirai360)

Este documento resume o conhecimento técnico extraído dos scripts MAXScript presentes em `RESOURCE/` para conversão de cenas do **Autodesk 3ds Max (2023–2026)** com **Corona Render** e **V-Ray** para arquivos **`.glb` (glTF 2.0)** prontos para visualização web em tempo real (Three.js / WebGL).

---

## 1. Inventário de Scripts de Referência (`RESOURCE/`)

| Arquivo | Versão / Autor | Foco Principal |
| :--- | :--- | :--- |
| `Mirai360_GLB_Exporter.ms` | v1.5.0 (Mirai360) | Exportador principal de estandes/arquitetura (Corona + V-Ray). Converte Scatter, Proxies, Multi/Sub-Object, otimiza malhas (ProOptimizer), faz auto-bake de mapas procedurais/crop, sanitiza texturas e exporta `<nome>_metadata.json` (luzes e câmeras). |
| `CoronaToGLB_StandExhibition.ms` | v3.0 | Conversor não-destrutivo focado em Corona Render com backup/restauração, detecção de vidro físico, cutout de folhagens (`alphaTest`), amostragem de cor média em `CoronaLightMtl` e exportação de `stand_metadata.json` e `lights.json`. |
| `JV_CoronaVrayToGLB.ms` | v3.0 (James Vella) | Conversão PBR V-Ray 6 / Corona 11 para `glTFMaterial`, repath via Asset Tracker (`ATSOps`), inversão de Glossiness -> Roughness e conversão de formatos não suportados (ex.: `.tif` -> `.jpg`). |
| `JV_VrayToGLB_KeepMultiSub.ms` | v4.6 (James Vella) | Conversão V-Ray preservando slots de Multi/Sub-Object e busca de mapas por regex no diretório. |
| `JV_ExportSelectedGLB.ms` | v3.2 (James Vella) | Macro minimalista para exportar cada objeto selecionado como `.glb` individual via `GLTF_Export`. |

---

## 2. Pipeline Recomendado de Exportação (3ds Max -> GLB)

### 2.1 Preparação de Geometria e Cena
1. **Independência de Grupos e Instâncias:**
   - Desfazer instâncias nos clones temporários (`InstanceMgr.MakeObjectsUnique #individual`).
   - Dissolver recursivamente grupos e subgrupos antes de converter malhas e materiais para evitar conflitos de UV e atribuição de materiais.
2. **Filtro de Guias Não-Renderizáveis:**
   - Ignorar ou ocultar splines, helpers e planos-guia com `renderable = false`.
3. **Scatters (Chaos Scatter / Corona Scatter):**
   - Converter para malha usando `TimeValue` em ticks inteiros (`currentTime as integer`).
   - Forçar `renderable = true` e `isHidden = false` nas instâncias geradas.
4. **Proxies (CoronaProxy / VRayProxy):**
   - Gerar snapshot temporário em Editable Mesh/Poly antes da exportação (e restaurar após exportar se o fluxo for não-destrutivo).
5. **Otimização de Polígonos (ProOptimizer):**
   - Aplicar redução automática apenas em malhas acima do limiar configurado (padrão: `20.000` faces), sempre preservando UVs e bordas de materiais:
     - Pessoas / Vegetação densa: ~15% dos vértices
     - Mobiliário / Decoração: ~35% dos vértices
     - Geral equilibrado: ~50% dos vértices

### 2.2 Conversão de Materiais (`Corona` / `V-Ray` -> `glTFMaterial`)
O exportador nativo `GLTF_Export` do 3ds Max exige o material nativo `glTFMaterial`:
- **Multi/Sub-Object Materials:** preservar todos os IDs de face. Preencher slots vazios com um `glTFMaterial` padrão (`Empty_Sub_<i>`) para impedir que o `GLTF_Export` descarte ou reindexe IDs.
- **Glossiness vs. Roughness:** inverter valores/mapas de Glossiness (`1.0 - v`) ao mapear para `roughness` do `glTFMaterial`.
- **Vidro (Transmission PBR):** detectar refração/IOR e ativar `transmission` no `glTFMaterial` (evitando sombras opacas escuras).
- **Folhagens e Recortes:** usar `alphaMode` cutout (`alphaTest`) quando houver mapa de opacidade binário.
- **Lightboxes, Totens e Telas (`CoronaLightMtl` / Self-Illumination):**
  - Aplicar a arte/foto no `BaseColor`.
  - Calibrar a emissão em intensidade suave (~35%) para manter a arte nítida sem estourar para branco sólido com Bloom/Tone Mapping no WebGL.
- **Mapas Procedurais, Cropping e Composite:**
  - Fazer auto-bake (`renderMap`) para bitmap antes de atribuir ao `glTFMaterial`, pois o glTF 2.0 só aceita texturas raster (PNG/JPG/WebP).
- **Sanitização e Localização de Texturas:**
  - Copiar texturas externas com espaços, acentos ou parênteses para a pasta temporária/de exportação usando apenas `[a-zA-Z0-9_-]` e converter `.tif` para `.jpg`/`.png` para garantir 100% de incorporação no `.glb`.

### 2.3 Metadados Externos (Luzes e Câmeras)
- **Temperatura de Cor (Kelvin -> RGB):** converter luzes Corona/V-Ray em Kelvin (`1000K–12000K`) via algoritmo físico de Blackbody (Tanner Helland) para RGB.
- **Arquivo `<nome>_metadata.json`:** exportar posição, direção, tipo (Retângulo/Disco/Ponto/Spot), cor RGB e intensidade das luzes, além das câmeras da cena, para reconstrução fiel no Viewer Web.

### 2.4 Chamada de Exportação Nativa
```maxscript
exportFile exportFilePath #noPrompt selectedOnly:true using:GLTF_Export
```

---

## 3. Próxima Evolução Planejada: Lightmap Bake (Estilo Shapespark)
Os scripts atuais em `RESOURCE/` convertem materiais PBR e luzes dinâmicas. Para atingir o fotorrealismo estático estilo **Shapespark**:
1. Gerar **UV Channel 2** (unwrapped sem sobreposição) para malhas arquitetônicas estáticas.
2. Assar iluminação global (GI + sombras suaves + AO) em **Lightmaps** (Corona `Bake to Texture` / V-Ray `CompleteMap` ou `LightingMap`).
3. Empacotar ou referenciar os lightmaps no `.glb` (ou via extensão/canal `lightMap` no Three.js Viewer) para visualização instantânea e leve em qualquer navegador.
