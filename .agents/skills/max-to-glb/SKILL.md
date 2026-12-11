---
name: max-to-glb
description: Pipeline consolidado, regras de produção (MIRAI360_OMINI + RESOURCE) e referência técnica dos scripts MAXScript (Corona Render e V-Ray) para exportação de cenas 3ds Max para .glb (glTF 2.0) no projeto Mirai360.
---

# 3ds Max para GLB — Pipeline Consolidado (Mirai360)

Este documento consolida todo o conhecimento técnico extraído de:
1. **Scripts GLB em `RESOURCE/`** (`Mirai360_GLB_Exporter.ms`, `CoronaToGLB_StandExhibition.ms`, `JV_CoronaVrayToGLB.ms`, `JV_VrayToGLB_KeepMultiSub.ms`, `JV_ExportSelectedGLB.ms`).
2. **Lições reais de produção do repositório `MIRAI360_OMINI`** (`LEIA_PRIMEIRO_CONVERTER_1_1.md`, `CONVERTER_1_1_1_CORRECOES.md`, `EXPORTADOR_3.3_PROXIES_SCATTER.md`, `README_Mirai_360_Converter.md`).

O objetivo é servir como especificação definitiva para o novo exportador unificado **3ds Max (2023–2026) → `.glb` (glTF 2.0)** com suporte a **Corona Render**, **V-Ray** e **Lightmap Bake (estilo Shapespark)**.

---

## 1. Inventário de Referências

### Scripts GLB (`RESOURCE/`)
| Arquivo | Versão / Autor | Destaques |
| :--- | :--- | :--- |
| `Mirai360_GLB_Exporter.ms` | v1.5.0 (Mirai360) | Exportador principal (Corona + V-Ray): Scatter com `TimeValue`, MakeObjectsUnique + Ungroup recursivo, Multi/Sub-Object, ProOptimizer, auto-bake de mapas procedurais/crop, lightboxes calibrados (35%), sanitização de texturas e `<nome>_metadata.json`. |
| `CoronaToGLB_StandExhibition.ms` | v3.0 | Conversor não-destrutivo Corona: backup/restauração, vidro físico, cutout de folhagens (`alphaTest`), média de cor de bitmap em `CoronaLightMtl`, snapshot temporário de `CoronaProxy`. |
| `JV_CoronaVrayToGLB.ms` | v3.0 (James Vella) | Conversão PBR V-Ray 6 / Corona 11 → `glTFMaterial`, repath via Asset Tracker (`ATSOps`), inversão Glossiness → Roughness, conversão `.tif` → `.jpg`. |
| `JV_VrayToGLB_KeepMultiSub.ms` | v4.6 (James Vella) | Preservação de slots Multi/Sub-Object e busca de mapas por regex. |
| `JV_ExportSelectedGLB.ms` | v3.2 (James Vella) | Exportação em lote via `exportFile ... #noPrompt selectedOnly:true using:GLTF_Export`. |

---

## 2. Regras Críticas de Produção (Lições do `MIRAI360_OMINI`)

Estas regras evitam bugs reais já comprovados em cenas grandes de estandes/arquitetura no 3ds Max 2024+:

1. **Identidade de Nós (`getHandleByAnim`, NUNCA `.handle`):**
   - Em primitivas como `Teapot`, `node.handle` retorna o parâmetro booleano da alça do bule (`true`), causando colisão de identidade!
   - **Regra:** usar sempre `getHandleByAnim node` para identificar nós, registros, seleções e luzes.
2. **Colisão de Nomes de Materiais (Aliases Estáveis):**
   - Nunca exigir renomeação manual do usuário.
   - Resolver colisões (inclusive case-insensitive e pós-sanitização) com aliases `nome__M<handle>`: mesma instância de material compartilha o mesmo alias; materiais distintos com o mesmo nome recebem aliases distintos.
3. **Conversão Segura de Proxies (`CProxy` / `VRayProxy`) sem `delete p`:**
   - Identificar por classe, sem depender de símbolo global `CProxy`.
   - Ler `.filename` **e** `.file`, resolvendo caminhos via `mapPaths.getFullFilePath` e pasta da cena.
   - Para `CProxy`, solicitar Full Mesh (`previzType = 3`) antes do snapshot.
   - Validar que o snapshot tem vértices e faces (`verts > 0` e `faces > 0`) antes de substituir.
   - Usar `instanceReplace` para trocar a geometria **dentro do mesmo nó**, mantendo o handle e as referências usadas por Scatters (nunca usar `delete p` em fontes de Scatter).
   - Converter snapshot world-space para object-space via `inverse objectTransform` para evitar dupla transformação.
4. **Limpeza Conservadora (Proteção de Procedurais):**
   - Nunca remover objetos por nome (ex.: `_forest_`, `template`).
   - Nunca usar `verts == 0 OR faces == 0` em proxies/geradores (proxies em Point Cloud podem reportar 0 faces).
   - Só limpar `Editable_Mesh`/`Editable_Poly` estáticos, sem modifiers/filhos, com `verts == 0 AND faces == 0` e sem dependentes (`refs.dependentNodes`).
   - Sempre executar conversão de proxies **antes** de qualquer limpeza.
5. **Chaos / Corona Scatter sem Teto Artificial:**
   - Não impor limite silencioso de instâncias (ex.: corte em 1500).
   - Fazer preflight de nomes duplicados; em caso de ambiguidade, resolver por handle (`getHandleByAnim`) e guardar referências diretas válidas (`isValidNode`).
   - Converter com `TimeValue` em ticks inteiros (`currentTime as integer`) e forçar `renderable = true` e `isHidden = false`.
6. **Sintaxe MAXScript em Blocos `catch`:**
   - No 3ds Max, `throw detail` dentro de `catch` gera erro de compilação (`only throws without arguments are permitted in catch expressions`).
   - **Regra:** logar a mensagem de erro e usar `throw()` sem argumentos (ou retornar status estruturado).
7. **Interface / Teclado no 3ds Max:**
   - Em rollouts/janelas WPF ou Qt (`PySide2` + `qtmax.GetQMaxMainWindow`), gerenciar o foco de teclado (`enableAccelerators = false` ou `DisableMaxAcceleratorsOnFocus`) para que digitar valores numéricos não dispare atalhos da viewport.
   - Sempre restaurar o estado dos botões/UI no `finally`/erro (nunca deixar o botão travado após falha).
8. **Performance e Escopo de Exportação:**
   - Não converter materiais de nós ocultos que não serão exportados.
   - Suportar modo **Apenas Selecionados** (avisar se a seleção estiver vazia em vez de exportar a cena inteira por engano) e opção **Reutilizar Texturas** (cache opcional desmarcável).
   - Gerar arquivos em pasta de staging e publicar diretamente na pasta de destino sem apagar arquivos alheios.

---

## 3. Pipeline Unificado de Conversão (3ds Max → GLB)

### Etapa A — Preparação da Cena (Não-Destrutiva)
1. Capturar snapshot da seleção e estado da cena (trabalhar sobre clones temporários ou restaurar no final; nunca salvar o `.max` do usuário).
2. Filtrar guias/splines com `renderable = false`.
3. Materializar Scatters (Chaos/Corona Scatter) e Proxies (`CProxy`/`VRayProxy`) preservando handles e materiais.
4. Desfazer instâncias nos clones (`InstanceMgr.MakeObjectsUnique #individual`) e dissolver grupos recursivamente (garantindo UVs e Multi/Sub-Object limpos).
5. Otimização opcional de malhas pesadas (`ProOptimizer` acima de limiar configurável, preservando UVs e bordas de materiais).

### Etapa B — Conversão de Materiais (`Corona` / `V-Ray` → `glTFMaterial`)
- **Multi/Sub-Object:** preservar todos os IDs de face; preencher slots vazios com `glTFMaterial` padrão (`Empty_Sub_<i>`) para impedir reindexação pelo `GLTF_Export`.
- **Descoberta Crítica — `baseColorFactor × baseColorTexture` (Texturas saindo pretas):**
  - No Corona/V-Ray, quando há textura difusa em `100%` (`baseMapAmount = 100.0`), ela **substitui** o `baseColor` (que frequentemente fica preto por baixo, ex.: `[0, 3, 18]`). Já no glTF 2.0, `baseColorFactor` **multiplica** a textura (`preto × madeira = preto`).
  - **Regra:** sempre que `gMat.baseColorMap != undefined`, interpolar `gMat.baseColor` em direção a branco `(255, 255, 255)` pelo `baseMapAmount / 100.0` (e em `CoronaLightMtl` com textura, forçar `baseColor = (255, 255, 255)`).
- **Compressão Web Draco + WebP (`Mirai360_GLB_Exporter_v3.ms` + `viewer/scripts/compress-glb.mjs`):**
  - Limitar mapas de Roughness invertidos a `1024px` já no MAXScript (`copy srcBmp workBmp`) para evitar PNGs intermediários de `100+ MB`.
  - Pós-processar automaticamente o `.glb` com `@gltf-transform` (`dedup` + `prune` + `WebP 2048px q86` + `Draco 14-bit`), reduzindo cenas reais de **`274,65 MB` para `4,74 MB` (`-98,3%`) em `~6,7s`** e re-instanciando malhas duplicadas.
- **Descoberta Crítica — Glossiness vs Roughness no `CoronaPhysicalMtl` (Corona 14+):**
  - O padrão glTF 2.0 / WebGPU usa sempre **Roughness** (`0 = espelho`, `1 = fosco`).
  - No `_CoronaPhysicalMtl`, quando `roughnessMode == 1` (**Modo Glossiness**), o Corona armazena o valor de **Glossiness** dentro da propriedade `#baseRoughness` (`0.0 = 100% fosco/carpete`, `1.0 = espelho/vidro`)! Se não inverter (`1.0 - origMat.baseRoughness`), o carpete vira espelho e o vidro/metal fica fosco.
  - Mapas de Glossiness (`baseRoughnessTexmap` com `roughnessMode == 1`, `texmapReflectGlossiness` no Corona Legacy, e `texmap_reflectionGlossiness` no V-Ray com `brdf_useRoughness == false`) devem ter seus pixels **invertidos fisicamente** (`255 - c.r`) em um PNG `_rough_inv.png`.
- **Descoberta Crítica — Transparência e Opacidade no `glTFMaterial` (3ds Max 2024):**
  - Índices reais de `gMat.alphaMode` no 3ds Max 2024: **`1 = OPAQUE`**, **`2 = MASK`**, **`3 = BLEND`** (não tem propriedade `#alpha` escalar!).
  - O slot `gMat.AlphaMap` do `GLTF_Export` lê a **escala de cinza RGB (canal R)** da imagem (`0 = preto = transparente`, `255 = branco = opaco`), e **NÃO** o canal Alpha de um PNG!
  - É obrigatório aplicar **linearização Gamma 2.2** (`lum = (pow lumRaw 2.2) * opScalar`) ao gerar o `_gray_alpha.png` (com `reuseCache: false` para refletir ajustes em `CoronaColor` / `CoronaBitmap`), e garantir que `gMat.baseColorMap` tenha a **mesma resolução `w × h`** do `AlphaMap` (evitando downscale para 4×4 pelo `GLTF_Export`).
  - **Object Properties → Visibility (`< 1.0`):** o `GLTF_Export` nativo ignora `(getVisController node).value`. Para suportar transparência por objeto, clonar o `glTFMaterial`, aplicar `alphaMode = 3` (`BLEND`) + `AlphaMap` sólido com o valor de `visCtrl.value` e restaurar `clone.visibility = true` no clone temporário.
- **Vidro (Transmission / Blend PBR):** detectar refração/IOR e registrar em `materialPresets.glass` + `alphaMode = 3` (`BLEND`).
- **Lightboxes / Telas / Fitas de LED (`CoronaLightMtl` + Renderable Splines):**
  - Converter splines renderizáveis (`superClassOf c == shape` com `renderable == true` e `enableInRenderer == true`) em malha real via `convertToMesh` nos clones antes do `GLTF_Export`.
  - Arte no `BaseColor` + emissão calibrada (~35%) + registro em `emissiveMaterials`.
- **Mapas Procedurais / Crop Físico (`Cropping/Placement`):** detectar `apply/clipu..h` (`Bitmaptexture`) e `cropOn/cropU..H` (`CoronaBitmap`) e recortar fisicamente em `_crop.png` via `pasteBitmap`; procedurais via `renderMap`.
- **Sanitização de Texturas:** localizar e copiar texturas para pasta limpa usando apenas `[a-zA-Z0-9_-]`.

### Etapa C — Metadados & Exportação Nativa
- Converter temperatura de cor das luzes (**Kelvin 1000K–12000K → RGB**, Tanner Helland), formato real (`sphere`, `rectangle`, `disc`, `cylinder`), `width`, `height`, `coneAngle`, `visible` (exportando também luzes invisíveis para controle ao vivo no Viewer!) e agrupar instâncias por `baseObject` handle (`LSet_<handle>`).
- **Câmeras Físicas (`PhysicalCamera`):** quando `specify_fov == false`, calcular o **FOV Horizontal** exato pela lente física: `2.0 * atan(film_width_mm / (2.0 * focal_length_mm))` (no Viewer Three.js, converter `Horizontal FOV → Vertical FOV` pelo `camera.aspect`).
- Exportar `<nome>_metadata.json` com `bboxMin`/`bboxMax`, luzes, `emissiveMaterials`, `materialPresets` e câmeras.
- Exportar o `.glb` nativamente:
  ```maxscript
  exportFile exportFilePath #noPrompt selectedOnly:true using:GLTF_Export
  ```

### Etapa D — Lightmap Bake RTX OptiX (`baker/`)
1. Empacotamento ultrarrápido de **UV Channel 2 (`LightmapUV`) via NumPy** (~0,5s para 4,5M+ triângulos com **Box Projection 6 lados** `+X, -X, +Y, -Y, +Z, -Z` sem usar `Smart UV Project` de CPU).
2. União em malha única (`bpy.ops.object.join()`) + **1 único Bake Cycles OptiX + AI Denoiser** na GPU RTX (Bforartists / Blender) em `<nome>_lightmap_atlas.png` + `<nome>_baked_uv2.glb`.
