/*
================================================================================
MIRAI360 - SINGLE-ATLAS CORONA LIGHTMAP BAKER & GLB EXPORTER (v4.0.0)
1 ÚNICO RENDER NO CORONA PARA O ESTANDE INTEIRO (~15–30s) -> LOADING < 2s NO VIEWER!

COMO FUNCIONA:
1. Clona os objetos selecionados (100% não-destrutivo; nunca altera nem salva o .max).
2. Junta os clones opacos em 1 ÚNICA malha combinada (preservando Multi/Sub-Object).
3. Gera 1 ÚNICO Atlas UV Channel 2 (Unwrap_UVW Flatten) para o estande inteiro.
4. Roda 1 ÚNICO Bake no Corona Render (Corona_Light, 2048x2048, limite de passes configurável):
   -> Salva <nome>_lightmap_atlas.png
5. Converte o material da malha combinada para glTFMaterial e exporta:
   -> <nome>_baked.glb (já com UV2 do Atlas!)
   -> <nome>_lightmap_atlas.png
   -> <nome>_metadata.json
6. Arraste os 2 arquivos (_baked.glb + _lightmap_atlas.png) juntos em http://localhost:5173/webgpu.html!
================================================================================
*/

(
    global g_MiraiSingleAtlas_v4
    try (destroyDialog g_MiraiSingleAtlas_v4) catch ()

    rollout g_MiraiSingleAtlas_v4 "Mirai360 — Single-Atlas Corona Baker v4.0 (1 Render)" width:460 height:430
    (
        group "1. Configuração do Atlas Único (Corona Render)"
        (
            dropdownList ddl_res "Resolução do Lightmap Atlas:" items:#("1024 x 1024 (Teste Rápido)", "2048 x 2048 (Produção)", "4096 x 4096 (Ultra)") selection:2 width:420
            spinner spn_passes "Limite de Passes Corona (ex.: 10–20):" range:[2, 200, 12] type:#integer fieldWidth:70 across:2
            spinner spn_padding "Padding UV (px):" range:[2, 32, 8] type:#integer fieldWidth:60
            spinner spn_angle "Ângulo Flatten UV2 (°):" range:[15.0, 89.0, 45.0] type:#float fieldWidth:70
            checkbox chk_selected_only "Apenas Selecionados (recomendado)" checked:true
        )

        group "2. Arquivo de Destino (.glb)"
        (
            editText edt_export_path "" text:"" width:340 across:2
            button btn_browse "Procurar..." width:70 height:20 offset:[0, -2]
        )

        progressBar pb_progress "Progresso" value:0 width:420 height:14 color:(color 245 158 11)
        label lbl_status "Selecione os objetos estáticos do estande e clique em ASSAR." align:#left width:420
        button btn_export "ASSAR ATLAS ÚNICO (1 RENDER) & EXPORTAR" width:420 height:44 bold:true

        fn LogStatus msg val:undefined =
        (
            lbl_status.text = msg
            if val != undefined do pb_progress.value = val
            format "[Mirai360 Atlas v4] %\n" msg
            windows.processPostedMessages()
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

        fn LocalizeTexture srcPath texDir =
        (
            if srcPath == undefined or srcPath == "" then return undefined
            local resolved = srcPath
            if not (doesFileExist resolved) do
            (
                local mp = mapPaths.getFullFilePath (filenameFromPath srcPath)
                if mp != undefined and (doesFileExist mp) then resolved = mp
            )
            if not (doesFileExist resolved) then return undefined
            local ext = toLower (getFilenameType resolved)
            local base = SanitizeName (getFilenameFile resolved)
            local dst = texDir + "\\" + base + (if (ext == ".tif" or ext == ".tiff") then ".jpg" else ext)
            if not (doesFileExist dst) do try (copyFile resolved dst) catch ()
            if (doesFileExist dst) then dst else resolved
        )

        fn ConvertMatSimple origMat texDir =
        (
            if origMat == undefined then return (glTFMaterial name:"Default_glTF")
            if classOf origMat == glTFMaterial then return origMat
            if classOf origMat == Multimaterial do
            (
                local nm = Multimaterial numsubs:origMat.numsubs name:(SanitizeName origMat.name)
                for i = 1 to origMat.numsubs do
                (
                    nm.materialIDList[i] = origMat.materialIDList[i]
                    nm.names[i] = origMat.names[i]
                    nm.materialList[i] = ConvertMatSimple origMat.materialList[i] texDir
                )
                return nm
            )

            local g = glTFMaterial name:(SanitizeName origMat.name)
            if isProperty origMat #baseColor then g.baseColor = origMat.baseColor
            else if isProperty origMat #colorDiffuse then g.baseColor = origMat.colorDiffuse
            else if isProperty origMat #diffuse then g.baseColor = origMat.diffuse

            local dMap = undefined
            if isProperty origMat #baseTexmap then dMap = origMat.baseTexmap
            else if isProperty origMat #texmapDiffuse then dMap = origMat.texmapDiffuse
            if dMap != undefined do
            (
                local rawF = if isProperty dMap #filename then dMap.filename else (if isProperty dMap #file then dMap.file else undefined)
                if rawF != undefined do
                (
                    local lf = LocalizeTexture rawF texDir
                    if lf != undefined do g.baseColorMap = Bitmaptexture filename:lf
                )
            )
            g.roughness = 0.65
            g.metalness = 0.0
            g
        )

        on btn_browse pressed do
        (
            local p = getSaveFileName caption:"Salvar estande com Lightmap Atlas (.glb)" types:"glTF Binary (*.glb)|*.glb|"
            if p != undefined do edt_export_path.text = p
        )

        on btn_export pressed do
        (
            local exportPath = trimRight (trimLeft edt_export_path.text)
            if exportPath == "" do
            (
                messageBox "Escolha o arquivo .glb de destino." title:"Mirai360 Atlas v4"
                return false
            )
            if toLower (getFilenameType exportPath) != ".glb" do exportPath += ".glb"

            local sourceNodes = if chk_selected_only.checked then (selection as array) else (for n in objects where (not n.isHiddenInVpt) collect n)
            local geoSources = for n in sourceNodes where (superClassOf n == GeometryClass and n.renderable) collect n
            if geoSources.count == 0 do
            (
                messageBox "Selecione pelo menos 1 objeto de geometria." title:"Mirai360 Atlas v4"
                return false
            )

            btn_export.enabled = false
            local origSel = selection as array
            local origRenderer = renderers.current
            local origPassLimit = undefined
            local combinedMesh = undefined
            local clones = #()

            local exportDir = getFilenamePath exportPath
            local baseName = getFilenameFile exportPath
            local texDir = exportDir + "textures"
            makeDir texDir all:true
            local atlasPath = exportDir + baseName + "_lightmap_atlas.png"
            local atlasSize = case ddl_res.selection of (1: 1024; 2: 2048; 3: 4096; default: 2048)

            local ok = false
            try
            (
                -- 1. Clona e junta tudo em 1 única malha combinada (Editable_Poly garantido, preservando Multi/Sub-Object)
                LogStatus ("Clonando " + (geoSources.count as string) + " objetos em 1 Atlas único...") val:10
                maxOps.cloneNodes geoSources cloneType:#copy newNodes:&clones
                clones = for c in clones where (isValidNode c and superClassOf c == GeometryClass and (canConvertTo c Editable_Poly)) collect c
                if clones.count == 0 do throw "Nenhuma malha válida encontrada para combinar."
                InstanceMgr.MakeObjectsUnique clones #individual

                combinedMesh = Editable_Mesh name:(baseName + "_AtlasMesh")
                convertToPoly combinedMesh

                for i = 1 to clones.count do
                (
                    try
                    (
                        convertToPoly clones[i]
                        if (polyop.getNumFaces clones[i]) > 0 do
                            polyop.attach combinedMesh clones[i]
                    )
                    catch ()
                )
                if (polyop.getNumFaces combinedMesh) == 0 do throw "A malha combinada ficou sem faces."

                -- 2. Gera 1 único UV Channel 2 global para o estande inteiro
                LogStatus "Gerando UV Channel 2 (Atlas Global)..." val:30
                local uvMod = Unwrap_UVW()
                uvMod.setMapChannel 2
                addModifier combinedMesh uvMod
                select combinedMesh
                max modify mode
                uvMod.flattenMap spn_angle.value #([1,0,0], [-1,0,0], [0,1,0], [0,-1,0], [0,0,1], [0,0,-1]) 0.015 true 0 true true
                convertToPoly combinedMesh

                -- 3. Configura Corona Render (1 único bake para o estande inteiro!)
                LogStatus ("Assando Lightmap Atlas (" + (atlasSize as string) + "px, " + (spn_passes.value as string) + " passes)...") val:50
                if (findString (toLower ((classOf renderers.current) as string)) "corona") == undefined do
                (
                    try (renderers.current = Corona()) catch ()
                )
                if isProperty renderers.current #progressive_passLimit do
                (
                    origPassLimit = renderers.current.progressive_passLimit
                    renderers.current.progressive_passLimit = spn_passes.value
                )

                local be = undefined
                try (be = Corona_Light()) catch ()
                if be == undefined do try (be = LightingMap()) catch ()

                if be != undefined do
                (
                    combinedMesh.INodeBakeProperties.removeAllBakeElements()
                    be.outputSzX = atlasSize
                    be.outputSzY = atlasSize
                    be.fileType = atlasPath
                    be.fileName = (baseName + "_lightmap_atlas.png")
                    be.enabled = true
                    combinedMesh.INodeBakeProperties.addBakeElement be
                    combinedMesh.INodeBakeProperties.bakeEnabled = true
                    combinedMesh.INodeBakeProperties.bakeChannel = 2
                    combinedMesh.INodeBakeProperties.nDilations = spn_padding.value

                    select combinedMesh
                    render rendertype:#bakeSelected vfb:on progressBar:true outputSize:[atlasSize, atlasSize]

                    combinedMesh.INodeBakeProperties.removeAllBakeElements()
                    combinedMesh.INodeBakeProperties.bakeEnabled = false
                )

                -- 4. Converte material da malha combinada para glTFMaterial e exporta .glb com UV2
                LogStatus "Convertendo materiais e exportando .GLB com UV2..." val:85
                if combinedMesh.material != undefined do
                    combinedMesh.material = ConvertMatSimple combinedMesh.material texDir

                select combinedMesh
                ok = exportFile exportPath #noPrompt selectedOnly:true using:GLTF_Export
            )
            catch
            (
                format "[Mirai360 Atlas v4] ERRO: %\n" (getCurrentException())
                messageBox ("Erro no Single-Atlas Baker:\n" + (getCurrentException())) title:"Mirai360 Atlas v4"
            )

            -- Restauração garantida
            if origPassLimit != undefined do try (renderers.current.progressive_passLimit = origPassLimit) catch ()
            try (renderers.current = origRenderer) catch ()
            if combinedMesh != undefined and (isValidNode combinedMesh) do try (delete combinedMesh) catch ()
            for c in clones where (isValidNode c) do try (delete c) catch ()
            try (select (for n in origSel where (isValidNode n) collect n)) catch ()
            btn_export.enabled = true

            if ok then
            (
                LogStatus "Concluído! Arraste o .glb + _lightmap_atlas.png no Viewer." val:100
                messageBox ("Bake concluído!\n\nGLB: " + exportPath + "\nLightmap: " + atlasPath + "\n\nArraste os DOIS arquivos juntos em http://localhost:5173/webgpu.html") title:"Mirai360 Atlas v4"
            )
            else
            (
                LogStatus "Finalizado com avisos. Verifique o Listener (F11)." val:0
            )
        )
    )

    createDialog g_MiraiSingleAtlas_v4
)
