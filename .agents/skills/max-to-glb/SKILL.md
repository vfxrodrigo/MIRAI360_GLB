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
- **Glossiness → Roughness:** inverter valores e mapas (`1.0 - v`).
- **Vidro (Transmission PBR):** detectar refração/IOR e ativar `transmission` no `glTFMaterial` (evitando sombras opacas).
- **Folhagens / Recortes:** usar cutout (`alphaTest`) para mapas de opacidade.
- **Lightboxes / Telas (`CoronaLightMtl` / Self-Illumination):** arte no `BaseColor` + emissão calibrada (~35%) para não estourar branco no Tone Mapping/Bloom.
- **Mapas Procedurais / Crop / Composite:** auto-bake via `renderMap` para PNG/JPG.
- **Sanitização de Texturas:** localizar e copiar texturas para pasta limpa usando apenas `[a-zA-Z0-9_-]`, convertendo `.tif` para `.jpg`/`.png`.

### Etapa C — Metadados & Exportação Nativa
- Converter temperatura de cor das luzes (**Kelvin 1000K–12000K → RGB**, Tanner Helland) e identificar luzes por handle (`superClassOf == light`), nunca por nome fixo.
- Exportar `<nome>_metadata.json` com luzes, câmeras (incluindo câmeras livres sem `target`) e relatório de estatísticas.
- Exportar o `.glb` nativamente:
  ```maxscript
  exportFile exportFilePath #noPrompt selectedOnly:true using:GLTF_Export
  ```

### Etapa D — Evolução Planejada: Lightmap Bake (Estilo Shapespark)
1. Geração automática de **UV Channel 2** (unwrapped sem sobreposição) em malhas arquitetônicas estáticas.
2. Bake de iluminação global (Corona `Bake to Texture` / V-Ray `LightingMap` ou `CompleteMap`).
3. Associação do `lightMap` no `.glb` / metadata para renderização instantânea no **Mirai360 GLB Viewer** (`viewer/`).
