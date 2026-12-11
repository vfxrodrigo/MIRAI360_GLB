/*
================================================================================
MIRAI360 - GLB MASTER EXPORTER (v3.0.0 — WEB DRACO + WEBP EDITION)
Baseado integralmente no v2.0.0 + Pipeline de Compressão Web (~95-98% menor!)
Compatível com: Autodesk 3ds Max 2023, 2024, 2025, 2026
Renderizadores: Corona Render (Padrão) e V-Ray
================================================================================
*/

(
    global g_MiraiGLB_v3_Rollout
    global g_MiraiGLB_v3_ScriptDir = getFilenamePath (getSourceFileName())
    try (destroyDialog g_MiraiGLB_v3_Rollout) catch ()

    rollout g_MiraiGLB_v3_Rollout "Mirai360 — GLB Master Exporter v3.0 (Draco + WebP)" width:460 height:830
    (
        -- ====================================================================
        -- INTERFACE (UI)
        -- ====================================================================
        group "Configuração de Render & Escopo"
        (
            dropdownList ddl_engine "Motor de Render da Cena:" items:#("Corona Render (Padrão)", "V-Ray Render") selection:1 width:420
            checkbox chk_selected_only "Apenas Selecionados (avisa se seleção estiver vazia)" checked:true
            checkbox chk_reuse_textures "Reutilizar Texturas já exportadas (cache rápido)" checked:true
        )

        group "1. Otimização de Malha (ProOptimizer)"
        (
            checkbox chk_optimize "Ativar Redução Automática de Malha" checked:true
            spinner spn_face_threshold "Otimizar malhas acima de (faces):" range:[500, 2000000, 20000] type:#integer fieldWidth:70
            dropdownList ddl_presets "Predefinição de Vértices:" items:#("Pessoas / Vegetação (15%)", "Mobiliário / Decoração (35%)", "Geral Equilibrado (50%)", "Personalizado") selection:3 width:420
            spinner spn_vertex_percent "Vértices a manter (%):" range:[1.0, 100.0, 50.0] type:#float fieldWidth:70
            checkbox chk_keep_uv "Preservar UVs e Bordas de Materiais" checked:true
        )

        group "2. Geometria, Materiais & Metadados"
        (
            checkbox chk_convert_scatter "Converter Chaos / Corona Scatter em Malha (sem limite)" checked:true
            checkbox chk_convert_proxies "Converter Proxies (CProxy / VRayProxy) com segurança" checked:true
            checkbox chk_skip_non_renderable "Ignorar Guias/Splines não-renderizáveis (renderable = false)" checked:true
            checkbox chk_auto_bake "Auto-Bake de Mapas Procedurais / Cropping (renderMap)" checked:true
            checkbox chk_glass "Materiais de Vidro (Transmission PBR)" checked:true
            checkbox chk_light_mtl "Converter Light Materials / Telas (Emissão 35%)" checked:true
            checkbox chk_export_metadata "Exportar Metadados de Luzes & Câmeras (_metadata.json)" checked:true
        )

        group "3. Compressão Web (Draco + WebP — ~95% menor)"
        (
            checkbox chk_web_compress "Comprimir GLB p/ Web (Draco 14-bit + Texturas WebP)" checked:true
            dropdownList ddl_tex_res "Resolução Máx. Texturas:" items:#("2048px — Padrão Web HD (Recomendado)", "4096px — Ultra 4K", "1024px — Mobile Ultra-Leve") selection:1 width:420
        )

        group "4. Destino (.glb)"
        (
            editText edt_export_path "" text:"" width:340 across:2
            button btn_browse "Procurar..." width:70 height:20 offset:[0, -2]
        )

        progressBar pb_progress "Progresso" value:0 width:420 height:12 color:(color 56 189 248)
        label lbl_status "Pronto. Selecione os objetos ou desmarque 'Apenas Selecionados'." align:#left width:420
        button btn_export "EXPORTAR PARA MIRAI360 (.GLB)" width:420 height:42 bold:true

        -- ====================================================================
        -- ESTADO INTERNO & CACHES
        -- ====================================================================
        local matAliasCacheKeys = #()
        local matAliasCacheVals = #()
        local matConvertedKeys = #()
        local matConvertedVals = #()
        local emissiveMatAliases = #()
        local glassMatAliases = #()
        local chromeMatAliases = #()
        local tempNodesToDelete = #()

        -- ====================================================================
        -- UTILITÁRIOS SEGUROS (REGRAS MIRAI360_OMINI)
        -- ====================================================================
        fn LogStatus msg val:undefined =
        (
            lbl_status.text = msg
            if val != undefined do pb_progress.value = val
            format "[Mirai360 GLB v2] %\n" msg
            windows.processPostedMessages()
        )

        -- Regra 1: Identidade segura de nó/material (NUNCA usar .handle direto)
        fn SafeGetHandle obj =
        (
            if obj == undefined then return 0
            try (return (getHandleByAnim obj) as integer) catch (return 0)
        )

        fn SanitizeName str =
        (
            if str == undefined or str == "" then return "asset"
            local valid = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
            local out = ""
            for i = 1 to str.count do
            (
                local c = str[i]
                if (findString valid c) != undefined then out += c else out += "_"
            )
            if out == "" then "asset" else out
        )

        -- Regra 2: Alias estável para evitar colisão de materiais com mesmo nome
        fn GetStableMaterialAlias mat =
        (
            if mat == undefined then return "Default_M0"
            local h = SafeGetHandle mat
            local idx = findItem matAliasCacheKeys h
            if idx > 0 then return matAliasCacheVals[idx]

            local base = SanitizeName mat.name
            local aliasName = base + "__M" + (h as string)
            append matAliasCacheKeys h
            append matAliasCacheVals aliasName
            aliasName
        )

        fn InvertGloss v =
        (
            if v == undefined then 0.5 else (amax 0.0 (amin 1.0 (1.0 - (v as float))))
        )

        -- Conversão física Blackbody Kelvin (1000K-12000K) -> RGB (Tanner Helland)
        fn KelvinToRGB kVal =
        (
            local temp = (amax 1000.0 (amin 12000.0 (kVal as float))) / 100.0
            local r = 255.0, g = 255.0, b = 255.0

            if temp > 66.0 do
            (
                r = 329.698727446 * ((temp - 60.0) ^ -0.1332047592)
                r = amax 0.0 (amin 255.0 r)
            )

            if temp <= 66.0 then
                g = 99.4708025861 * (log temp) - 161.1195681661
            else
                g = 288.1221695283 * ((temp - 60.0) ^ -0.0755148492)
            g = amax 0.0 (amin 255.0 g)

            if temp <= 19.0 then
                b = 0.0
            else if temp < 66.0 then
                b = 138.5177312231 * (log (temp - 10.0)) - 305.0447927307
            b = amax 0.0 (amin 255.0 b)

            color (r as integer) (g as integer) (b as integer)
        )

        -- Resolve e localiza textura com nome sanitizado (converte .tif -> .jpg)
        fn LocalizeTexture srcPath texDir reuseCache:true =
        (
            if srcPath == undefined or srcPath == "" then return undefined
            local resolved = srcPath
            if not (doesFileExist resolved) do
            (
                local mappedPath = mapPaths.getFullFilePath (filenameFromPath srcPath)
                if mappedPath != undefined and (doesFileExist mappedPath) then resolved = mappedPath
            )
            if not (doesFileExist resolved) do return undefined

            local ext = toLower (getFilenameType resolved)
            local base = SanitizeName (getFilenameFile resolved)
            local targetExt = if (ext == ".tif" or ext == ".tiff" or ext == ".exr" or ext == ".hdr") then ".jpg" else ext
            local dstPath = texDir + "\\" + base + targetExt

            if reuseCache and (doesFileExist dstPath) then return dstPath

            try
            (
                if targetExt != ext then
                (
                    local bmp = openBitmap resolved
                    if bmp != undefined do
                    (
                        local outBmp = bitmap bmp.width bmp.height filename:dstPath
                        copy bmp outBmp
                        save outBmp
                        close outBmp
                        close bmp
                        return dstPath
                    )
                )
                else
                (
                    copyFile resolved dstPath
                    return dstPath
                )
            )
            catch
            (
                format "[Mirai360 GLB v2] Aviso ao localizar textura %: %\n" resolved (getCurrentException())
            )
            resolved
        )

        -- Detecta Cropping/Placement (Bitmaptexture: apply/clipu..h | CoronaBitmap: cropOn/cropU..H)
        fn IsTexmapCropped texmap =
        (
            if texmap == undefined then return false
            if isProperty texmap #apply and texmap.apply == true then return true
            if isProperty texmap #cropOn and texmap.cropOn == true then return true
            if isProperty texmap #cropon and texmap.cropon == true then return true
            false
        )

        fn CropAndSaveBitmap srcFile texmap targetPath =
        (
            if not (doesFileExist srcFile) then return undefined
            local u = 0.0, v = 0.0, w = 1.0, h = 1.0
            if isProperty texmap #clipu do u = texmap.clipu
            if isProperty texmap #cropU do u = texmap.cropU
            if isProperty texmap #clipv do v = texmap.clipv
            if isProperty texmap #cropV do v = texmap.cropV
            if isProperty texmap #clipw do w = texmap.clipw
            if isProperty texmap #cropW do w = texmap.cropW
            if isProperty texmap #cliph do h = texmap.cliph
            if isProperty texmap #cropH do h = texmap.cropH

            local srcBmp = openBitmap srcFile
            if srcBmp == undefined then return undefined
            local fullW = srcBmp.width
            local fullH = srcBmp.height
            local cropX = amax 0 (int (u * fullW))
            local cropY = amax 0 (int (v * fullH))
            local cropW = amax 2 (int (w * fullW))
            local cropH = amax 2 (int (h * fullH))
            if (cropX + cropW) > fullW do cropW = fullW - cropX
            if (cropY + cropH) > fullH do cropH = fullH - cropY

            local destBmp = bitmap cropW cropH filename:targetPath
            pasteBitmap srcBmp destBmp (box2 cropX cropY cropW cropH) [0, 0]
            save destBmp
            close destBmp
            close srcBmp
            free destBmp
            free srcBmp
            if (doesFileExist targetPath) then targetPath else undefined
        )

        -- Cria um PNG sólido com a cor e resolução especificadas (mantém a resolução do AlphaMap no GLTF_Export!)
        fn CreateSolidColorMap col tag texDir w:4 h:4 =
        (
            local p = texDir + "\\mirai_" + tag + "_" + ((col.r as integer) as string) + "_" + ((col.g as integer) as string) + "_" + ((col.b as integer) as string) + "_" + (w as string) + "x" + (h as string) + ".png"
            if not (doesFileExist p) do
            (
                local b = bitmap w h color:col filename:p
                save b
                close b
                free b
            )
            if (doesFileExist p) then (Bitmaptexture filename:p) else undefined
        )

        fn CreateSolidAlphaMap aByte texDir =
        (
            CreateSolidColorMap (color aByte aByte aByte) "alpha" texDir
        )

        -- Gera um mapa de opacidade em ESCALA DE CINZA RGB (0=preto=transparente .. 255=branco=opaco)
        -- O glTFMaterial.AlphaMap do 3ds Max 2024 lê a luminância RGB (canal R) do AlphaMap, NÃO o canal A!
        fn BakeGrayscaleOpacityMap opBmpTex opScalar texDir baseTag reuseCache:true &outW: &outH: =
        (
            if opBmpTex == undefined or not (isProperty opBmpTex #filename) then return undefined
            local srcFile = opBmpTex.filename
            if srcFile == undefined or not (doesFileExist srcFile) then return undefined
            local outPath = texDir + "\\" + (SanitizeName baseTag) + "_gray_alpha.png"
            try
            (
                local srcBmp = openBitmap srcFile
                if srcBmp == undefined then return undefined
                local w = srcBmp.width
                local h = srcBmp.height
                outW = w
                outH = h
                if reuseCache and (doesFileExist outPath) do
                (
                    close srcBmp
                    free srcBmp
                    return (Bitmaptexture filename:outPath)
                )
                try (pngio.setType #true24; pngio.setAlpha false) catch ()
                local destBmp = bitmap w h filename:outPath
                for y = 0 to (h - 1) do
                (
                    local row = getPixels srcBmp [0, y] w
                    for x = 1 to row.count do
                    (
                        local c = row[x]
                        local lumRaw = (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) / 255.0
                        -- Linearização sRGB -> Linear (Gamma 2.2) igual ao Corona Render!
                        local lum = (pow lumRaw 2.2) * opScalar
                        local gVal = amax 0 (amin 255 ((lum * 255.0) as integer))
                        row[x] = color gVal gVal gVal
                    )
                    setPixels destBmp [0, y] row
                )
                save destBmp
                close destBmp
                close srcBmp
                free destBmp
                free srcBmp
                if (doesFileExist outPath) then return (Bitmaptexture filename:outPath)
            )
            catch
            (
                format "[Mirai360 GLB v2] Aviso ao gerar Grayscale AlphaMap %: %\n" srcFile (getCurrentException())
            )
            undefined
        )

        -- Inverte fisicamente um mapa de Glossiness (branco=liso) para Roughness glTF (branco=fosco)
        fn InvertBitmapToRoughness bmpTex texDir baseTag reuseCache:true =
        (
            if bmpTex == undefined or not (isProperty bmpTex #filename) then return undefined
            local srcFile = bmpTex.filename
            if srcFile == undefined or not (doesFileExist srcFile) then return undefined
            local invPath = texDir + "\\" + (SanitizeName baseTag) + "_rough_inv.png"
            if reuseCache and (doesFileExist invPath) do return (Bitmaptexture filename:invPath)
            try
            (
                local srcBmp = openBitmap srcFile
                if srcBmp == undefined then return undefined
                local origW = srcBmp.width
                local origH = srcBmp.height
                -- Limita mapas de Roughness invertidos a no máx. 1024px (evita PNGs gigantes de 100+ MB e acelera 10x!)
                local maxRoughDim = 1024
                local w = origW
                local h = origH
                local workBmp = srcBmp
                if origW > maxRoughDim or origH > maxRoughDim do
                (
                    if origW >= origH then
                    (
                        w = maxRoughDim
                        h = amax 4 ((origH * maxRoughDim / (origW as float)) as integer)
                    )
                    else
                    (
                        h = maxRoughDim
                        w = amax 4 ((origW * maxRoughDim / (origH as float)) as integer)
                    )
                    workBmp = bitmap w h
                    copy srcBmp workBmp
                    close srcBmp
                    free srcBmp
                )
                local destBmp = bitmap w h filename:invPath
                for y = 0 to (h - 1) do
                (
                    local row = getPixels workBmp [0, y] w
                    for x = 1 to row.count do
                    (
                        local c = row[x]
                        row[x] = color (255 - c.r) (255 - c.g) (255 - c.b)
                    )
                    setPixels destBmp [0, y] row
                )
                try (pngio.setType #true24; pngio.setAlpha false) catch ()
                save destBmp
                close destBmp
                close workBmp
                free destBmp
                free workBmp
                if (doesFileExist invPath) then return (Bitmaptexture filename:invPath)
            )
            catch
            (
                format "[Mirai360 GLB v2] Aviso ao inverter Glossiness->Roughness %: %\n" srcFile (getCurrentException())
            )
            undefined
        )

        -- Extrai ou faz auto-bake de Texmap para Bitmaptexture glTF-compatível (respeitando CROP!)
        fn ResolveTexmapToBitmap texmap texDir baseTag reuseCache:true allowBake:true =
        (
            if texmap == undefined then return undefined

            -- Caso 1: Bitmaptexture ou CoronaBitmap direto
            local rawFile = undefined
            if isProperty texmap #filename then rawFile = texmap.filename
            else if isProperty texmap #file then rawFile = texmap.file

            if rawFile != undefined and rawFile != "" do
            (
                local resolvedSrc = rawFile
                if not (doesFileExist resolvedSrc) do
                (
                    local mp = mapPaths.getFullFilePath (filenameFromPath rawFile)
                    if mp != undefined and (doesFileExist mp) then resolvedSrc = mp
                )

                -- Se tiver Crop ativo, recorta fisicamente a região visível em PNG
                if (IsTexmapCropped texmap) and (doesFileExist resolvedSrc) do
                (
                    local cropPath = texDir + "\\" + (SanitizeName baseTag) + "_crop.png"
                    if reuseCache and (doesFileExist cropPath) then
                        return (Bitmaptexture filename:cropPath)
                    local cropped = CropAndSaveBitmap resolvedSrc texmap cropPath
                    if cropped != undefined do return (Bitmaptexture filename:cropped)
                )

                local localFile = LocalizeTexture resolvedSrc texDir reuseCache:reuseCache
                if localFile != undefined do return (Bitmaptexture filename:localFile)
            )

            -- Caso 2: Procedural / Composite / ColorCorrect -> Auto-Bake (renderMap)
            if allowBake do
            (
                local bakePath = texDir + "\\" + (SanitizeName baseTag) + "_bake.png"
                if reuseCache and (doesFileExist bakePath) do return (Bitmaptexture filename:bakePath)
                try
                (
                    local rendered = renderMap texmap size:[1024, 1024] filename:bakePath
                    if rendered != undefined do
                    (
                        save rendered
                        close rendered
                        return (Bitmaptexture filename:bakePath)
                    )
                )
                catch
                (
                    format "[Mirai360 GLB v2] Aviso no renderMap (%): %\n" baseTag (getCurrentException())
                )
            )
            undefined
        )

        -- ====================================================================
        -- CONVERSÃO DE MATERIAIS (Corona / V-Ray -> glTFMaterial)
        -- ====================================================================
        fn ConvertMaterialToGLTF origMat texDir engine:"Corona" reuseCache:true allowBake:true allowGlass:true allowLightMtl:true =
        (
            if origMat == undefined then return undefined
            if classOf origMat == glTFMaterial then return origMat

            local h = SafeGetHandle origMat
            local cIdx = findItem matConvertedKeys h
            if cIdx > 0 then return matConvertedVals[cIdx]

            -- Multi/Sub-Object: preservar todos os IDs e preencher slots vazios
            if classOf origMat == Multimaterial do
            (
                local newMulti = Multimaterial numsubs:origMat.numsubs name:(GetStableMaterialAlias origMat)
                for i = 1 to origMat.numsubs do
                (
                    newMulti.materialIDList[i] = origMat.materialIDList[i]
                    newMulti.names[i] = origMat.names[i]
                    local sub = origMat.materialList[i]
                    if sub != undefined then
                        newMulti.materialList[i] = ConvertMaterialToGLTF sub texDir engine:engine reuseCache:reuseCache allowBake:allowBake allowGlass:allowGlass allowLightMtl:allowLightMtl
                    else
                        newMulti.materialList[i] = glTFMaterial name:("Empty_Sub_" + (i as string))
                )
                append matConvertedKeys h
                append matConvertedVals newMulti
                return newMulti
            )

            -- Desembrulha materiais compostos (CoronaLayeredMtl, VRayBlendMtl, Blend, Shell_Material)
            if isProperty origMat #baseMtl and origMat.baseMtl != undefined do
                return (ConvertMaterialToGLTF origMat.baseMtl texDir engine:engine reuseCache:reuseCache allowBake:allowBake allowGlass:allowGlass allowLightMtl:allowLightMtl)
            if isProperty origMat #map1 and classOf origMat == Blend and origMat.map1 != undefined do
                return (ConvertMaterialToGLTF origMat.map1 texDir engine:engine reuseCache:reuseCache allowBake:allowBake allowGlass:allowGlass allowLightMtl:allowLightMtl)

            local aliasName = GetStableMaterialAlias origMat
            local clsName = toLower ((classOf origMat) as string)
            local gMat = glTFMaterial name:aliasName

            -- Light Materials / Telas / Lightboxes (Emissão calibrada 35%)
            if allowLightMtl and (findString clsName "lightmtl" != undefined) do
            (
                local lColor = if isProperty origMat #color then origMat.color else (color 255 255 255)
                local lMap = if isProperty origMat #texmap then origMat.texmap else undefined
                local resolvedMap = ResolveTexmapToBitmap lMap texDir (aliasName + "_light") reuseCache:reuseCache allowBake:allowBake

                if resolvedMap != undefined then
                (
                    gMat.baseColor = color 255 255 255
                    gMat.baseColorMap = resolvedMap
                    gMat.emissionColor = color 90 90 90
                    gMat.emissionMap = resolvedMap
                )
                else
                (
                    gMat.baseColor = lColor
                    gMat.emissionColor = color ((lColor.r * 0.35) as integer) ((lColor.g * 0.35) as integer) ((lColor.b * 0.35) as integer)
                )
                gMat.roughness = 0.4

                appendIfUnique emissiveMatAliases aliasName
                append matConvertedKeys h
                append matConvertedVals gMat
                return gMat
            )

            -- ================================================================
            -- TRADUÇÃO FÍSICA CORONA (Legacy & Physical) / V-RAY -> glTF PBR
            -- ================================================================
            local isCoronaLegacy = (findString clsName "coronalegacy" != undefined) or (clsName == "coronamtl")
            local isCoronaPhys   = (findString clsName "coronaphysical" != undefined)

            -- 1. Base Color / Diffuse (respeitando levelDiffuse / baseLevel)
            local baseCol = color 180 180 180
            if isProperty origMat #baseColor then baseCol = origMat.baseColor
            else if isProperty origMat #colorDiffuse then baseCol = origMat.colorDiffuse
            else if isProperty origMat #diffuse then baseCol = origMat.diffuse

            local diffLevel = 1.0
            if isProperty origMat #levelDiffuse then diffLevel = origMat.levelDiffuse
            else if isProperty origMat #baseLevel then diffLevel = origMat.baseLevel
            gMat.baseColor = color ((baseCol.r * diffLevel) as integer) ((baseCol.g * diffLevel) as integer) ((baseCol.b * diffLevel) as integer)

            local diffMap = undefined
            local diffMapOn = true
            local diffMapAmt = 100.0
            if isProperty origMat #baseTexmap then
            (
                diffMap = origMat.baseTexmap
                if isProperty origMat #baseTexmapOn do diffMapOn = origMat.baseTexmapOn
                if isProperty origMat #baseMapAmount do diffMapAmt = origMat.baseMapAmount
            )
            else if isProperty origMat #texmapDiffuse then
            (
                diffMap = origMat.texmapDiffuse
                if isProperty origMat #texmapOnDiffuse do diffMapOn = origMat.texmapOnDiffuse
                if isProperty origMat #mapamountDiffuse do diffMapAmt = origMat.mapamountDiffuse
            )
            else if isProperty origMat #texmap_diffuse then
            (
                diffMap = origMat.texmap_diffuse
                if isProperty origMat #texmap_diffuse_on do diffMapOn = origMat.texmap_diffuse_on
                if isProperty origMat #texmap_diffuse_multiplier do diffMapAmt = origMat.texmap_diffuse_multiplier
            )

            if diffMap != undefined and diffMapOn and diffMapAmt > 0.5 do
            (
                gMat.baseColorMap = ResolveTexmapToBitmap diffMap texDir (aliasName + "_base") reuseCache:reuseCache allowBake:allowBake
                if gMat.baseColorMap != undefined do
                (
                    -- CRÍTICO glTF 2.0: no glTF, baseColorFactor MULTIPLICA baseColorTexture!
                    -- No Corona/V-Ray, quando baseMapAmount = 100%, a textura SUBSTITUI o baseColor (que muitas vezes é preto, ex: [0,3,18]!).
                    local wFactor = amax 0.0 (amin 1.0 (diffMapAmt / 100.0))
                    local effR = ((baseCol.r * (1.0 - wFactor)) + (255.0 * wFactor)) * diffLevel
                    local effG = ((baseCol.g * (1.0 - wFactor)) + (255.0 * wFactor)) * diffLevel
                    local effB = ((baseCol.b * (1.0 - wFactor)) + (255.0 * wFactor)) * diffLevel
                    gMat.baseColor = color (amax 0 (amin 255 (effR as integer))) (amax 0 (amin 255 (effG as integer))) (amax 0 (amin 255 (effB as integer)))
                )
            )

            -- 2. Detecção de Metal / Cromo (Corona Physical metalnessMode / baseIor >= 3 / Corona Legacy fresnelIor >= 3 / nome)
            local isMetal = false
            local reflLevel = 1.0
            local mNameLow = toLower origMat.name
            if isProperty origMat #levelReflect then reflLevel = origMat.levelReflect

            if (isCoronaPhys and isProperty origMat #metalnessMode and origMat.metalnessMode == 1) or
               (isProperty origMat #baseIor and origMat.baseIor >= 3.0) or
               (isCoronaLegacy and isProperty origMat #fresnelIor and origMat.fresnelIor >= 3.0 and reflLevel >= 0.45) or
               (findString mNameLow "crom" != undefined) or (findString mNameLow "chrom" != undefined) or (findString mNameLow "inox" != undefined) then
            (
                isMetal = true
                gMat.metalness = 1.0
                appendIfUnique chromeMatAliases aliasName
                if isCoronaLegacy and isProperty origMat #colorReflect and origMat.colorReflect != undefined then
                    gMat.baseColor = origMat.colorReflect
                else if (gMat.baseColor.r + gMat.baseColor.g + gMat.baseColor.b) < 90 do
                    gMat.baseColor = color 215 215 220
            )
            else if isProperty origMat #reflection_metalness then
            (
                gMat.metalness = origMat.reflection_metalness
                if gMat.metalness > 0.7 do isMetal = true
            )
            else
            (
                gMat.metalness = 0.0
            )

            -- 3. Roughness / Glossiness (detecção automática de modo Glossiness vs Roughness!)
            -- glTF 2.0 / WebGPU trabalha sempre em ROUGHNESS (0=espelho, 1=fosco).
            local isGlossMode = false
            local roughVal = 0.5

            if isCoronaPhys and isProperty origMat #baseRoughness then
            (
                -- CoronaPhysicalMtl: roughnessMode == 1 significa Glossiness (Corona armazena o valor de Glossiness em baseRoughness!)
                if isProperty origMat #roughnessMode and origMat.roughnessMode == 1 then
                (
                    isGlossMode = true
                    roughVal = InvertGloss origMat.baseRoughness
                )
                else
                (
                    isGlossMode = false
                    roughVal = origMat.baseRoughness
                )
            )
            else if isCoronaLegacy and isProperty origMat #reflectGlossiness then
            (
                isGlossMode = true
                if reflLevel < 0.05 then
                    roughVal = 0.96 -- Reflexo desligado no Corona -> 100% fosco (carpete, reboco, tecido)
                else
                (
                    local invG = InvertGloss origMat.reflectGlossiness
                    roughVal = invG + (1.0 - reflLevel) * (1.0 - invG) * 0.7
                )
            )
            else if isProperty origMat #reflection_glossiness then
            (
                -- VRayMtl: brdf_useRoughness == true -> Roughness; false -> Glossiness
                if isProperty origMat #brdf_useRoughness and origMat.brdf_useRoughness == true then
                (
                    isGlossMode = false
                    roughVal = origMat.reflection_glossiness
                )
                else
                (
                    isGlossMode = true
                    roughVal = InvertGloss origMat.reflection_glossiness
                )
            )

            if isMetal do roughVal = amax 0.04 (amin roughVal 0.45)
            gMat.roughness = amax 0.04 (amin 0.98 roughVal)

            -- Mapa de Roughness / Glossiness (inverte fisicamente o bitmap quando o material está em modo Glossiness!)
            if roughVal < 0.92 do
            (
                local roughMap = undefined
                if isProperty origMat #baseRoughnessTexmap then roughMap = origMat.baseRoughnessTexmap
                else if isProperty origMat #texmapReflectGlossiness then roughMap = origMat.texmapReflectGlossiness
                else if isProperty origMat #texmap_reflectionGlossiness then roughMap = origMat.texmap_reflectionGlossiness

                if roughMap != undefined and isProperty gMat #roughnessMap do
                (
                    local resolvedRough = ResolveTexmapToBitmap roughMap texDir (aliasName + "_rough") reuseCache:reuseCache allowBake:allowBake
                    if resolvedRough != undefined do
                    (
                        if isGlossMode then
                        (
                            local invTex = InvertBitmapToRoughness resolvedRough texDir (aliasName + "_rough") reuseCache:reuseCache
                            if invTex != undefined then gMat.roughnessMap = invTex
                        )
                        else
                        (
                            gMat.roughnessMap = resolvedRough
                        )
                    )
                )
            )

            -- Mapa de Metalness
            local metalMap = undefined
            if isProperty origMat #metalnessTexmap then metalMap = origMat.metalnessTexmap
            else if isProperty origMat #texmap_metalness then metalMap = origMat.texmap_metalness
            if metalMap != undefined and isProperty gMat #metalnessMap do
                gMat.metalnessMap = ResolveTexmapToBitmap metalMap texDir (aliasName + "_metal") reuseCache:reuseCache allowBake:allowBake

            -- Normal / Bump Map
            local bumpMap = undefined
            if isProperty origMat #baseBumpTexmap then bumpMap = origMat.baseBumpTexmap
            else if isProperty origMat #texmapBump then bumpMap = origMat.texmapBump
            else if isProperty origMat #texmap_bump then bumpMap = origMat.texmap_bump
            if bumpMap != undefined and isProperty gMat #normalMap do
            (
                -- Se for CoronaNormal / VRayNormalMap, extrai o mapa interno se existir
                local innerNormal = bumpMap
                if isProperty bumpMap #normalMap and bumpMap.normalMap != undefined then innerNormal = bumpMap.normalMap
                else if isProperty bumpMap #normal_map and bumpMap.normal_map != undefined then innerNormal = bumpMap.normal_map
                gMat.normalMap = ResolveTexmapToBitmap innerNormal texDir (aliasName + "_normal") reuseCache:reuseCache allowBake:allowBake
            )

            -- Folhagens / Plantas (Translucency -> doubleSided + evita escurecimento)
            if isProperty origMat #translucencyFraction and origMat.translucencyFraction > 0.05 do
            (
                if isProperty gMat #doubleSided do gMat.doubleSided = on
                gMat.roughness = 0.65
                gMat.metalness = 0.0
            )

            -- Vidro (Transmission PBR + Alpha Blend para transparência real em WebGL e WebGPU)
            if allowGlass do
            (
                local refrLevel = 0.0
                if isProperty origMat #refractionAmount then refrLevel = origMat.refractionAmount
                else if isProperty origMat #levelRefract then refrLevel = origMat.levelRefract
                else if isProperty origMat #refraction then
                (
                    if classOf origMat.refraction == Color then
                        refrLevel = ((origMat.refraction.r + origMat.refraction.g + origMat.refraction.b) / 765.0)
                )
                local isGlassByName = (findString mNameLow "vidro" != undefined) or (findString mNameLow "glass" != undefined)
                if refrLevel > 0.25 or isGlassByName do
                (
                    appendIfUnique glassMatAliases aliasName
                    if isProperty gMat #enableTransmission do gMat.enableTransmission = on
                    if isProperty gMat #transmission do gMat.transmission = if refrLevel > 0.25 then (amin 0.95 refrLevel) else 0.92
                    if isProperty gMat #alphaMode do gMat.alphaMode = 3 -- Blend (3ds Max 2024: 1=Opaque, 2=Mask, 3=Blend)
                    if isProperty gMat #alpha do gMat.alpha = 0.25
                    gMat.roughness = 0.06
                    gMat.metalness = 0.0
                )
            )

            -- Opacidade escalar do material (Corona / V-Ray)
            local opScalar = 1.0
            if isProperty origMat #opacityLevel then opScalar = origMat.opacityLevel
            else if isProperty origMat #levelOpacity then opScalar = origMat.levelOpacity
            if isProperty origMat #opacityColor and classOf origMat.opacityColor == Color then
                opScalar = opScalar * ((origMat.opacityColor.r + origMat.opacityColor.g + origMat.opacityColor.b) / 765.0)
            else if isProperty origMat #colorOpacity and classOf origMat.colorOpacity == Color do
                opScalar = opScalar * ((origMat.colorOpacity.r + origMat.colorOpacity.g + origMat.colorOpacity.b) / 765.0)

            -- Opacity Map (escala de cinza RGB 0..255 no AlphaMap + baseColorMap na mesma resolução!)
            local opMap = undefined
            if isProperty origMat #opacityTexmap then opMap = origMat.opacityTexmap
            else if isProperty origMat #texmapOpacity then opMap = origMat.texmapOpacity
            else if isProperty origMat #texmap_opacity then opMap = origMat.texmap_opacity
            if opMap != undefined do
            (
                -- reuseCache:false garante que alterações em CoronaColor / Opacity sempre sejam re-renderizadas!
                local bmOp = ResolveTexmapToBitmap opMap texDir (aliasName + "_op") reuseCache:false allowBake:allowBake
                if bmOp != undefined do
                (
                    local opW = 512, opH = 512
                    local grayAlphaTex = BakeGrayscaleOpacityMap bmOp opScalar texDir (aliasName + "_op") reuseCache:false outW:&opW outH:&opH
                    if grayAlphaTex != undefined do
                    (
                        if isProperty gMat #AlphaMap do gMat.AlphaMap = grayAlphaTex
                        if isProperty gMat #alphaMode do gMat.alphaMode = 3 -- BLEND (3ds Max 2024: 3=Blend)
                        if gMat.baseColorMap == undefined do
                            gMat.baseColorMap = CreateSolidColorMap gMat.baseColor "base" texDir w:opW h:opH
                    )
                )
            )

            if opScalar < 0.98 and opMap == undefined do
            (
                local aByte = amax 5 (amin 250 ((opScalar * 255.0) as integer))
                if isProperty gMat #alphaMode do gMat.alphaMode = 3 -- Blend (3ds Max 2024: 3=Blend)
                local solidAlpha = CreateSolidAlphaMap aByte texDir
                if solidAlpha != undefined and isProperty gMat #AlphaMap do gMat.AlphaMap = solidAlpha
                -- Garante baseColorMap preenchido para o GLTF_Export não zerar o RGB ao empacotar AlphaMap!
                if gMat.baseColorMap == undefined do
                    gMat.baseColorMap = CreateSolidColorMap gMat.baseColor "base" texDir
            )

            append matConvertedKeys h
            append matConvertedVals gMat
            gMat
        )

        -- ====================================================================
        -- CONVERSÃO SEGURA DE PROXIES (CProxy / VRayProxy) EM CLONE
        -- ====================================================================
        fn ConvertProxyNodeSafe node =
        (
            local cls = toLower ((classOf node) as string)
            if (findString cls "proxy" == undefined) then return true

            local previzBackup = undefined
            try
            (
                -- Para Corona Proxy, força Full Mesh (previzType = 3)
                if isProperty node #previzType do
                (
                    previzBackup = node.previzType
                    node.previzType = 3
                )

                local snap = snapshotAsMesh node
                if snap != undefined and snap.numverts > 0 and snap.numfaces > 0 then
                (
                    local invTM = inverse node.objectTransform
                    local tmpMesh = Editable_Mesh name:(node.name + "_tmpProxy")
                    tmpMesh.mesh = snap
                    -- Retorna de world-space para object-space
                    for v = 1 to tmpMesh.numverts do
                        setVert tmpMesh v ((getVert tmpMesh v) * invTM)
                    update tmpMesh

                    instanceReplace node tmpMesh
                    delete tmpMesh
                    return true
                )
                else
                (
                    if previzBackup != undefined do node.previzType = previzBackup
                    format "[Mirai360 GLB v2] Aviso: Proxy % gerou snapshot vazio.\n" node.name
                    return false
                )
            )
            catch
            (
                if previzBackup != undefined do try (node.previzType = previzBackup) catch ()
                format "[Mirai360 GLB v2] Erro ao converter proxy %: %\n" node.name (getCurrentException())
                return false
            )
        )

        -- ====================================================================
        -- METADADOS JSON (LUZES KELVIN->RGB & CÂMERAS LIVRES/COM ALVO)
        -- ====================================================================
        fn ExportMetadataJson jsonPath targetNodes geoNodes =
        (
            local f = createFile jsonPath
            if f == undefined then return false

            -- Calcula bounding box exata da geometria no mesmo espaço das luzes (para alinhamento 100% preciso no Viewer)
            local bMin = [1e9, 1e9, 1e9]
            local bMax = [-1e9, -1e9, -1e9]
            local hasBBox = false
            for g in geoNodes where (isValidNode g) do
            (
                try
                (
                    if g.min.x < bMin.x do bMin.x = g.min.x
                    if g.min.y < bMin.y do bMin.y = g.min.y
                    if g.min.z < bMin.z do bMin.z = g.min.z
                    if g.max.x > bMax.x do bMax.x = g.max.x
                    if g.max.y > bMax.y do bMax.y = g.max.y
                    if g.max.z > bMax.z do bMax.z = g.max.z
                    hasBBox = true
                )
                catch ()
            )

            format "{\n  \"generator\": \"Mirai360_GLB_Exporter_v2\",\n" to:f
            if hasBBox do
                format "  \"bboxMin\": [%, %, %],\n  \"bboxMax\": [%, %, %],\n" bMin.x bMin.y bMin.z bMax.x bMax.y bMax.z to:f

            format "  \"lights\": [\n" to:f
            local lightCount = 0
            for n in targetNodes where (superClassOf n == light) do
            (
                local h = SafeGetHandle n
                local baseH = SafeGetHandle n.baseObject
                local instGroup = "LSet_" + (baseH as string)
                local pos = n.transform.pos
                local dir = -n.transform.row3

                local c = color 255 255 255
                local useKelvin = (isProperty n #colorMode and n.colorMode == 1) or (isProperty n #colorType and n.colorType == 1) or (isProperty n #color_mode and n.color_mode == 1)
                if useKelvin and isProperty n #blackbodyTemp then
                    c = KelvinToRGB n.blackbodyTemp
                else if useKelvin and isProperty n #temperature then
                    c = KelvinToRGB n.temperature
                else if isProperty n #color then
                    c = n.color
                else if isProperty n #rgb then
                    c = n.rgb

                local inten = 1.0
                if isProperty n #intensity then inten = n.intensity
                else if isProperty n #multiplier then inten = n.multiplier

                -- Formato real da luz (sphere, rectangle, disc, cylinder)
                local lShape = "disc"
                if isProperty n #shape do
                (
                    case n.shape of
                    (
                        0: lShape = "sphere"
                        1: lShape = "rectangle"
                        2: lShape = "disc"
                        3: lShape = "cylinder"
                    )
                )

                -- Dimensões e ângulo de cone (directionality no Corona)
                local lW = 15.0, lH = 15.0
                if isProperty n #width and n.width != undefined do lW = amax 1.0 n.width
                if isProperty n #height and n.height != undefined do lH = amax 1.0 n.height
                if isProperty n #radius and n.radius != undefined do (lW = amax 1.0 (n.radius * 2.0); lH = lW)

                local coneDeg = 55.0
                if isProperty n #directionality and n.directionality != undefined do
                    coneDeg = amax 12.0 (amin 85.0 ((1.0 - n.directionality) * 90.0))

                -- Verifica se a luz é visível diretamente na câmera (Corona: visibleDirectly / V-Ray: not invisible)
                local isVisible = true
                if isProperty n #visibleDirectly then isVisible = (n.visibleDirectly == true)
                else if isProperty n #invisible then isVisible = (n.invisible == false)

                if lightCount > 0 do format ",\n" to:f
                format "    {\"handle\": %, \"instanceGroup\": \"%\", \"name\": \"%\", \"class\": \"%\", \"shape\": \"%\", \"pos\": [%, %, %], \"dir\": [%, %, %], \"width\": %, \"height\": %, \"coneAngle\": %, \"rgb\": [%, %, %], \"intensity\": %, \"visible\": %, \"bloom\": %}" h instGroup (SanitizeName n.name) ((classOf n) as string) lShape pos.x pos.y pos.z dir.x dir.y dir.z lW lH coneDeg c.r c.g c.b inten isVisible isVisible to:f
                lightCount += 1
            )

            format "\n  ],\n  \"emissiveMaterials\": [\n" to:f
            for i = 1 to emissiveMatAliases.count do
            (
                if i > 1 do format ",\n" to:f
                format "    \"%\"" emissiveMatAliases[i] to:f
            )

            format "\n  ],\n  \"materialPresets\": {\n    \"glass\": [" to:f
            for i = 1 to glassMatAliases.count do
            (
                if i > 1 do format ", " to:f
                format "\"%\"" glassMatAliases[i] to:f
            )
            format "],\n    \"chrome\": [" to:f
            for i = 1 to chromeMatAliases.count do
            (
                if i > 1 do format ", " to:f
                format "\"%\"" chromeMatAliases[i] to:f
            )
            format "]\n  },\n  \"cameras\": [\n" to:f
            local camCount = 0
            for n in targetNodes where (superClassOf n == camera) do
            (
                local h = SafeGetHandle n
                local pos = n.transform.pos
                local fovVal = 55.0
                if isProperty n #specify_fov and n.specify_fov == false and isProperty n #focal_length_mm and isProperty n #film_width_mm and n.focal_length_mm > 0.1 then
                    fovVal = 2.0 * (atan (n.film_width_mm / (2.0 * n.focal_length_mm)))
                else if isProperty n #fov then
                    fovVal = n.fov
                local hasTarget = (n.target != undefined)
                local tPos = if hasTarget then n.target.transform.pos else (pos + (-n.transform.row3 * 300.0))

                if camCount > 0 do format ",\n" to:f
                format "    {\"handle\": %, \"name\": \"%\", \"pos\": [%, %, %], \"target\": [%, %, %], \"fov\": %, \"freeCamera\": %}" h (SanitizeName n.name) pos.x pos.y pos.z tPos.x tPos.y tPos.z fovVal (not hasTarget) to:f
                camCount += 1
            )

            format "\n  ]\n}\n" to:f
            close f
            true
        )

        -- ====================================================================
        -- PIPELINE PRINCIPAL DE EXPORTAÇÃO
        -- ====================================================================
        on ddl_presets selected idx do
        (
            case idx of
            (
                1: spn_vertex_percent.value = 15.0
                2: spn_vertex_percent.value = 35.0
                3: spn_vertex_percent.value = 50.0
            )
        )

        on btn_browse pressed do
        (
            local p = getSaveFileName caption:"Salvar cena Mirai360 (.glb)" types:"glTF Binary (*.glb)|*.glb|"
            if p != undefined do edt_export_path.text = p
        )

        on btn_export pressed do
        (
            local exportPath = trimRight (trimLeft edt_export_path.text)
            if exportPath == "" do
            (
                messageBox "Escolha o arquivo .glb de destino antes de exportar." title:"Mirai360 GLB v2"
                return false
            )
            if toLower (getFilenameType exportPath) != ".glb" do exportPath += ".glb"

            local sourceNodes = #()
            if chk_selected_only.checked then
            (
                sourceNodes = selection as array
                if sourceNodes.count == 0 do
                (
                    messageBox "A opção 'Apenas Selecionados' está marcada, mas nenhum objeto está selecionado." title:"Mirai360 GLB v2"
                    return false
                )
            )
            else
            (
                sourceNodes = for n in objects where (not n.isHiddenInVpt) collect n
            )

            -- Bloqueia botão durante execução (sempre restaurado no final)
            btn_export.enabled = false
            local origSel = selection as array
            tempNodesToDelete = #()
            matAliasCacheKeys = #()
            matAliasCacheVals = #()
            matConvertedKeys = #()
            matConvertedVals = #()
            emissiveMatAliases = #()
            glassMatAliases = #()
            chromeMatAliases = #()

            local exportDir = getFilenamePath exportPath
            local baseName = getFilenameFile exportPath
            local texDir = exportDir + "textures"
            makeDir texDir all:true

            local ok = false
            try
            (
                LogStatus "Preparando clones não-destrutivos (Geometria + Splines Renderizáveis/LEDs)..." val:10
                local geoSources = for n in sourceNodes where (
                    (superClassOf n == GeometryClass and (not chk_skip_non_renderable.checked or n.renderable)) or
                    (superClassOf n == shape and isProperty n #render_renderable and n.render_renderable == true and (not chk_skip_non_renderable.checked or n.renderable))
                ) collect n

                local clones = #()
                if geoSources.count > 0 do
                (
                    maxOps.cloneNodes geoSources cloneType:#copy newNodes:&clones
                    tempNodesToDelete = clones
                    InstanceMgr.MakeObjectsUnique clones #individual
                    -- Converte Splines renderizáveis (ex.: fitas de LED com LightMtl) em Mesh real para o GLTF_Export
                    for c in clones where (superClassOf c == shape) do
                    (
                        try (convertToMesh c) catch ()
                    )
                )

                -- Proxies
                if chk_convert_proxies.checked do
                (
                    LogStatus "Convertendo Proxies com segurança..." val:25
                    for c in clones do ConvertProxyNodeSafe c
                )

                -- ProOptimizer opcional
                if chk_optimize.checked do
                (
                    LogStatus "Otimizando malhas acima do limiar..." val:45
                    for c in clones do
                    (
                        try
                        (
                            local fCount = getPolygonCount c
                            if fCount[1] > spn_face_threshold.value do
                            (
                                local opt = ProOptimizer()
                                opt.VertexPercent = spn_vertex_percent.value
                                opt.KeepUV = chk_keep_uv.checked
                                opt.KeepMaterialBoundaries = chk_keep_uv.checked
                                addModifier c opt
                                opt.Calculate = true
                            )
                        )
                        catch ()
                    )
                )

                -- Conversão de Materiais (somente dos nós efetivamente exportados)
                LogStatus "Convertendo materiais PBR para glTFMaterial..." val:65
                local eng = if ddl_engine.selection == 1 then "Corona" else "VRay"
                for c in clones where (c.material != undefined) do
                (
                    c.material = ConvertMaterialToGLTF c.material texDir engine:eng reuseCache:chk_reuse_textures.checked allowBake:chk_auto_bake.checked allowGlass:chk_glass.checked allowLightMtl:chk_light_mtl.checked

                    -- Suporte a Object Properties -> Visibility (< 1.0, ex.: 0.18 no box translúcido!)
                    local visCtrl = getVisController c
                    if visCtrl != undefined do
                    (
                        local visVal = 1.0
                        try (visVal = visCtrl.value) catch ()
                        if visVal > 0.01 and visVal < 0.99 do
                        (
                            local aByte = amax 12 (amin 250 ((visVal * 255.0) as integer))
                            local solidAlpha = CreateSolidAlphaMap aByte texDir
                            local matCopy = copy c.material
                            if classOf matCopy == MultiMaterial then
                            (
                                for s = 1 to matCopy.numsubs where (matCopy[s] != undefined) do
                                (
                                    local subCopy = copy matCopy[s]
                                    if isProperty subCopy #alphaMode do subCopy.alphaMode = 3 -- Blend
                                    if solidAlpha != undefined and isProperty subCopy #AlphaMap do subCopy.AlphaMap = solidAlpha
                                    if isProperty subCopy #baseColorMap and subCopy.baseColorMap == undefined do
                                        subCopy.baseColorMap = CreateSolidColorMap subCopy.baseColor "base" texDir
                                    matCopy[s] = subCopy
                                )
                            )
                            else
                            (
                                if isProperty matCopy #alphaMode do matCopy.alphaMode = 3 -- Blend
                                if solidAlpha != undefined and isProperty matCopy #AlphaMap do matCopy.AlphaMap = solidAlpha
                                if isProperty matCopy #baseColorMap and matCopy.baseColorMap == undefined do
                                    matCopy.baseColorMap = CreateSolidColorMap matCopy.baseColor "base" texDir
                            )
                            c.material = matCopy
                            -- Garante que o GLTF_Export nativo não descarte o objeto por ter visibility < 1.0
                            try (c.visibility = true) catch ()
                        )
                    )
                )

                -- Metadados JSON (Luzes + Câmeras + Bounding Box)
                if chk_export_metadata.checked do
                (
                    LogStatus "Exportando metadados de luzes e câmeras (.json)..." val:80
                    ExportMetadataJson (exportDir + baseName + "_metadata.json") sourceNodes clones
                )

                -- Exportação GLB nativa
                LogStatus "Exportando arquivo .GLB..." val:90
                select clones
                ok = exportFile exportPath #noPrompt selectedOnly:true using:GLTF_Export
            )
            catch
            (
                format "[Mirai360 GLB v2] ERRO NA EXPORTAÇÃO: %\n" (getCurrentException())
                messageBox ("Erro durante a exportação:\n" + (getCurrentException())) title:"Mirai360 GLB v2"
            )

            -- Limpeza garantida dos clones e restauração da seleção antes da compressão Web
            for t in tempNodesToDelete where (isValidNode t) do try (delete t) catch ()
            try (select (for n in origSel where (isValidNode n) collect n)) catch ()

            local sizeMsg = ""
            if ok and chk_web_compress.checked and (doesFileExist exportPath) do
            (
                try
                (
                    local rawBytes = (getFileSize exportPath) as float
                    local rawMB = rawBytes / 1048576.0
                    local maxRes = case ddl_tex_res.selection of
                    (
                        1: 2048
                        2: 4096
                        3: 1024
                        default: 2048
                    )
                    local viewerDir = pathConfig.normalizePath (g_MiraiGLB_v3_ScriptDir + "..\\viewer")
                    local compressJs = viewerDir + "\\scripts\\compress-glb.mjs"
                    if (doesFileExist compressJs) then
                    (
                        LogStatus ("Comprimindo GLB p/ Web (Draco + WebP " + (maxRes as string) + "px)...") val:95
                        local cmd = "node \"" + compressJs + "\" \"" + exportPath + "\" --inplace " + (maxRes as string)
                        local exitCode = 0
                        HiddenDOSCommand cmd startpath:viewerDir donotwait:false ExitCode:&exitCode
                        local finalBytes = (getFileSize exportPath) as float
                        local finalMB = finalBytes / 1048576.0
                        if exitCode == 0 and finalBytes > 0 and finalBytes < rawBytes then
                        (
                            local savedPct = ((1.0 - (finalBytes / rawBytes)) * 100.0)
                            sizeMsg = "\nCompressão Web (Draco + WebP): " + (formattedPrint rawMB format:".2f") + " MB  ->  " + (formattedPrint finalMB format:".2f") + " MB (-" + (formattedPrint savedPct format:".1f") + "%)"
                        )
                    )
                    else
                    (
                        format "[Mirai360 GLB v3] Aviso: compressor nao encontrado em %\n" compressJs
                    )
                )
                catch
                (
                    format "[Mirai360 GLB v3] Aviso na compressao Web: %\n" (getCurrentException())
                )
            )

            btn_export.enabled = true

            if ok then
            (
                LogStatus ("Concluído com sucesso: " + baseName + ".glb") val:100
                messageBox ("Exportação concluída!\n" + exportPath + sizeMsg) title:"Mirai360 GLB v3"
            )
            else
            (
                LogStatus "Exportação finalizada com avisos/erros. Verifique o Listener (F11)." val:0
            )
        )
    )

    createDialog g_MiraiGLB_v3_Rollout
)
