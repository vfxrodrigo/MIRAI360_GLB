/*
================================================================================
MIRAI360 - EXPORTADOR & OTIMIZADOR WEB GLB (v1.5.0)
Desenvolvido para pipeline de estandes, arquitetura promocional e cenografia.
Compatível com: 3ds Max 2023, 2024, 2025, 2026.
Renderizadores: Corona Render (Padrão) e V-Ray.

ATUALIZAÇÕES v1.5.0:
1. CORREÇÃO DEFINITIVA DE CHAOS SCATTER / CORONA SCATTER:
   - Conversão nativa com TimeValue em ticks inteiros (currentTime as integer).
   - Gera com precisão todos os produtos/proxies (sapatos em prateleiras, plantas).
   - Força renderable = true e isHidden = false em todas as instâncias geradas.
2. INDEPENDÊNCIA TOTAL DE GRUPOS E INSTÂNCIAS (MAKE UNIQUE + UNGROUP RECURSIVO):
   - Desfaz todas as instâncias nos clones (InstanceMgr.MakeObjectsUnique #individual).
   - Dissolve recursivamente todos os grupos e subgrupos da seleção antes de processar malhas e materiais.
   - Elimina conflitos de UVs e materiais causados por objetos agrupados ou instanciados.
3. PRESERVAÇÃO ROBUSTA DE MULTI/SUB-OBJECT MATERIALS:
   - Mapeamento exato de todos os sub-materiais e IDs de faces.
   - Preenchimento seguro de slots vazios com glTF padrão para garantir que o exportador GLTF não descarte IDs.
4. LIGHTBOXES, TOTENS E TELAS FOTOGRÁFICAS SEM ESTOURAMENTO BRANCO:
   - Fotos e artes de comunicação visual (160x260 Frente/Verso, 150x280, etc.) são aplicadas no BaseColor.
   - Emissão calibrada com intensidade suave (35%), exibindo a arte nítida e realista sem estourar em branco sólido no Bloom.
5. LOCALIZAÇÃO E SANITIZAÇÃO DE TEXTURAS:
   - Texturas externas com espaços, parênteses e caracteres especiais são copiadas localmente com nomes seguros para a pasta de exportação, garantindo 100% de sucesso na incorporação do .glb.
6. CORES NATIVAS DE LUZES (RGB E KELVIN TEMPERATURE):
   - Conversão matemática precisa de temperatura de cor (Kelvin 1000K-12000K) para RGB.
7. FILTRO DE GUIAS NÃO-RENDERIZÁVEIS:
   - Linhas e planos guias com renderable = false são ocultados da exportação final.
================================================================================
*/

global roll_mirai360_exporter
try (destroyDialog roll_mirai360_exporter) catch ()

rollout roll_mirai360_exporter "Mirai360 - Exportador & Otimizador Web (v1.5.0)" width:460 height:760
(
    -- HEADER VISUAL
    group "Configuração de Render"
    (
        dropdownList ddl_engine "Motor de Render da Cena:" items:#("Corona Render (Padrão)", "V-Ray Render") selection:1 width:420
    )

    -- OTIMIZAÇÃO DE MALHA (ProOptimizer)
    group "1. Redução Inteligente de Polígonos"
    (
        checkbox chk_optimize "Ativar Redução Automática de Malha" checked:true
        spinner spn_face_threshold "Otimizar malhas acima de (faces):" range:[500, 2000000, 20000] type:#integer fieldWidth:70
        dropdownList ddl_presets "Predefinição de Vértices:" items:#("Pessoas / Vegetação Alta (15%)", "Mobiliário / Decoração (35%)", "Geral Equilibrado (50%)", "Personalizado") selection:1 width:420
        spinner spn_vertex_percent "Vértices a manter (%):" range:[1.0, 100.0, 15.0] type:#float fieldWidth:70
        checkbox chk_keep_uv "Preservar UVs e Bordas de Materiais" checked:true
    )

    -- CONVERSÃO DE ELEMENTOS ESPECIAIS & SCATTER
    group "2. Recursos da Cena e Elementos Especiais"
    (
        checkbox chk_convert_scatter "Converter Chaos Scatter / Corona Scatter em Malha" checked:true
        checkbox chk_all_scatters "Buscar Scatters associados à seleção na cena" checked:true
        checkbox chk_skip_non_renderable "Ocultar Guias/Splines não-renderizáveis (renderable = false)" checked:true
        checkbox chk_convert_proxies "Converter Proxies (Corona / V-Ray) em Malha Real" checked:true
        checkbox chk_auto_bake "Auto-Baking de Mapas Procedurais / Cropping / Composite" checked:true
        checkbox chk_glass "Materiais de Vidro (Transmission PBR)" checked:true
        checkbox chk_light_mtl "Converter Light Materials e Telas (Emissão Calibrada)" checked:true
        checkbox chk_export_lights_cams "Exportar Metadados de Luzes & Câmeras (.json)" checked:true
    )

    -- DESTINO E EXPORTAÇÃO
    group "3. Arquivo ou Pasta de Destino (.glb)"
    (
        editText edt_export_path "" text:"" width:340 across:2
        button btn_browse "Procurar..." width:70 height:20 offset:[0, -2]
    )

    progressBar pb_progress "Progresso" value:0 width:420 height:12 color:(color 60 170 240)
    label lbl_status "Selecione os objetos no 3ds Max e clique em Exportar." align:#left width:420

    button btn_export "EXPORTAR SELEÇÃO (.GLB)" width:420 height:42 bold:true

    ------------------------------------------------------------------------
    -- FUNÇÕES INTERNAS DE PROCESSAMENTO
    ------------------------------------------------------------------------

    local bakedTempFiles = #()
    local matCacheMap = #()
    local matCacheOrig = #()
    local texCacheMap = #()
    local texCacheResult = #()

    fn LogStatus msg val:undefined =
    (
        lbl_status.text = msg
        if val != undefined do pb_progress.value = val
        windows.processPostedMessages()
    )

    fn InvertValue v =
    (
        if v == undefined then 0.0 else (1.0 - v)
    )

    -- Sanitiza nome de arquivos para evitar erros no exportador glTF
    fn SanitizeFilename str =
    (
        if str == undefined then return "tex"
        local cleanStr = ""
        local validChars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
        for i = 1 to str.count do
        (
            local c = str[i]
            if (findString validChars c != undefined) then
                cleanStr += c
            else
                cleanStr += "_"
        )
        if cleanStr == "" do cleanStr = "tex_asset"
        cleanStr
    )

    -- Copia o arquivo de textura com nome limpo para a pasta de exportação
    fn LocalizeAssetBitmap srcPath targetFolder =
    (
        if srcPath == undefined or not (doesFileExist srcPath) then return srcPath
        local origName = getFilenameFile srcPath
        local origExt = getFilenameType srcPath
        local cleanName = SanitizeFilename origName
        if not (doesFileExist targetFolder) do makeDir targetFolder
        local localFile = targetFolder + "\\" + cleanName + origExt
        
        if not (doesFileExist localFile) then
        (
            try (copyFile srcPath localFile) catch ()
        )
        if doesFileExist localFile then return localFile else return srcPath
    )

    -- Resolução Inteligente de Caminhos de Textura (Asset Tracker e Pasta da Cena)
    fn ResolveAssetFilePath rawPath =
    (
        if rawPath == undefined or rawPath == "" then return undefined
        if doesFileExist rawPath then return rawPath
        
        local baseFile = filenameFromPath rawPath
        
        -- 1. Procura na mesma pasta da cena aberta (.max)
        if maxFilePath != "" then
        (
            local inSceneDir = maxFilePath + baseFile
            if doesFileExist inSceneDir then return inSceneDir
            
            local subDirs = #("maps\\", "textures\\", "assets\\", "images\\", "tex\\")
            for sub in subDirs do
            (
                local inSub = maxFilePath + sub + baseFile
                if doesFileExist inSub then return inSub
            )
        )
        
        -- 2. Procura usando mapPaths do 3ds Max
        local maxResolved = mapPaths.getFullFilePath baseFile
        if maxResolved != "" and doesFileExist maxResolved then return maxResolved
        
        -- 3. Procura no Asset Tracker do 3ds Max
        try
        (
            local atsResolved = ATSOps.GetFileSystemPath baseFile
            if atsResolved != undefined and doesFileExist atsResolved then return atsResolved
        ) catch ()
        
        return undefined
    )

    -- Conversão precisa de Temperatura Kelvin para RGB [R, G, B]
    fn KelvinToRGB kelvinVal =
    (
        local k = (kelvinVal as float) / 100.0
        local r = 255.0, g = 255.0, b = 255.0
        
        -- Vermelho
        if k <= 66.0 then
            r = 255.0
        else
        (
            r = k - 60.0
            r = 329.698727446 * (r ^ -0.1332047592)
            if r < 0.0 do r = 0.0
            if r > 255.0 do r = 255.0
        )
        
        -- Verde
        if k <= 66.0 then
        (
            g = k
            g = 99.4708025861 * (log g) - 161.1195681661
            if g < 0.0 do g = 0.0
            if g > 255.0 do g = 255.0
        )
        else
        (
            g = k - 60.0
            g = 288.1221695283 * (g ^ -0.0755148492)
            if g < 0.0 do g = 0.0
            if g > 255.0 do g = 255.0
        )
        
        -- Azul
        if k >= 66.0 then
            b = 255.0
        else if k <= 19.0 then
            b = 0.0
        else
        (
            b = k - 10.0
            b = 138.5177312231 * (log b) - 305.0447927307
            if b < 0.0 do b = 0.0
            if b > 255.0 do b = 255.0
        )
        
        [r as integer, g as integer, b as integer]
    )

    -- Detecta se o mapa está recortado via Bitmap Parameters (Cropping/Placement)
    fn IsTexmapCropped mapNode =
    (
        if mapNode == undefined then return false
        if isProperty mapNode #apply and mapNode.apply == true then return true
        if isProperty mapNode #cropOn and mapNode.cropOn == true then return true
        if isProperty mapNode #cropon and mapNode.cropon == true then return true
        return false
    )

    -- Obtém coordenadas de recorte normalizadas [u, v, w, h]
    fn GetCropParams mapNode =
    (
        local u = 0.0, v = 0.0, w = 1.0, h = 1.0
        if isProperty mapNode #clipu do u = mapNode.clipu
        if isProperty mapNode #cropU do u = mapNode.cropU
        
        if isProperty mapNode #clipv do v = mapNode.clipv
        if isProperty mapNode #cropV do v = mapNode.cropV
        
        if isProperty mapNode #clipw do w = mapNode.clipw
        if isProperty mapNode #cropW do w = mapNode.cropW
        
        if isProperty mapNode #cliph do h = mapNode.cliph
        if isProperty mapNode #cropH do h = mapNode.cropH
        
        #(u, v, w, h)
    )

    -- Recorta fisicamente o bitmap do disco e grava nova imagem PNG
    fn CropAndSaveBitmap srcFile u v w h targetPath =
    (
        if not (doesFileExist srcFile) then return undefined
        local srcBmp = openBitmap srcFile
        if srcBmp == undefined then return undefined
        
        local fullW = srcBmp.width
        local fullH = srcBmp.height
        
        local cropX = int (u * fullW)
        local cropY = int (v * fullH)
        local cropW = int (w * fullW)
        local cropH = int (h * fullH)
        
        if cropX < 0 do cropX = 0
        if cropY < 0 do cropY = 0
        if cropW < 2 do cropW = 2
        if cropH < 2 do cropH = 2
        if (cropX + cropW) > fullW do cropW = fullW - cropX
        if (cropY + cropH) > fullH do cropH = fullH - cropY
        
        local destBmp = bitmap cropW cropH filename:targetPath
        pasteBitmap srcBmp destBmp (box2 cropX cropY cropW cropH) [0, 0]
        save destBmp
        close destBmp
        close srcBmp
        free destBmp
        free srcBmp
        
        if doesFileExist targetPath then return targetPath else return undefined
    )

    -- Extração / Auto-Bake e Recorte de texturas para glTF
    fn AutoBakeTexmap mapNode targetFolder baseName:undefined =
    (
        if mapNode == undefined then return undefined

        -- 0. Verificar Cache de Textura
        local cachedIdx = findItem texCacheMap mapNode
        if cachedIdx > 0 then return texCacheResult[cachedIdx]

        -- Resolver caminho de arquivo se estiver ausente no disco
        if isProperty mapNode #filename and mapNode.filename != undefined and mapNode.filename != "" then
        (
            if not (doesFileExist mapNode.filename) then
            (
                local resolved = ResolveAssetFilePath mapNode.filename
                if resolved != undefined and doesFileExist resolved do
                (
                    try (mapNode.filename = resolved) catch ()
                )
            )
        )

        -- 1. Se tem Cropping / Placement ativado nos parâmetros do Bitmap
        if IsTexmapCropped mapNode then
        (
            local cropParams = GetCropParams mapNode
            local u = cropParams[1], v = cropParams[2], w = cropParams[3], h = cropParams[4]
            
            if not (doesFileExist targetFolder) do makeDir targetFolder
            if baseName == undefined do baseName = "cropped_tex"
            local cleanBase = SanitizeFilename baseName
            local croppedName = (getFilenameFile (uniqueName (cleanBase + "_crop_"))) + ".png"
            local croppedPath = targetFolder + "\\" + croppedName
            
            local srcFilePath = undefined
            if isProperty mapNode #filename and doesFileExist mapNode.filename do srcFilePath = mapNode.filename
            
            local cropResult = undefined
            if srcFilePath != undefined then
            (
                cropResult = CropAndSaveBitmap srcFilePath u v w h croppedPath
            )
            
            -- Fallback para renderMap caso seja mapa procedural recortado ou paste falhe
            if cropResult == undefined then
            (
                try
                (
                    local b = renderMap mapNode size:[1024, 1024] filename:croppedPath
                    save b
                    close b
                    if doesFileExist croppedPath do cropResult = croppedPath
                )
                catch ()
            )
            
            if cropResult != undefined and doesFileExist cropResult then
            (
                append bakedTempFiles cropResult
                local newBmp = Bitmaptexture filename:cropResult
                newBmp.apply = false -- Desativa apply pois o arquivo já está recortado fisicamente
                if isProperty mapNode #coords and isProperty newBmp #coords then
                (
                    try
                    (
                        newBmp.coords.U_Offset = mapNode.coords.U_Offset
                        newBmp.coords.V_Offset = mapNode.coords.V_Offset
                        newBmp.coords.U_Tiling = mapNode.coords.U_Tiling
                        newBmp.coords.V_Tiling = mapNode.coords.V_Tiling
                        newBmp.coords.W_angle = mapNode.coords.W_angle
                    ) catch ()
                )
                append texCacheMap mapNode
                append texCacheResult newBmp
                return newBmp
            )
        )

        -- 2. Se for Bitmaptexture sem crop com PNG/JPG válido existente
        if classOf mapNode == Bitmaptexture then
        (
            if doesFileExist mapNode.filename then
            (
                local ext = toLower (getFilenameType mapNode.filename)
                if ext == ".png" or ext == ".jpg" or ext == ".jpeg" then
                (
                    local safeFile = LocalizeAssetBitmap mapNode.filename targetFolder
                    local safeBmp = Bitmaptexture filename:safeFile
                    if isProperty mapNode #coords and isProperty safeBmp #coords then
                    (
                        try
                        (
                            safeBmp.coords.U_Offset = mapNode.coords.U_Offset
                            safeBmp.coords.V_Offset = mapNode.coords.V_Offset
                            safeBmp.coords.U_Tiling = mapNode.coords.U_Tiling
                            safeBmp.coords.V_Tiling = mapNode.coords.V_Tiling
                            safeBmp.coords.W_angle = mapNode.coords.W_angle
                        ) catch ()
                    )
                    append texCacheMap mapNode
                    append texCacheResult safeBmp
                    return safeBmp
                )
            )
        )
        
        -- 3. Se for CoronaBitmap ou VRayBitmap sem crop com arquivo no disco
        if (isProperty mapNode #filename and doesFileExist mapNode.filename) then
        (
            local ext = toLower (getFilenameType mapNode.filename)
            if ext == ".png" or ext == ".jpg" or ext == ".jpeg" then
            (
                local safeFile = LocalizeAssetBitmap mapNode.filename targetFolder
                local safeBmp = Bitmaptexture filename:safeFile
                if isProperty mapNode #coords and isProperty safeBmp #coords then
                (
                    try
                    (
                        safeBmp.coords.U_Offset = mapNode.coords.U_Offset
                        safeBmp.coords.V_Offset = mapNode.coords.V_Offset
                        safeBmp.coords.U_Tiling = mapNode.coords.U_Tiling
                        safeBmp.coords.V_Tiling = mapNode.coords.V_Tiling
                        safeBmp.coords.W_angle = mapNode.coords.W_angle
                    ) catch ()
                )
                append texCacheMap mapNode
                append texCacheResult safeBmp
                return safeBmp
            )
        )

        -- 4. Se for nó procedural / composto (Composite, ColorCorrect, Gradient, Falloff, etc.)
        if not chk_auto_bake.checked then return undefined

        if not (doesFileExist targetFolder) do makeDir targetFolder
        if baseName == undefined do baseName = "baked_map"
        local cleanBase = SanitizeFilename baseName
        local bakedName = (getFilenameFile (uniqueName (cleanBase + "_"))) + ".png"
        local bakedPath = targetFolder + "\\" + bakedName

        try
        (
            local b = renderMap mapNode size:[1024, 1024] filename:bakedPath
            save b
            close b
            if doesFileExist bakedPath then
            (
                append bakedTempFiles bakedPath
                local newBmp = Bitmaptexture filename:bakedPath
                append texCacheMap mapNode
                append texCacheResult newBmp
                return newBmp
            )
        )
        catch
        (
            format "[Mirai360 Bake Warning] Nao foi possivel fazer bake de %: %\n" (classOf mapNode as string) (getCurrentException())
        )
        return undefined
    )

    -- Localiza objetos Chaos Scatter ou Corona Scatter associados à seleção ou na cena
    fn GetRelevantScatters selNodes includeAll:false =
    (
        local scattersToProcess = #()
        local allScatters = for o in objects where (isValidNode o and (matchPattern (classOf o as string) pattern:"*ChaosScatter*" or matchPattern (classOf o as string) pattern:"*CoronaScatter*")) collect o
        
        for s in allScatters do
        (
            if findItem selNodes s > 0 then
            (
                appendIfUnique scattersToProcess s
            )
            else if includeAll then
            (
                appendIfUnique scattersToProcess s
            )
            else
            (
                -- Verifica se algum targetNode (superfície ou linha de distribuição) está na seleção
                local hasSelectedTarget = false
                if isProperty s #targetNodes and s.targetNodes != undefined then
                (
                    for t in s.targetNodes where (findItem selNodes t > 0) do hasSelectedTarget = true
                )
                else if isProperty s #surfaces and s.surfaces != undefined then
                (
                    for t in s.surfaces where (findItem selNodes t > 0) do hasSelectedTarget = true
                )
                else if isProperty s #distributionObjects and s.distributionObjects != undefined then
                (
                    for t in s.distributionObjects where (findItem selNodes t > 0) do hasSelectedTarget = true
                )

                -- Verifica se algum modelo de fonte está na seleção
                if isProperty s #modelNodes and s.modelNodes != undefined then
                (
                    for m in s.modelNodes where (findItem selNodes m > 0) do hasSelectedTarget = true
                )

                if hasSelectedTarget do appendIfUnique scattersToProcess s
            )
        )
        scattersToProcess
    )

    -- Executa a conversão nativa de Chaos Scatter / Corona Scatter para malha real
    fn BakeScatterObjects scatterList =
    (
        local generatedNodes = #()
        local tVal = try (currentTime as integer) catch (0)
        for s in scatterList where isValidNode s do
        (
            try
            (
                local beforeList = objects as array
                -- Chaos Scatter C++ FPInterface requer TimeValue em ticks (integer)
                local res = s.convertInstancesToGeometry tVal
                local afterList = objects as array
                
                for o in afterList where (findItem beforeList o == 0) do
                (
                    o.renderable = true
                    o.isHidden = false
                    try (unhide o) catch ()
                    append generatedNodes o
                )
            )
            catch
            (
                format "[Mirai360 Scatter Warning] Falha ao converter scatter %: %\n" s.name (getCurrentException())
            )
        )
        generatedNodes
    )

    -- Detecção Inteligente de Materiais Metálicos (Corona, V-Ray e Nomenclatura)
    fn DetectMetalMaterial origMat =
    (
        if origMat == undefined then return false
        local mName = toLower origMat.name
        
        local metalKeywords = #("metal", "cromo", "chrome", "inox", "aluminio", "aluminum", \
                                "aço", "aco", "steel", "gold", "ouro", "prata", "silver", \
                                "bronze", "latao", "latão", "brass", "ferro", "iron", "espelho", "mirror")
        for kw in metalKeywords do
        (
            if matchPattern mName pattern:("*" + kw + "*") then return true
        )
        
        if isProperty origMat #metalnessMode and origMat.metalnessMode == 1 then return true
        if isProperty origMat #baseIor and origMat.baseIor >= 3.0 then return true
        if isProperty origMat #fresnelIor and origMat.fresnelIor >= 3.0 then return true
        if isProperty origMat #fresnel and origMat.fresnel == false then return true
        if isProperty origMat #reflection_metalness and origMat.reflection_metalness > 0.3 then return true
        if isProperty origMat #fresnel_ior and origMat.fresnel_ior >= 3.0 then return true
        return false
    )

    -- Conversão recursiva de Materiais Corona/V-Ray para glTFMaterial
    fn ConvertMaterialToGLTF origMat targetFolder engine:"Corona" =
    (
        if origMat == undefined then return undefined

        -- 0. Verificar Cache de Materiais
        local cachedIdx = findItem matCacheOrig origMat
        if cachedIdx > 0 then return matCacheMap[cachedIdx]

        local newMat = undefined

        -- 1. TRATAMENTO MULTI/SUB-OBJECT (ROBUSTO COM PRESERVAÇÃO DE IDS E SLOTS VAZIOS)
        if classOf origMat == Multimaterial then
        (
            newMat = Multimaterial numsubs:origMat.numsubs name:(origMat.name + "_glTF")
            append matCacheOrig origMat
            append matCacheMap newMat

            for i = 1 to origMat.numsubs do
            (
                newMat.materialIDList[i] = origMat.materialIDList[i]
                newMat.names[i] = origMat.names[i]
                if origMat.materialList[i] != undefined then
                (
                    newMat.materialList[i] = ConvertMaterialToGLTF origMat.materialList[i] targetFolder engine:engine
                )
                else
                (
                    local emptySub = glTFMaterial name:("Empty_Sub_" + (i as string))
                    emptySub.baseColor = color 180 180 180
                    newMat.materialList[i] = emptySub
                )
            )
            return newMat
        )

        -- 2. TRATAMENTO DE CORONALAYEREDMTL / COMPOSITE MATERIAL
        if (isKindOf origMat Material and (matchPattern (classOf origMat as string) pattern:"*Layered*" or matchPattern (classOf origMat as string) pattern:"*Composite*")) then
        (
            local chosenSubMat = undefined
            if isProperty origMat #baseMtl and origMat.baseMtl != undefined then
                chosenSubMat = origMat.baseMtl
            else if isProperty origMat #materialList and origMat.materialList.count > 0 then
                chosenSubMat = origMat.materialList[1]
            
            if chosenSubMat != undefined then
            (
                return ConvertMaterialToGLTF chosenSubMat targetFolder engine:engine
            )
        )

        -- 3. TRATAMENTO DE LIGHT MATERIAL (CoronaLightMtl / VRayLightMtl) - CALIBRADO PARA LIGHTBOXES E TOTENS
        if classOf origMat == CoronaLightMtl or classOf origMat == VRayLightMtl or matchPattern (classOf origMat as string) pattern:"*LightMtl*" then
        (
            newMat = glTFMaterial name:(origMat.name + "_glTF")
            append matCacheOrig origMat
            append matCacheMap newMat

            local emitColor = color 255 255 255
            local emitMap = undefined
            local foundTex = undefined

            if isProperty origMat #texmap and origMat.texmap != undefined do foundTex = origMat.texmap
            if isProperty origMat #color and origMat.color != undefined and origMat.color != (color 0 0 0) do emitColor = origMat.color

            if foundTex != undefined then
            (
                emitMap = AutoBakeTexmap foundTex targetFolder baseName:(origMat.name + "_emit")
            )

            if emitMap != undefined then
            (
                -- Imagem nítida no BaseColor
                newMat.baseColorMap = emitMap
                newMat.baseColor = color 255 255 255
                -- Emissão calibrada para backlight de lightbox (evita estouro para branco sólido com Bloom)
                newMat.emissionMap = emitMap
                local intensityFactor = 0.35
                newMat.emissionColor = (color (int(emitColor.r * intensityFactor)) (int(emitColor.g * intensityFactor)) (int(emitColor.b * intensityFactor)))
            )
            else
            (
                newMat.baseColor = emitColor
                newMat.emissionColor = emitColor
            )
            newMat.roughness = 0.2
            newMat.metalness = 0.0
            return newMat
        )

        -- 4. TRATAMENTO DE MATERIAIS STANDARD / CORONA / V-RAY
        newMat = glTFMaterial name:(origMat.name + "_glTF")
        append matCacheOrig origMat
        append matCacheMap newMat

        local diffNode = undefined, diffCol = color 180 180 180
        local roughNode = undefined, roughVal = 0.5, useRoughness = true
        local metalNode = undefined, metalVal = 0.0
        local normalNode = undefined, bumpNode = undefined
        local alphaNode = undefined
        local refrVal = 0.0, refrRough = 0.0, iorVal = 1.52
        local selfIllumLevelVal = 0.0, selfIllumTex = undefined, selfIllumCol = color 255 255 255

        if engine == "Corona" then
        (
            -- Difusa
            if isProperty origMat #baseTexmap and origMat.baseTexmap != undefined then diffNode = origMat.baseTexmap
            else if isProperty origMat #texmapDiffuse and origMat.texmapDiffuse != undefined then diffNode = origMat.texmapDiffuse

            if isProperty origMat #baseColor then diffCol = origMat.baseColor
            else if isProperty origMat #colorDiffuse then diffCol = origMat.colorDiffuse

            -- Rugosidade / Glossiness
            if isProperty origMat #baseRoughnessTexmap and origMat.baseRoughnessTexmap != undefined then roughNode = origMat.baseRoughnessTexmap
            else if isProperty origMat #texmapReflectGlossiness and origMat.texmapReflectGlossiness != undefined then roughNode = origMat.texmapReflectGlossiness

            if isProperty origMat #baseRoughness then roughVal = origMat.baseRoughness
            else if isProperty origMat #reflectGlossiness then
            (
                roughVal = InvertValue origMat.reflectGlossiness
                useRoughness = false
            )

            -- Metalness
            if isProperty origMat #metalnessMode do
            (
                if origMat.metalnessMode == 1 do metalVal = 1.0
                if isProperty origMat #metalnessTexmap and origMat.metalnessTexmap != undefined do metalNode = origMat.metalnessTexmap
            )

            -- Normal / Bump
            if isProperty origMat #baseBumpTexmap and origMat.baseBumpTexmap != undefined do bumpNode = origMat.baseBumpTexmap

            -- Opacity (CoronaPhysicalMtl ou CoronaLegacyMtl)
            if isProperty origMat #opacityTexmap and origMat.opacityTexmap != undefined then
            (
                if not (isProperty origMat #opacityTexmapOn) or origMat.opacityTexmapOn do alphaNode = origMat.opacityTexmap
            )
            else if isProperty origMat #texmapOpacity and origMat.texmapOpacity != undefined then
            (
                if not (isProperty origMat #texmapOpacityOn) or origMat.texmapOpacityOn do alphaNode = origMat.texmapOpacity
            )

            -- Self-Illumination (Light Boxes / Painéis fotográficos iluminados em CoronaPhysical)
            if isProperty origMat #selfIllumLevel and origMat.selfIllumLevel != undefined do selfIllumLevelVal = origMat.selfIllumLevel
            if isProperty origMat #selfIllumTexmap and origMat.selfIllumTexmap != undefined do selfIllumTex = origMat.selfIllumTexmap
            if isProperty origMat #selfIllumColor and origMat.selfIllumColor != undefined do selfIllumCol = origMat.selfIllumColor
            if isProperty origMat #texmapSelfIllum and origMat.texmapSelfIllum != undefined do selfIllumTex = origMat.texmapSelfIllum

            -- Vidro Corona
            if isProperty origMat #refractionAmount then refrVal = origMat.refractionAmount
            else if isProperty origMat #refractLevel then refrVal = origMat.refractLevel
            if isProperty origMat #baseIor then iorVal = origMat.baseIor
            else if isProperty origMat #refractIor then iorVal = origMat.refractIor
        )
        else -- V-Ray
        (
            if isProperty origMat #texmap_diffuse and origMat.texmap_diffuse != undefined do diffNode = origMat.texmap_diffuse
            if isProperty origMat #diffuse do diffCol = origMat.diffuse

            if isProperty origMat #texmap_reflectionGlossiness and origMat.texmap_reflectionGlossiness != undefined do roughNode = origMat.texmap_reflectionGlossiness
            if isProperty origMat #reflection_glossiness do
            (
                roughVal = InvertValue origMat.reflection_glossiness
                useRoughness = false
            )
            if isProperty origMat #brdf_useRoughness and origMat.brdf_useRoughness == 1 do useRoughness = true

            if isProperty origMat #texmap_metalness and origMat.texmap_metalness != undefined do metalNode = origMat.texmap_metalness
            if isProperty origMat #reflection_metalness do metalVal = origMat.reflection_metalness

            if isProperty origMat #texmap_bump and origMat.texmap_bump != undefined do bumpNode = origMat.texmap_bump
            
            -- Opacity VRay
            if isProperty origMat #texmap_opacity and origMat.texmap_opacity != undefined then
            (
                if not (isProperty origMat #texmap_opacity_on) or origMat.texmap_opacity_on do alphaNode = origMat.texmap_opacity
            )

            -- Self-Illum VRay
            if isProperty origMat #texmap_self_illumination and origMat.texmap_self_illumination != undefined do selfIllumTex = origMat.texmap_self_illumination
            if isProperty origMat #selfIllumination_multiplier do selfIllumLevelVal = origMat.selfIllumination_multiplier

            -- Vidro V-Ray
            if isProperty origMat #refraction do refrVal = (origMat.refraction.v / 255.0)
            if isProperty origMat #refraction_ior do iorVal = origMat.refraction_ior
        )

        -- Verificação genérica adicional de Opacity
        if alphaNode == undefined then
        (
            if isProperty origMat #opacityMap and origMat.opacityMap != undefined then alphaNode = origMat.opacityMap
            else if isProperty origMat #cutout_map and origMat.cutout_map != undefined then alphaNode = origMat.cutout_map
        )

        -- Detecção de Normal Map
        if bumpNode != undefined then
        (
            if classOf bumpNode == CoronaNormal then normalNode = bumpNode.normalMap
            else if isProperty bumpNode #normal_map then normalNode = bumpNode.normal_map
            else normalNode = bumpNode
        )

        -- DETECÇÃO E CALIBRAÇÃO INTELIGENTE DE METAIS PBR REALÍSTICOS
        local isMetal = DetectMetalMaterial origMat
        local mName = toLower origMat.name

        if isMetal then
        (
            metalVal = 1.0

            if diffCol.v < 50 and diffNode == undefined then
            (
                local reflCol = undefined
                if isProperty origMat #colorReflect and origMat.colorReflect.v > 50 then reflCol = origMat.colorReflect
                else if isProperty origMat #reflection and origMat.reflection.v > 50 then reflCol = origMat.reflection

                if reflCol != undefined then
                (
                    diffCol = reflCol
                )
                else
                (
                    if matchPattern mName pattern:"*ouro*" or matchPattern mName pattern:"*gold*" then
                        diffCol = color 255 215 100
                    else if matchPattern mName pattern:"*cobre*" or matchPattern mName pattern:"*copper*" then
                        diffCol = color 250 160 130
                    else if matchPattern mName pattern:"*latao*" or matchPattern mName pattern:"*latão*" or matchPattern mName pattern:"*brass*" then
                        diffCol = color 240 210 120
                    else if matchPattern mName pattern:"*bronze*" then
                        diffCol = color 205 127 50
                    else
                        diffCol = color 245 245 248 -- Cromo / Inox / Prata / Aço (refletância ~96%)
                )
            )

            if roughNode == undefined then
            (
                if matchPattern mName pattern:"*cromo*" or matchPattern mName pattern:"*chrome*" or matchPattern mName pattern:"*espelho*" or matchPattern mName pattern:"*mirror*" then
                    roughVal = 0.05
                else if matchPattern mName pattern:"*inox*" or matchPattern mName pattern:"*escovado*" or matchPattern mName pattern:"*brushed*" then
                    roughVal = 0.20
                else if matchPattern mName pattern:"*aluminio*" or matchPattern mName pattern:"*aluminum*" then
                    roughVal = 0.26
                else if matchPattern mName pattern:"*ferro*" or matchPattern mName pattern:"*iron*" then
                    roughVal = 0.42
                else
                (
                    if roughVal > 0.35 do roughVal = 0.16
                    if roughVal < 0.04 do roughVal = 0.05
                )
            )
        )

        -- Atribuir Diffuse / BaseColor
        local bakedDiff = AutoBakeTexmap diffNode targetFolder baseName:(origMat.name + "_diff")
        if bakedDiff != undefined then
        (
            newMat.baseColorMap = bakedDiff
            newMat.baseColor = color 255 255 255
        )
        else
        (
            newMat.baseColor = diffCol
        )

        -- Atribuir Emissão / Self-Illumination APENAS quando o material realmente for painel iluminado / TV / Lightbox
        -- (Impede que materiais comuns de pessoas 3d66, roupas ou plantas recebam auto-iluminação falsa)
        local isExplicitSelfIllumName = (matchPattern mName pattern:"*light*" or matchPattern mName pattern:"*luz*" or matchPattern mName pattern:"*led*" or matchPattern mName pattern:"*tv*" or matchPattern mName pattern:"*painel*" or matchPattern mName pattern:"*totem*" or matchPattern mName pattern:"*neon*" or matchPattern mName pattern:"*emit*")
        local isPersonOrFabric = (matchPattern mName pattern:"*w1*" or matchPattern mName pattern:"*w2*" or matchPattern mName pattern:"*w3*" or matchPattern mName pattern:"*m1*" or matchPattern mName pattern:"*m2*" or matchPattern mName pattern:"*fiona*" or matchPattern mName pattern:"*janna*" or matchPattern mName pattern:"*posed*" or matchPattern mName pattern:"*fabric*" or matchPattern mName pattern:"*leather*" or matchPattern mName pattern:"*bagun*" or matchPattern mName pattern:"*plant*" or matchPattern mName pattern:"*soil*" or matchPattern mName pattern:"*raphis*")
        if chk_light_mtl.checked and (not isPersonOrFabric) and (selfIllumLevelVal > 0.15 or (selfIllumLevelVal > 0.05 and isExplicitSelfIllumName)) then
        (
            local bakedEmit = undefined
            if selfIllumTex != undefined then
                bakedEmit = AutoBakeTexmap selfIllumTex targetFolder baseName:(origMat.name + "_emit")
            else if bakedDiff != undefined then
                bakedEmit = bakedDiff

            if bakedEmit != undefined then
            (
                newMat.emissionMap = bakedEmit
                newMat.emissionColor = color 89 89 89 -- Emissão calibrada (0.349020)
            )
            else
            (
                newMat.emissionColor = selfIllumCol
            )
        )

        -- Atribuir Roughness
        local bakedRough = AutoBakeTexmap roughNode targetFolder baseName:(origMat.name + "_rough")
        if bakedRough != undefined then newMat.roughnessMap = bakedRough
        else newMat.roughness = roughVal

        -- Atribuir Metalness
        local bakedMetal = AutoBakeTexmap metalNode targetFolder baseName:(origMat.name + "_metal")
        if bakedMetal != undefined then newMat.metalnessMap = bakedMetal
        else newMat.metalness = metalVal

        -- Atribuir Normal
        local bakedNormal = AutoBakeTexmap normalNode targetFolder baseName:(origMat.name + "_norm")
        if bakedNormal != undefined do newMat.normalMap = bakedNormal

        -- ATRIBUIR OPACITY E ALPHA MODE CORRETO (1=Opaque, 2=Mask, 3=Blend)
        if alphaNode != undefined then
        (
            local bakedAlpha = AutoBakeTexmap alphaNode targetFolder baseName:(origMat.name + "_alpha")
            if bakedAlpha != undefined do
            (
                newMat.AlphaMap = bakedAlpha

                local isPlant = matchPattern mName pattern:"*plant*" or \
                                matchPattern mName pattern:"*folha*" or \
                                matchPattern mName pattern:"*leaf*" or \
                                matchPattern mName pattern:"*vegeta*" or \
                                matchPattern mName pattern:"*grama*"

                if isPlant then
                (
                    newMat.alphaMode = 2 -- Mask (Cutout)
                    newMat.alphaCutoff = 0.5
                )
                else
                (
                    newMat.alphaMode = 2
                    newMat.alphaCutoff = 0.1
                )
            )
        )

        -- ATRIBUIR VIDRO FÍSICO (TRANSMISSION)
        local isGlassName = matchPattern mName pattern:"*vidro*" or matchPattern mName pattern:"*glass*" or matchPattern mName pattern:"*cristal*"
        local isDecalSticker = (alphaNode != undefined and refrVal <= 0.05)

        if chk_glass.checked and not isDecalSticker and (refrVal > 0.05 or isGlassName) then
        (
            newMat.enableTransmission = on
            newMat.transmission = if refrVal > 0.05 then refrVal else 0.95
            newMat.roughness = if useRoughness then roughVal else 0.04
            newMat.enableIOR = on
            newMat.ior = iorVal
            newMat.metalness = 0.0

            if alphaNode == undefined then
            (
                newMat.alphaMode = 1
            )
            else
            (
                newMat.alphaMode = 3
            )
        )

        return newMat
    )

    -- Coletar todas as câmeras e luzes selecionadas e gerar JSON de metadados
    fn ExportMetadataJson jsonPath selNodes =
    (
        local metadataStream = createFile jsonPath
        if metadataStream == undefined then return false

        format "{\n" to:metadataStream
        format "  \"project\": \"Mirai360 Web Export\",\n" to:metadataStream
        format "  \"timestamp\": \"%\",\n" (localTime) to:metadataStream
        
        -- Luzes
        format "  \"lights\": [\n" to:metadataStream
        local foundLights = for o in selNodes where (superClassOf o == light) collect o
        for i = 1 to foundLights.count do
        (
            local l = foundLights[i]
            local lType = "spot"
            local lInt = 1.0
            local lCol = [255, 255, 255]
            local coneAngle = 45.0

            local lShape = "disc"
            local lWidth = 4.0
            local lHeight = 4.0

            if classOf l == CoronaLight then
            (
                lInt = l.intensity
                -- Detecta formato real da CoronaLight no 3ds Max:
                -- 0 = Sphere, 1 = Rectangle, 2 = Disk, 3 = Cylinder (Tubo)
                if isProperty l #shape do
                (
                    case l.shape of
                    (
                        0: lShape = "sphere"
                        1: lShape = "rectangle"
                        2: lShape = "disc"
                        3: lShape = "cylinder"
                        default: lShape = "disc"
                    )
                )
                if isProperty l #width and l.width != undefined do lWidth = l.width
                if isProperty l #height and l.height != undefined do lHeight = l.height

                -- Detecta temperatura Kelvin ou RGB direto
                local useKelvin = (isProperty l #colorType and l.colorType == 1) or (isProperty l #mode and l.mode == 1) or (isProperty l #colorMode and l.colorMode == 1)
                if useKelvin and (isProperty l #blackbodyTemp) then
                (
                    lCol = KelvinToRGB l.blackbodyTemp
                )
                else if useKelvin and (isProperty l #temperature) then
                (
                    lCol = KelvinToRGB l.temperature
                )
                else if isProperty l #color and l.color != undefined then
                (
                    lCol = [l.color.r as integer, l.color.g as integer, l.color.b as integer]
                )
                
                -- Aplica cor de filtro (tint/filter) se houver
                if isProperty l #filterColor and l.filterColor != undefined and l.filterColor != (color 255 255 255) then
                (
                    lCol[1] = int (lCol[1] * (l.filterColor.r / 255.0))
                    lCol[2] = int (lCol[2] * (l.filterColor.g / 255.0))
                    lCol[3] = int (lCol[3] * (l.filterColor.b / 255.0))
                )

                if isProperty l #directionality do coneAngle = (1.0 - l.directionality) * 90.0
            )
            else if matchPattern (classOf l as string) pattern:"*VRayLight*" then
            (
                if isProperty l #multiplier do lInt = l.multiplier
                -- VRayLight type: 0 = Plane (Rectangle), 1 = Dome, 2 = Sphere, 4 = Disc
                if isProperty l #type do
                (
                    case l.type of
                    (
                        0: lShape = "rectangle"
                        2: lShape = "sphere"
                        4: lShape = "disc"
                        default: lShape = "rectangle"
                    )
                )
                if isProperty l #size0 and l.size0 != undefined do lWidth = l.size0 * 2.0
                if isProperty l #size1 and l.size1 != undefined do lHeight = l.size1 * 2.0

                local useKelvin = (isProperty l #color_mode and l.color_mode == 1)
                if useKelvin and (isProperty l #temperature) then
                (
                    lCol = KelvinToRGB l.temperature
                )
                else if isProperty l #color and l.color != undefined then
                (
                    lCol = [l.color.r as integer, l.color.g as integer, l.color.b as integer]
                )
            )
            else if isProperty l #multiplier then
            (
                lInt = l.multiplier
                if isProperty l #color and l.color != undefined do lCol = [l.color.r as integer, l.color.g as integer, l.color.b as integer]
            )

            local p = l.transform.pos
            local dir = -l.transform.row3 -- Direção frontal da luz no Max
            local r1 = l.transform.row1   -- Eixo X local (Width)
            local r2 = l.transform.row2   -- Eixo Y local (Height)

            format "    {\n" to:metadataStream
            format "      \"name\": \"%\",\n" l.name to:metadataStream
            format "      \"type\": \"%\",\n" lType to:metadataStream
            format "      \"shape\": \"%\",\n" lShape to:metadataStream
            format "      \"width\": %,\n" lWidth to:metadataStream
            format "      \"height\": %,\n" lHeight to:metadataStream
            format "      \"position\": [%, %, %],\n" p.x p.y p.z to:metadataStream
            format "      \"direction\": [%, %, %],\n" dir.x dir.y dir.z to:metadataStream
            format "      \"axisX\": [%, %, %],\n" r1.x r1.y r1.z to:metadataStream
            format "      \"axisY\": [%, %, %],\n" r2.x r2.y r2.z to:metadataStream
            format "      \"color\": [%, %, %],\n" lCol[1] lCol[2] lCol[3] to:metadataStream
            format "      \"intensity\": %,\n" lInt to:metadataStream
            format "      \"coneAngle\": %\n" coneAngle to:metadataStream
            format "    }%\n" (if i < foundLights.count then "," else "") to:metadataStream
        )
        format "  ],\n" to:metadataStream

        -- Câmeras
        format "  \"cameras\": [\n" to:metadataStream
        local foundCams = for o in selNodes where (superClassOf o == camera and classOf o != Targetobject) collect o
        for i = 1 to foundCams.count do
        (
            local c = foundCams[i]
            local fovVal = try(c.fov)catch(45.0)
            local pos = c.transform.pos
            local targetPos = if c.target != undefined then c.target.transform.pos else (pos + c.transform.row3 * 100.0)

            format "    {\n" to:metadataStream
            format "      \"name\": \"Camera %\",\n" i to:metadataStream
            format "      \"originalName\": \"%\",\n" c.name to:metadataStream
            format "      \"fov\": %,\n" fovVal to:metadataStream
            format "      \"position\": [%, %, %],\n" pos.x pos.y pos.z to:metadataStream
            format "      \"target\": [%, %, %]\n" targetPos.x targetPos.y targetPos.z to:metadataStream
            format "    }%\n" (if i < foundCams.count then "," else "") to:metadataStream
        )
        format "  ]\n" to:metadataStream
        format "}\n" to:metadataStream

        close metadataStream
        return true
    )

    ------------------------------------------------------------------------
    -- EVENTOS DA INTERFACE (UI)
    ------------------------------------------------------------------------

    on ddl_presets selected idx do
    (
        case idx of
        (
            1: spn_vertex_percent.value = 15.0  -- Pessoas / Vegetação Alta
            2: spn_vertex_percent.value = 35.0  -- Mobiliário / Decoração
            3: spn_vertex_percent.value = 50.0  -- Geral Equilibrado
        )
    )

    on btn_browse pressed do
    (
        local defaultName = if maxFileName != "" then (getFilenameFile maxFileName) else "Mirai360_Stand"
        local filePath = getSaveFileName caption:"Salvar Modelo Web GLB" filename:(defaultName + ".glb") types:"GLB Binary (*.glb)|*.glb"
        if filePath != undefined do edt_export_path.text = filePath
    )

    on btn_export pressed do
    (
        local sel = getCurrentSelection()
        if sel.count == 0 then
        (
            messageBox "Por favor, selecione ao menos um objeto na cena do 3ds Max para exportar." title:"Mirai360 - Selecao Vazia"
            return false
        )

        local exportFilePath = edt_export_path.text
        if exportFilePath == "" then
        (
            messageBox "Defina o caminho de destino do arquivo .glb." title:"Mirai360 - Destino Indefinido"
            return false
        )

        local exportDir = getFilenamePath exportFilePath
        if not (doesFileExist exportDir) do makeDir exportDir

        local fileBaseName = getFilenameFile exportFilePath
        local metadataFilePath = exportDir + "\\" + fileBaseName + "_metadata.json"
        local engine = if ddl_engine.selection == 1 then "Corona" else "VRay"

        -- Limpar caches
        matCacheOrig = #()
        matCacheMap = #()
        texCacheMap = #()
        texCacheResult = #()
        bakedTempFiles = #()

        LogStatus "Iniciando processamento e conversao..." val:5

        disableSceneRedraw()
        local clonedExportNodes = #()
        local temporaryScatterNodes = #()

        try
        (
            -- 1. CONVERSÃO DE CHAOS SCATTER / CORONA SCATTER (PROXYS DE PRATELEIRAS, SAPATOS, PLANTAS)
            if chk_convert_scatter.checked do
            (
                local relevantScatters = GetRelevantScatters sel includeAll:chk_all_scatters.checked
                if relevantScatters.count > 0 then
                (
                    LogStatus ("Bake de " + (relevantScatters.count as string) + " objetos Scatter...") val:10
                    temporaryScatterNodes = BakeScatterObjects relevantScatters
                    format "[Mirai360 Scatter] % instancias geradas com sucesso.\n" temporaryScatterNodes.count
                )
            )

            -- 2. CLONAR OBJETOS SELECIONADOS (Trabalha 100% em cópias)
            maxOps.CloneNodes sel cloneType:#copy newNodes:&clonedExportNodes
            
            -- Adiciona os objetos gerados pelo scatter à lista de processamento
            for sNode in temporaryScatterNodes where isValidNode sNode do
            (
                append clonedExportNodes sNode
            )
            
            LogStatus "Tornando instancias unicas..." val:20
            -- 3. DESFAZER TODAS AS INSTÂNCIAS (MAKE UNIQUE) NOS CLONES
            -- Garante que cada nó clonado tenha malha e material 100% independentes
            for o in clonedExportNodes where (isValidNode o and not isGroupHead o) do
            (
                try (InstanceMgr.MakeObjectsUnique o #individual) catch ()
            )

            LogStatus "Desagrupando hierarquias..." val:30
            -- 4. DISSOLVER TODOS OS GRUPOS E SUBGRUPOS RECURSIVAMENTE
            local explodedNodes = #()
            local queue = for o in clonedExportNodes where isValidNode o collect o
            while queue.count > 0 do
            (
                local cur = queue[queue.count]
                deleteItem queue queue.count
                if isValidNode cur then
                (
                    if isGroupHead cur then
                    (
                        local childrenList = for c in cur.children collect c
                        try (ungroup cur) catch ()
                        for c in childrenList where isValidNode c do append queue c
                    )
                    else
                    (
                        append explodedNodes cur
                    )
                )
            )
            explodedNodes = makeUniqueArray explodedNodes

            -- 5. CONVERSÃO DE PROXIES (CoronaProxy e VRayProxy) + GERAÇÃO DE MALHA FÍSICA EXATA PARA LUZES (Disc, Rectangle, Sphere, Tube)
            if chk_convert_proxies.checked do
            (
                LogStatus "Convertendo Proxies e Geometrias de Luz..." val:45
                local convertedList = #()

                for o in explodedNodes where isValidNode o do
                (
                    local isProxy = (classOf o == CProxy or matchPattern (classOf o as string) pattern:"*VRayProxy*")
                    local isSceneLight = (superClassOf o == light or classOf o == CoronaLight or matchPattern (classOf o as string) pattern:"*VRayLight*")

                    if isProxy then
                    (
                        try
                        (
                            local proxyTM = o.transform
                            local originalMat = o.mat

                            local rawMesh = snapshotAsMesh o
                            if rawMesh != undefined then
                            (
                                local invTM = inverse proxyTM
                                for v = 1 to rawMesh.numverts do
                                (
                                    setVert rawMesh v ((getVert rawMesh v) * invTM)
                                )

                                local newMeshNode = Editable_Mesh name:(o.name + "_Mesh")
                                newMeshNode.mesh = rawMesh
                                newMeshNode.transform = proxyTM
                                newMeshNode.mat = originalMat
                                newMeshNode.renderable = true
                                newMeshNode.isHidden = false

                                delete rawMesh
                                delete o
                                append convertedList newMeshNode
                            )
                            else
                            (
                                append convertedList o
                            )
                        )
                        catch
                        (
                            format "[Mirai360 Proxy Warning] Falha ao converter proxy %: %\n" o.name (getCurrentException())
                            append convertedList o
                        )
                    )
                    else if isSceneLight then
                    (
                        -- Converte CoronaLight / VRayLight em geometria física real (Rectangle, Disc, Sphere ou Cylinder/Tubo)
                        -- exatamente do mesmo tamanho e orientação que está no 3ds Max!
                        try
                        (
                            local lTM = o.transform
                            local lName = o.name
                            local lShapeCode = if isProperty o #shape then o.shape else 2
                            local lW = if isProperty o #width and o.width != undefined then o.width else 4.0
                            local lH = if isProperty o #height and o.height != undefined then o.height else 4.0
                            local lCol = if isProperty o #color and o.color != undefined then o.color else (color 255 255 255)

                            local physLamp = undefined
                            if lShapeCode == 1 then
                            (
                                -- 1 = Rectangle (Luminária linear / fita / calha retangular) com largura lW e comprimento lH
                                physLamp = Plane length:lH width:lW lengthsegs:1 widthsegs:1
                            )
                            else if lShapeCode == 2 then
                            (
                                -- 2 = Disc (Spot circular) onde width é o RAIO no CoronaLight
                                physLamp = Cylinder radius:lW height:0.08 heightsegs:1 capsegs:1 sides:24
                            )
                            else if lShapeCode == 3 then
                            (
                                -- 3 = Cylinder / Tubo
                                physLamp = Cylinder radius:lW height:lH heightsegs:1 capsegs:1 sides:18
                            )
                            else
                            (
                                -- 0 = Sphere
                                physLamp = GeoSphere radius:lW segs:2
                            )

                            physLamp.transform = lTM
                            physLamp.name = lName
                            physLamp.renderable = true
                            physLamp.isHidden = false

                            local lampGltfMat = glTFMaterial name:(lName + "_LampMat_glTF")
                            lampGltfMat.baseColor = lCol
                            lampGltfMat.emissionColor = lCol
                            lampGltfMat.roughness = 0.1
                            lampGltfMat.metalness = 0.0
                            lampGltfMat.doubleSided = on
                            physLamp.mat = lampGltfMat

                            convertToMesh physLamp
                            delete o
                            append convertedList physLamp
                        )
                        catch
                        (
                            append convertedList o
                        )
                    )
                    else
                    (
                        -- Se for tela de TV (TVCORONA / TV IMAGEM), deslocar 0.18 polegadas (~4.5mm) para frente na normal
                        -- para que a moldura preta (TVCORONA_003) nunca tampe a tela iluminada!
                        if (matchPattern (toLower o.name) pattern:"*tvcorona*" and o.mat != undefined and matchPattern (toLower o.mat.name) pattern:"*imagem*") do
                        (
                            try
                            (
                                convertToMesh o
                                for v = 1 to o.numverts do
                                (
                                    local pt = getVert o v
                                    setVert o v [pt.x + 0.25, pt.y, pt.z]
                                )
                                update o
                            ) catch ()
                        )
                        append convertedList o
                    )
                )
                explodedNodes = convertedList
            )

            -- 6. REDUÇÃO INTELIGENTE DE POLÍGONOS (ProOptimizer)
            if chk_optimize.checked do
            (
                LogStatus "Executando reducao de poligonos (ProOptimizer)..." val:60
                setCommandPanelTaskMode #modify
                local threshold = spn_face_threshold.value
                local vPercent = spn_vertex_percent.value
                local keepUV = chk_keep_uv.checked

                for o in explodedNodes where (isValidNode o and superClassOf o == GeometryClass) do
                (
                    local fCount = try(o.numfaces)catch(0)
                    if fCount > threshold then
                    (
                        try
                        (
                            select o
                            local pOpt = ProOptimizer()
                            addModifier o pOpt
                            pOpt.KeepUV = keepUV
                            pOpt.LockMat = keepUV
                            pOpt.Calculate = true
                            pOpt.VertexPercent = vPercent
                            maxOps.CollapseNode o true
                        )
                        catch (format "[Mirai360 ProOpt Warning]: %\n" (getCurrentException()))
                    )
                )
            )

            -- 7. CONVERSÃO DE MATERIAIS PARA glTFMaterial
            LogStatus "Convertendo materiais e texturas..." val:75
            for o in explodedNodes where (isValidNode o and o.mat != undefined) do
            (
                o.mat = ConvertMaterialToGLTF o.mat exportDir engine:engine
            )

            -- 8. EXPORTAÇÃO DE METADADOS (Luzes e Câmeras)
            if chk_export_lights_cams.checked do
            (
                LogStatus "Gravando metadados de luzes com cores nativas (.json)..." val:85
                ExportMetadataJson metadataFilePath sel
            )

            -- 9. FILTRO DE OBJETOS NÃO-RENDERIZÁVEIS (renderable = false)
            -- Remove linhas/splines e planos usados apenas como guias de scatter
            local validExportList = #()
            for o in explodedNodes where isValidNode o do
            (
                if not chk_skip_non_renderable.checked or o.renderable == true then
                (
                    append validExportList o
                )
            )

            -- 10. EXPORTAR ARQUIVO GLB
            LogStatus "Gravando arquivo binario GLB..." val:95
            select validExportList
            
            local exportSuccess = exportFile exportFilePath #noPrompt selectedOnly:true using:GLTF_Export
            
            if doesFileExist (exportFilePath + ".log") do deleteFile (exportFilePath + ".log")

            -- 11. LIMPEZA TOTAL DE OBJETOS TEMPORÁRIOS
            LogStatus "Limpando geometrias temporarias..." val:98
            for o in explodedNodes where isValidNode o do delete o
            for o in temporaryScatterNodes where isValidNode o do delete o

            enableSceneRedraw()
            completeRedraw()

            -- Restaurar seleção original do usuário
            select sel

            if exportSuccess and doesFileExist exportFilePath then
            (
                LogStatus "Exportacao concluida com sucesso!" val:100
                messageBox ("Modelo GLB e Metadados exportados com sucesso!\n\nArquivo:\n" + exportFilePath) title:"Mirai360 - Sucesso"
            )
            else
            (
                LogStatus "Erro ao gravar o arquivo GLB." val:0
                messageBox ("Falha ao exportar o arquivo GLB.\nVerifique se os objetos selecionados contem malhas validas.") title:"Mirai360 - Atencao"
            )
        )
        catch
        (
            enableSceneRedraw()
            completeRedraw()
            for o in clonedExportNodes where isValidNode o do delete o
            for o in temporaryScatterNodes where isValidNode o do delete o
            select sel
            local err = getCurrentException()
            format "[Mirai360 Erro]: %\n" err
            LogStatus ("Erro na exportacao: " + err) val:0
            messageBox ("Ocorreu um erro durante a exportacao:\n\n" + err) title:"Mirai360 - Erro"
        )
    )

    on roll_mirai360_exporter open do
    (
        local defaultName = if maxFileName != "" then (getFilenameFile maxFileName) else "Mirai360_Stand"
        local initialFolder = @"C:\Users\PROJETO1\Desktop\FERRAMENTAS\Mirai360\Mirai_360\Modelo3d"
        if not doesFileExist initialFolder do initialFolder = (getDir #export)
        edt_export_path.text = initialFolder + "\\" + defaultName + ".glb"
    )
)

createDialog roll_mirai360_exporter
