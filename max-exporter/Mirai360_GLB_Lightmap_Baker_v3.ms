/*
================================================================================
MIRAI360 - GLB LIGHTMAP BAKER & EXPORTER (v3.0.0 — ESTILO SHAPESPARK)
Pipeline fotorrealista para 3ds Max 2023–2026 (Corona Render & V-Ray) -> Mirai360 Viewer

O QUE ESTE SCRIPT FAZ:
1. Clona os objetos selecionados (fluxo 100% não-destrutivo; nunca altera nem salva o .max).
2. Gera automaticamente UV Channel 2 (Unwrap_UVW Flatten) sem sobreposição para Lightmap.
3. Assa a iluminação global (GI + sombras suaves + AO) do Corona ou V-Ray via Render to Texture:
   - Corona: tenta Corona_RawTotalLighting / Corona_Lighting / LightingMap
   - V-Ray:  tenta VRayRawTotalLightingMap / VRayTotalLightingMap / LightingMap
   - Salva em <pasta_destino>/lightmaps/<objeto>_lm.jpg
4. Converte materiais PBR (BaseColor, Roughness, Metalness, Normal, Vidro, LightMtl) para glTFMaterial.
5. Exporta o .glb (com UV2 preservado) + <nome>_metadata.json com:
   - bboxMin / bboxMax (alinhamento exato)
   - lightmaps (mapa objeto -> arquivo _lm.jpg)
   - lights (Kelvin->RGB + visibleDirectly/invisible)
   - emissiveMaterials (para Glow seletivo)
   - cameras (livres e com alvo)
================================================================================
*/

(
    global g_MiraiLightmapBaker_v3
    try (destroyDialog g_MiraiLightmapBaker_v3) catch ()

    rollout g_MiraiLightmapBaker_v3 "Mirai360 — Lightmap Baker & GLB Exporter v3.0 (Shapespark)" width:470 height:640
    (
        group "1. Renderizador & Escopo"
        (
            dropdownList ddl_engine "Motor de Render da Cena:" items:#("Corona Render (Padrão)", "V-Ray Render") selection:1 width:430
            checkbox chk_selected_only "Apenas Selecionados (recomendado testar em 1 estande)" checked:true
            checkbox chk_skip_non_renderable "Ignorar Guias/Splines não-renderizáveis" checked:true
        )

        group "2. Configuração de Lightmap Bake (UV Channel 2)"
        (
            checkbox chk_bake_lightmaps "Assar Lightmaps de Iluminação Global (Estilo Shapespark)" checked:true
            dropdownList ddl_lm_res "Resolução por Objeto:" items:#("512 x 512 (Rápido / Teste)", "1024 x 1024 (Padrão Produção)", "2048 x 2048 (Alta Qualidade)") selection:2 width:430
            spinner spn_lm_padding "Padding UV (px):" range:[2, 32, 8] type:#integer fieldWidth:60 across:2
            spinner spn_lm_angle "Ângulo Flatten (°):" range:[15.0, 89.0, 45.0] type:#float fieldWidth:60
            checkbox chk_reuse_lm "Reutilizar Lightmaps já assados na pasta (pular objetos prontos)" checked:true
        )

        group "3. Materiais & Metadados"
        (
            checkbox chk_glass "Materiais de Vidro (Transmission PBR)" checked:true
            checkbox chk_light_mtl "Light Materials / Telas (Emissão Calibrada 35%)" checked:true
            checkbox chk_reuse_tex "Reutilizar Texturas já exportadas" checked:true
        )

        group "4. Arquivo de Destino (.glb)"
        (
            editText edt_export_path "" text:"" width:350 across:2
            button btn_browse "Procurar..." width:70 height:20 offset:[0, -2]
        )

        progressBar pb_progress "Progresso" value:0 width:430 height:14 color:(color 56 189 248)
        label lbl_status "Selecione os objetos da cena e clique em ASSAR & EXPORTAR." align:#left width:430
        button btn_export "ASSAR LIGHTMAPS & EXPORTAR (.GLB)" width:430 height:44 bold:true

        -- ====================================================================
        -- CACHES INTERNOS
        -- ====================================================================
        local matAliasKeys = #()
        local matAliasVals = #()
        local matConvKeys = #()
        local matConvVals = #()
        local emissiveAliases = #()
        local lightmapEntries = #() -- #( #(nodeName, relPath), ... )

        fn LogStatus msg val:undefined =
        (
            lbl_status.text = msg
            if val != undefined do pb_progress.value = val
            format "[Mirai360 Baker v3] %\n" msg
            windows.processPostedMessages()
        )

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

        fn GetStableMaterialAlias mat =
        (
            if mat == undefined then return "Default_M0"
            local h = SafeGetHandle mat
            local idx = findItem matAliasKeys h
            if idx > 0 then return matAliasVals[idx]
            local aliasName = (SanitizeName mat.name) + "__M" + (h as string)
            append matAliasKeys h
            append matAliasVals aliasName
            aliasName
        )

        fn InvertGloss v =
        (
            if v == undefined then 0.5 else (amax 0.0 (amin 1.0 (1.0 - (v as float))))
        )

        fn KelvinToRGB kVal =
        (
            local temp = (amax 1000.0 (amin 12000.0 (kVal as float))) / 100.0
            local r = 255.0, g = 255.0, b = 255.0
            if temp > 66.0 do r = amax 0.0 (amin 255.0 (329.698727446 * ((temp - 60.0) ^ -0.1332047592)))
            if temp <= 66.0 then g = 99.4708025861 * (log temp) - 161.1195681661
            else g = 288.1221695283 * ((temp - 60.0) ^ -0.0755148492)
            g = amax 0.0 (amin 255.0 g)
            if temp <= 19.0 then b = 0.0
            else if temp < 66.0 then b = 138.5177312231 * (log (temp - 10.0)) - 305.0447927307
            b = amax 0.0 (amin 255.0 b)
            color (r as integer) (g as integer) (b as integer)
        )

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
            catch ()
            resolved
        )

        fn ResolveTexmapToBitmap texmap texDir baseTag reuseCache:true =
        (
            if texmap == undefined then return undefined
            local rawFile = undefined
            if isProperty texmap #filename then rawFile = texmap.filename
            else if isProperty texmap #file then rawFile = texmap.file
            if rawFile != undefined and rawFile != "" do
            (
                local localFile = LocalizeTexture rawFile texDir reuseCache:reuseCache
                if localFile != undefined do return (Bitmaptexture filename:localFile)
            )
            undefined
        )

        -- ====================================================================
        -- UV CHANNEL 2 AUTOMÁTICO PARA LIGHTMAP
        -- ====================================================================
        fn EnsureLightmapUV2 node flattenAngle:45.0 =
        (
            try
            (
                convertToPoly node
                local uvMod = Unwrap_UVW()
                uvMod.setMapChannel 2
                addModifier node uvMod
                select node
                max modify mode
                uvMod.flattenMap flattenAngle #([1,0,0], [-1,0,0], [0,1,0], [0,-1,0], [0,0,1], [0,0,-1]) 0.02 true 0 true true
                convertToPoly node
                return true
            )
            catch
            (
                format "[Mirai360 Baker v3] Aviso UV2 em %: %\n" node.name (getCurrentException())
                return false
            )
        )

        -- ====================================================================
        -- CRIA ELEMENTO DE BAKE CONFORME RENDERIZADOR (CORONA / V-RAY)
        -- ====================================================================
        fn CreateBakeElementForEngine engine =
        (
            local be = undefined
            if engine == "Corona" then
            (
                try (be = Corona_RawTotalLighting()) catch ()
                if be == undefined do try (be = Corona_Lighting()) catch ()
                if be == undefined do try (be = LightingMap()) catch ()
            )
            else
            (
                try (be = VRayRawTotalLightingMap()) catch ()
                if be == undefined do try (be = VRayTotalLightingMap()) catch ()
                if be == undefined do try (be = LightingMap()) catch ()
            )
            be
        )

        fn BakeObjectLightmap node lmDir lmSize engine reuseExisting:true paddingPx:8 =
        (
            local safeNode = SanitizeName node.name
            local fileName = safeNode + "_lm.jpg"
            local fullPath = lmDir + "\\" + fileName

            if reuseExisting and (doesFileExist fullPath) do
                return ("lightmaps/" + fileName)

            local be = CreateBakeElementForEngine engine
            if be == undefined do
            (
                format "[Mirai360 Baker v3] Nenhum BakeElement compatível encontrado para %.\n" engine
                return undefined
            )

            try
            (
                node.INodeBakeProperties.removeAllBakeElements()
                be.outputSzX = lmSize
                be.outputSzY = lmSize
                be.fileType = fullPath
                be.fileName = fileName
                be.enabled = true

                node.INodeBakeProperties.addBakeElement be
                node.INodeBakeProperties.bakeEnabled = true
                node.INodeBakeProperties.bakeChannel = 2
                node.INodeBakeProperties.nDilations = paddingPx

                select node
                render rendertype:#bakeSelected vfb:off progressBar:false outputSize:[lmSize, lmSize]
                node.INodeBakeProperties.removeAllBakeElements()
                node.INodeBakeProperties.bakeEnabled = false

                if (doesFileExist fullPath) then
                    return ("lightmaps/" + fileName)
            )
            catch
            (
                format "[Mirai360 Baker v3] Erro no bake de %: %\n" node.name (getCurrentException())
            )
            undefined
        )

        -- ====================================================================
        -- CONVERSÃO DE MATERIAIS -> glTFMaterial
        -- ====================================================================
        fn ConvertMaterialToGLTF origMat texDir reuseCache:true allowGlass:true allowLightMtl:true =
        (
            if origMat == undefined then return undefined
            if classOf origMat == glTFMaterial then return origMat

            local h = SafeGetHandle origMat
            local cIdx = findItem matConvKeys h
            if cIdx > 0 then return matConvVals[cIdx]

            if classOf origMat == Multimaterial do
            (
                local newMulti = Multimaterial numsubs:origMat.numsubs name:(GetStableMaterialAlias origMat)
                for i = 1 to origMat.numsubs do
                (
                    newMulti.materialIDList[i] = origMat.materialIDList[i]
                    newMulti.names[i] = origMat.names[i]
                    local sub = origMat.materialList[i]
                    if sub != undefined then
                        newMulti.materialList[i] = ConvertMaterialToGLTF sub texDir reuseCache:reuseCache allowGlass:allowGlass allowLightMtl:allowLightMtl
                    else
                        newMulti.materialList[i] = glTFMaterial name:("Empty_Sub_" + (i as string))
                )
                append matConvKeys h
                append matConvVals newMulti
                return newMulti
            )

            local aliasName = GetStableMaterialAlias origMat
            local clsName = toLower ((classOf origMat) as string)
            local gMat = glTFMaterial name:aliasName

            if allowLightMtl and (findString clsName "lightmtl" != undefined) do
            (
                local lColor = if isProperty origMat #color then origMat.color else (color 255 255 255)
                local lMap = if isProperty origMat #texmap then origMat.texmap else undefined
                local resolvedMap = ResolveTexmapToBitmap lMap texDir (aliasName + "_light") reuseCache:reuseCache
                gMat.baseColor = lColor
                if resolvedMap != undefined do gMat.baseColorMap = resolvedMap
                gMat.emissionColor = color ((lColor.r * 0.35) as integer) ((lColor.g * 0.35) as integer) ((lColor.b * 0.35) as integer)
                if resolvedMap != undefined do gMat.emissionMap = resolvedMap
                gMat.roughness = 0.4
                appendIfUnique emissiveAliases aliasName
                append matConvKeys h
                append matConvVals gMat
                return gMat
            )

            if isProperty origMat #baseColor then gMat.baseColor = origMat.baseColor
            else if isProperty origMat #colorDiffuse then gMat.baseColor = origMat.colorDiffuse
            else if isProperty origMat #diffuse then gMat.baseColor = origMat.diffuse

            local diffMap = undefined
            if isProperty origMat #baseTexmap then diffMap = origMat.baseTexmap
            else if isProperty origMat #texmapDiffuse then diffMap = origMat.texmapDiffuse
            else if isProperty origMat #texmap_diffuse then diffMap = origMat.texmap_diffuse
            if diffMap != undefined do
                gMat.baseColorMap = ResolveTexmapToBitmap diffMap texDir (aliasName + "_base") reuseCache:reuseCache

            if isProperty origMat #baseRoughness then gMat.roughness = origMat.baseRoughness
            else if isProperty origMat #reflectGlossiness then gMat.roughness = InvertGloss origMat.reflectGlossiness
            else if isProperty origMat #reflection_glossiness then gMat.roughness = InvertGloss origMat.reflection_glossiness
            else gMat.roughness = 0.5

            if isProperty origMat #metalnessMode then
                gMat.metalness = if origMat.metalnessMode == 1 then 1.0 else 0.0
            else if isProperty origMat #reflection_metalness then
                gMat.metalness = origMat.reflection_metalness

            if allowGlass do
            (
                local refrLevel = 0.0
                if isProperty origMat #refractionAmount then refrLevel = origMat.refractionAmount
                else if isProperty origMat #levelRefract then refrLevel = origMat.levelRefract
                if refrLevel > 0.25 do
                (
                    if isProperty gMat #enableTransmission do gMat.enableTransmission = true
                    if isProperty gMat #transmission do gMat.transmission = amin 0.95 refrLevel
                    gMat.roughness = amin gMat.roughness 0.12
                )
            )

            append matConvKeys h
            append matConvVals gMat
            gMat
        )

        -- ====================================================================
        -- METADADOS JSON (BBOX + LIGHTMAPS + LUZES + EMISSIVOS + CÂMERAS)
        -- ====================================================================
        fn ExportMetadataJson jsonPath targetNodes geoNodes =
        (
            local f = createFile jsonPath
            if f == undefined then return false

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
                ) catch ()
            )

            format "{\n  \"generator\": \"Mirai360_Lightmap_Baker_v3\",\n" to:f
            if hasBBox do
                format "  \"bboxMin\": [%, %, %],\n  \"bboxMax\": [%, %, %],\n" bMin.x bMin.y bMin.z bMax.x bMax.y bMax.z to:f

            -- Lightmaps
            format "  \"lightmaps\": {\n" to:f
            for i = 1 to lightmapEntries.count do
            (
                if i > 1 do format ",\n" to:f
                format "    \"%\": \"%\"" lightmapEntries[i][1] lightmapEntries[i][2] to:f
            )
            format "\n  },\n" to:f

            -- Luzes
            format "  \"lights\": [\n" to:f
            local lightCount = 0
            for n in targetNodes where (superClassOf n == light) do
            (
                local h = SafeGetHandle n
                local pos = n.transform.pos
                local c = color 255 255 255
                if isProperty n #colorMode and n.colorMode == 1 and isProperty n #blackbodyTemp then c = KelvinToRGB n.blackbodyTemp
                else if isProperty n #color then c = n.color
                else if isProperty n #rgb then c = n.rgb

                local inten = 1.0
                if isProperty n #intensity then inten = n.intensity
                else if isProperty n #multiplier then inten = n.multiplier

                local isVisible = true
                if isProperty n #visibleDirectly then isVisible = (n.visibleDirectly == true)
                else if isProperty n #invisible then isVisible = (n.invisible == false)

                local lSize = 15.0
                if isProperty n #width and isProperty n #height then lSize = amax 1.0 ((n.width + n.height) * 0.5)
                else if isProperty n #radius then lSize = amax 1.0 n.radius

                if lightCount > 0 do format ",\n" to:f
                format "    {\"handle\": %, \"name\": \"%\", \"class\": \"%\", \"pos\": [%, %, %], \"rgb\": [%, %, %], \"intensity\": %, \"size\": %, \"visible\": %, \"bloom\": %}" h (SanitizeName n.name) ((classOf n) as string) pos.x pos.y pos.z c.r c.g c.b inten lSize isVisible isVisible to:f
                lightCount += 1
            )

            format "\n  ],\n  \"emissiveMaterials\": [\n" to:f
            for i = 1 to emissiveAliases.count do
            (
                if i > 1 do format ",\n" to:f
                format "    \"%\"" emissiveAliases[i] to:f
            )

            format "\n  ],\n  \"cameras\": [\n" to:f
            local camCount = 0
            for n in targetNodes where (superClassOf n == camera) do
            (
                local h = SafeGetHandle n
                local pos = n.transform.pos
                local fovVal = if isProperty n #fov then n.fov else 55.0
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

        on btn_browse pressed do
        (
            local p = getSaveFileName caption:"Salvar cena com Lightmaps (.glb)" types:"glTF Binary (*.glb)|*.glb|"
            if p != undefined do edt_export_path.text = p
        )

        on btn_export pressed do
        (
            local exportPath = trimRight (trimLeft edt_export_path.text)
            if exportPath == "" do
            (
                messageBox "Escolha o arquivo .glb de destino." title:"Mirai360 Baker v3"
                return false
            )
            if toLower (getFilenameType exportPath) != ".glb" do exportPath += ".glb"

            local sourceNodes = if chk_selected_only.checked then (selection as array) else (for n in objects where (not n.isHiddenInVpt) collect n)
            if sourceNodes.count == 0 do
            (
                messageBox "Nenhum objeto selecionado." title:"Mirai360 Baker v3"
                return false
            )

            btn_export.enabled = false
            local origSel = selection as array
            local clones = #()
            matAliasKeys = #()
            matAliasVals = #()
            matConvKeys = #()
            matConvVals = #()
            emissiveAliases = #()
            lightmapEntries = #()

            local exportDir = getFilenamePath exportPath
            local baseName = getFilenameFile exportPath
            local texDir = exportDir + "textures"
            local lmDir = exportDir + "lightmaps"
            makeDir texDir all:true
            makeDir lmDir all:true

            local lmSize = case ddl_lm_res.selection of (1: 512; 2: 1024; 3: 2048; default: 1024)
            local eng = if ddl_engine.selection == 1 then "Corona" else "VRay"
            local ok = false

            try
            (
                LogStatus "Clonando geometria (não-destrutivo)..." val:5
                local geoSources = for n in sourceNodes where (superClassOf n == GeometryClass and (not chk_skip_non_renderable.checked or n.renderable)) collect n
                if geoSources.count > 0 do
                (
                    maxOps.cloneNodes geoSources cloneType:#copy newNodes:&clones
                    clones = for c in clones where (isValidNode c and superClassOf c == GeometryClass) collect c
                    if clones.count > 0 do InstanceMgr.MakeObjectsUnique clones #individual
                    -- Renomeia clones com nomes sanitizados estáveis para casar 100% com o JSON no Viewer
                    for i = 1 to clones.count do
                        clones[i].name = (SanitizeName clones[i].name) + "_" + (i as string)
                )

                -- 1. UV2 + Lightmap Bake ANTES de converter para glTFMaterial (usa iluminação real do Corona/V-Ray!)
                if chk_bake_lightmaps.checked and clones.count > 0 do
                (
                    for i = 1 to clones.count do
                    (
                        local pct = 10 + ((i as float / clones.count) * 55.0) as integer
                        LogStatus ("Assando Lightmap (" + (i as string) + "/" + (clones.count as string) + "): " + clones[i].name) val:pct
                        EnsureLightmapUV2 clones[i] flattenAngle:spn_lm_angle.value
                        local relLm = BakeObjectLightmap clones[i] lmDir lmSize eng reuseExisting:chk_reuse_lm.checked paddingPx:spn_lm_padding.value
                        if relLm != undefined do
                            append lightmapEntries #(clones[i].name, relLm)
                    )
                )

                -- 2. Conversão de Materiais para glTFMaterial
                LogStatus "Convertendo materiais PBR para glTFMaterial..." val:75
                for c in clones where (c.material != undefined) do
                    c.material = ConvertMaterialToGLTF c.material texDir reuseCache:chk_reuse_tex.checked allowGlass:chk_glass.checked allowLightMtl:chk_light_mtl.checked

                -- 3. Metadados JSON
                LogStatus "Gravando _metadata.json com mapa de Lightmaps..." val:85
                ExportMetadataJson (exportDir + baseName + "_metadata.json") sourceNodes clones

                -- 4. Exportação GLB
                LogStatus "Exportando arquivo .GLB com UV2..." val:92
                select clones
                ok = exportFile exportPath #noPrompt selectedOnly:true using:GLTF_Export
            )
            catch
            (
                format "[Mirai360 Baker v3] ERRO: %\n" (getCurrentException())
                messageBox ("Erro no Lightmap Baker:\n" + (getCurrentException())) title:"Mirai360 Baker v3"
            )

            for c in clones where (isValidNode c) do try (delete c) catch ()
            try (select (for n in origSel where (isValidNode n) collect n)) catch ()
            btn_export.enabled = true

            if ok then
            (
                LogStatus ("Concluído! " + (lightmapEntries.count as string) + " lightmaps assados.") val:100
                messageBox ("Exportação concluída!\n" + exportPath + "\nLightmaps assados: " + (lightmapEntries.count as string)) title:"Mirai360 Baker v3"
            )
            else
            (
                LogStatus "Finalizado com avisos. Verifique o Listener (F11)." val:0
            )
        )
    )

    createDialog g_MiraiLightmapBaker_v3
)
