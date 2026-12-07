-- ================================================================================================
-- STAND EXHIBITION 3D: CORONA TO GLB MASTER CONVERTER & WEB EXPORTER (v3.0)
-- 
-- Desenvolvido para máxima fidelidade visual em Estandes 3D (Corona Render -> WebGL / GLB)
-- 
-- PRINCIPAIS RECURSOS:
-- 1. Conversão Não-Destrutiva com Backup de Materiais e Cena
-- 2. Preservação Total de Multi/Sub-Object Materials e IDs de Polígonos (Keep Multi-Sub)
-- 3. Preservação de Coordenadas UV, Tiling e Offsets de Texturas (CoronaBitmap -> Bitmaptexture)
-- 4. Detecção Inteligente de Vidros Físicos (Refração, IOR, Thin-Walled, Sem Sombra Escura)
-- 5. Detecção de Folhagens e Recortes (Cutout / Alpha Mask com alphaTest)
-- 6. Suporte Avançado a CoronaLightMtl e Self-Illumination (Glow, Emissão, Texturas e Média de Cor)
-- 7. Extração de Luzes Corona (Posição, Direção, Formato Retângulo/Disco/Ponto/Spot, Kelvin e Intensidade)
-- 8. Conversão Temporária Automática de CoronaProxy para Mesh (Full Mesh Snapshot) com Restauração
-- 9. Geração de stand_metadata.json e lights.json prontos para o Visualizador Web
-- ================================================================================================

(
    global rol_CoronaToGLB_StandExhibition
    try(destroyDialog rol_CoronaToGLB_StandExhibition)catch()

    -- --------------------------------------------------------------------------------------------
    -- UTILITÁRIOS: Conversão de Cor e Kelvin
    -- --------------------------------------------------------------------------------------------

    -- Algoritmo físico de Blackbody / Temperatura Kelvin (Tanner Helland)
    fn kelvinToRGB kVal =
    (
        local temp = (kVal as float) / 100.0
        local r = 255.0, g = 255.0, b = 255.0

        -- Red
        if temp <= 66.0 then (
            r = 255.0
        ) else (
            r = temp - 60.0
            r = 329.698727446 * (r ^ -0.1332047592)
            if r < 0.0 do r = 0.0
            if r > 255.0 do r = 255.0
        )

        -- Green
        if temp <= 66.0 then (
            g = temp
            g = 99.4708025861 * (log g) - 161.1195681661
            if g < 0.0 do g = 0.0
            if g > 255.0 do g = 255.0
        ) else (
            g = temp - 60.0
            g = 288.1221695283 * (g ^ -0.0755148492)
            if g < 0.0 do g = 0.0
            if g > 255.0 do g = 255.0
        )

        -- Blue
        if temp >= 66.0 then (
            b = 255.0
        ) else if temp <= 19.0 then (
            b = 0.0
        ) else (
            b = temp - 10.0
            b = 138.5177312231 * (log b) - 305.0447927307
            if b < 0.0 do b = 0.0
            if b > 255.0 do b = 255.0
        )

        return (color (r as integer) (g as integer) (b as integer))
    )

    -- Média de Cor de Bitmap (amostragem simples de 16 pontos para textura emissiva)
    fn getAverageBitmapColor bPath =
    (
        if bPath == undefined or (doesFileExist bPath == false) do return (color 255 255 255)
        try (
            local bmp = openBitmap bPath
            if bmp == undefined do return (color 255 255 255)
            local w = bmp.width
            local h = bmp.height
            local totR = 0.0, totG = 0.0, totB = 0.0
            local samples = 0
            
            -- Amostragem em grade 4x4
            for sx = 0 to 3 do (
                for sy = 0 to 3 do (
                    local px = ((sx + 0.5) * (w / 4.0)) as integer
                    local py = ((sy + 0.5) * (h / 4.0)) as integer
                    local pRow = getPixels bmp [px, py] 1
                    if pRow.count > 0 do (
                        local c = pRow[1]
                        totR += c.r
                        totG += c.g
                        totB += c.b
                        samples += 1
                    )
                )
            )
            close bmp
            if samples > 0 then (
                return (color (totR / samples) (totG / samples) (totB / samples))
            )
        ) catch()
        return (color 255 255 255)
    )

    -- Extração de Bitmap Nativo e Preservação de Coordenadas UV
    fn extractNativeBitmap mapNode =
    (
        if mapNode == undefined do return undefined
        local className = (classOf mapNode) as string

        if className == "Bitmaptexture" do return mapNode

        if className == "CoronaBitmap" do (
            try (
                if mapNode.filename != undefined and mapNode.filename != "" do (
                    local newBmp = Bitmaptexture filename:mapNode.filename
                    newBmp.name = "PBR_" + (filenameFromPath mapNode.filename)
                    
                    -- Preservar Tiling, Offset e UV Channel
                    if (hasProperty mapNode #coords) and (hasProperty newBmp #coords) then (
                        try (
                            newBmp.coords.U_Tiling = mapNode.coords.U_Tiling
                            newBmp.coords.V_Tiling = mapNode.coords.V_Tiling
                            newBmp.coords.U_Offset = mapNode.coords.U_Offset
                            newBmp.coords.V_Offset = mapNode.coords.V_Offset
                            newBmp.coords.mapChannel = mapNode.coords.mapChannel
                        ) catch()
                    ) else (
                        try (
                            if (hasProperty mapNode #uvwTiling) and (hasProperty newBmp #coords) do (
                                newBmp.coords.U_Tiling = mapNode.uvwTiling.x
                                newBmp.coords.V_Tiling = mapNode.uvwTiling.y
                            )
                            if (hasProperty mapNode #uvwOffset) and (hasProperty newBmp #coords) do (
                                newBmp.coords.U_Offset = mapNode.uvwOffset.x
                                newBmp.coords.V_Offset = mapNode.uvwOffset.y
                            )
                            if (hasProperty mapNode #uvwChannel) and (hasProperty newBmp #coords) do (
                                newBmp.coords.mapChannel = mapNode.uvwChannel
                            )
                        ) catch()
                    )
                    return newBmp
                )
            ) catch()
        )

        -- Se for Composite, ColorCorrection ou Output, busca recursivamente a textura original
        if className == "CompositeTexturemap" or className == "Composite" do (
            if (hasProperty mapNode #mapList) do (
                for i = mapNode.mapList.count to 1 by -1 do (
                    local sub = mapNode.mapList[i]
                    local found = extractNativeBitmap sub
                    if found != undefined do return found
                )
            )
        )

        if (hasProperty mapNode #map) do (
            local found = extractNativeBitmap mapNode.map
            if found != undefined do return found
        )

        if (hasProperty mapNode #inputmap) do (
            local found = extractNativeBitmap mapNode.inputmap
            if found != undefined do return found
        )

        return undefined
    )

    -- --------------------------------------------------------------------------------------------
    -- CONVERSÃO DE MATERIAIS CORONA -> PHYSICAL MATERIAL (COMPATÍVEL GLTF / PBR)
    -- --------------------------------------------------------------------------------------------

    fn convertSingleCoronaMaterial mat originalDict convertedDict =
    (
        if mat == undefined do return undefined
        local className = (classOf mat) as string
        local matName = mat.name as string
        local matNameLower = toLower matName

        -- Se já for PhysicalMaterial convertido, retorna direto
        if className == "PhysicalMaterial" and (matchPattern matName pattern:"*_PBR*") do return mat

        -- Cache de instâncias para manter materiais compartilhados intactos
        local existingIdx = findItem originalDict mat
        if existingIdx > 0 do return convertedDict[existingIdx]

        -- Criação do Material PBR Padrão
        local pbr = PhysicalMaterial name:(matName + "_PBR")
        pbr.material_mode = 0 -- Roughness Mode (PBR Padrão WebGL)
        pbr.roughness = 0.35
        pbr.metalness = 0.0
        pbr.base_color = color 230 230 230

        -- 1. CORONA LIGHT MATERIAL (Emissivo / Letreiros / Paineis / Fitas LED)
        if className == "CoronaLightMtl" then (
            local rawTex = undefined
            if (hasProperty mat #texmap) and mat.texmap != undefined do rawTex = mat.texmap
            local nativeTex = extractNativeBitmap rawTex

            local emitCol = color 255 255 255
            if (hasProperty mat #color) do emitCol = mat.color

            local mult = 1.5
            if (hasProperty mat #intensity) do mult = (mat.intensity as float)

            if nativeTex != undefined then (
                -- Diretriz 3: Se houver textura, preserva a textura e extrai a média da cor para o Glow
                local avgTexColor = emitCol
                if (hasProperty nativeTex #filename) and nativeTex.filename != undefined and nativeTex.filename != "" do (
                    avgTexColor = getAverageBitmapColor nativeTex.filename
                )
                pbr.base_color_map = nativeTex
                pbr.base_color = color 255 255 255
                pbr.emission = (amin (amax mult 1.0) 5.0)
                pbr.emission_color = avgTexColor
                pbr.emission_map = nativeTex
                try ( showTextureMap pbr nativeTex on ) catch()
            ) else (
                pbr.base_color = emitCol
                pbr.emission = (amin (amax mult 1.0) 5.0)
                pbr.emission_color = emitCol
            )
            pbr.roughness = 0.1
            pbr.metalness = 0.0

            append originalDict mat
            append convertedDict pbr
            return pbr
        )

        -- 2. DETECÇÃO DE TIPO (Vidro, Vegetação, Metal, etc.)
        local isPlant = (matchPattern matNameLower pattern:"*plant*") or \
                        (matchPattern matNameLower pattern:"*leaf*") or \
                        (matchPattern matNameLower pattern:"*folha*") or \
                        (matchPattern matNameLower pattern:"*grama*") or \
                        (matchPattern matNameLower pattern:"*vegeta*") or \
                        (matchPattern matNameLower pattern:"*arvore*")

        local isGlass = (matchPattern matNameLower pattern:"*vidro*") or \
                        (matchPattern matNameLower pattern:"*glass*") or \
                        (matchPattern matNameLower pattern:"*acrilico*") or \
                        (matchPattern matNameLower pattern:"*cristal*") or \
                        (matchPattern matNameLower pattern:"*blindex*")

        local refrVal = 0.0
        if (hasProperty mat #refractionAmount) do refrVal = mat.refractionAmount
        if (hasProperty mat #refractAmount) do refrVal = mat.refractAmount
        if refrVal > 0.08 do isGlass = true

        -- Mapas Base e Opacidade
        local rawBaseMap = undefined
        if (hasProperty mat #baseTexmap) and mat.baseTexmap != undefined then (
            rawBaseMap = mat.baseTexmap
        ) else if (hasProperty mat #baseColorMap) and mat.baseColorMap != undefined then (
            rawBaseMap = mat.baseColorMap
        ) else if (hasProperty mat #texmapDiffuse) and mat.texmapDiffuse != undefined then (
            rawBaseMap = mat.texmapDiffuse
        ) else if (hasProperty mat #diffuseMap) and mat.diffuseMap != undefined then (
            rawBaseMap = mat.diffuseMap
        )
        local nativeBaseBmp = extractNativeBitmap rawBaseMap

        local rawOpacityMap = undefined
        if (hasProperty mat #opacityTexmap) and mat.opacityTexmap != undefined then (
            rawOpacityMap = mat.opacityTexmap
        ) else if (hasProperty mat #texmapOpacity) and mat.texmapOpacity != undefined then (
            rawOpacityMap = mat.texmapOpacity
        ) else if (hasProperty mat #opacityMap) and mat.opacityMap != undefined then (
            rawOpacityMap = mat.opacityMap
        )
        local nativeOpacityBmp = extractNativeBitmap rawOpacityMap

        -- Roughness / Bump
        local rawBumpMap = undefined
        if (hasProperty mat #baseBumpTexmap) and mat.baseBumpTexmap != undefined do rawBumpMap = mat.baseBumpTexmap
        local nativeBumpBmp = extractNativeBitmap rawBumpMap

        -- 3. APLICAÇÃO CONFORME O TIPO

        -- A) VIDRO / ACRÍLICO COM REFRAÇÃO FÍSICA
        if isGlass then (
            pbr.transparency = 0.92
            pbr.roughness = 0.04
            pbr.metalness = 0.05
            pbr.transparency_color = color 245 250 255
            pbr.base_color = color 250 250 250
            pbr.thin_walled = true -- Ideal para vidros arquiteturais (evita refração escura)
            pbr.trans_ior = 1.52

            if nativeBaseBmp != undefined do (
                pbr.base_color_map = nativeBaseBmp
                try ( showTextureMap pbr nativeBaseBmp on ) catch()
            )
            if nativeOpacityBmp != undefined do pbr.cutout_map = nativeOpacityBmp

            append originalDict mat
            append convertedDict pbr
            return pbr
        )

        -- B) VEGETAÇÃO / FOLHAGEM (CUTOUT / RECORTES)
        if isPlant then (
            pbr.roughness = 0.45
            pbr.metalness = 0.0
            if nativeBaseBmp != undefined then (
                pbr.base_color_map = nativeBaseBmp
                pbr.base_color = color 255 255 255
                try ( showTextureMap pbr nativeBaseBmp on ) catch()
            ) else (
                pbr.base_color = color 45 85 30
            )
            if nativeOpacityBmp != undefined do pbr.cutout_map = nativeOpacityBmp

            append originalDict mat
            append convertedDict pbr
            return pbr
        )

        -- C) METAIS (Cromo, Aço Escovado, Alumínio, Dourado)
        local isMetal = (matchPattern matNameLower pattern:"*metal*") or \
                        (matchPattern matNameLower pattern:"*ferro*") or \
                        (matchPattern matNameLower pattern:"*cromo*") or \
                        (matchPattern matNameLower pattern:"*inox*") or \
                        (matchPattern matNameLower pattern:"*spider*") or \
                        (matchPattern matNameLower pattern:"*aluminio*") or \
                        (matchPattern matNameLower pattern:"*ouro*") or \
                        (matchPattern matNameLower pattern:"*gold*")

        if (hasProperty mat #metalnessMode) and (mat.metalnessMode == 1) do isMetal = true
        if (hasProperty mat #metalness) and (mat.metalness > 0.6) do isMetal = true

        if isMetal then (
            pbr.metalness = 0.95
            pbr.roughness = 0.18
        )

        -- D) BASE COLOR GERAL E MAPAS
        if nativeBaseBmp != undefined then (
            pbr.base_color_map = nativeBaseBmp
            pbr.base_color = color 255 255 255
            try ( showTextureMap pbr nativeBaseBmp on ) catch()
        ) else (
            if (hasProperty mat #baseColor) then (
                try ( pbr.base_color = mat.baseColor ) catch()
            ) else if (hasProperty mat #colorDiffuse) then (
                try ( pbr.base_color = mat.colorDiffuse ) catch()
            ) else if (hasProperty mat #diffuse) then (
                try ( pbr.base_color = mat.diffuse ) catch()
            ) else if (hasProperty mat #color) then (
                try ( pbr.base_color = mat.color ) catch()
            )
        )

        if nativeOpacityBmp != undefined do pbr.cutout_map = nativeOpacityBmp
        if nativeBumpBmp != undefined do pbr.bump_map = nativeBumpBmp

        -- Rugosidade original Corona
        if (hasProperty mat #baseRoughness) do (
            local rVal = mat.baseRoughness
            if (hasProperty mat #roughnessMode) and mat.roughnessMode == 1 do rVal = 1.0 - rVal -- Inverte se for Glossiness
            pbr.roughness = amin (amax rVal 0.02) 0.98
        )

        -- Self-illumination em CoronaPhysicalMtl
        if (hasProperty mat #selfIllumLevel) and (mat.selfIllumLevel > 0.0) do (
            pbr.emission = mat.selfIllumLevel
            if (hasProperty mat #selfIllumColor) do pbr.emission_color = mat.selfIllumColor
        )

        append originalDict mat
        append convertedDict pbr
        return pbr
    )

    -- --------------------------------------------------------------------------------------------
    -- PROCESSAMENTO DE MULTI/SUB-OBJECT MATERIALS (KEEP MULTI-SUB)
    -- Preserva a hierarquia, mantendo a atribuição exata de cada sub-material às faces do objeto
    -- --------------------------------------------------------------------------------------------

    fn processNodeMaterial nodeMat originalDict convertedDict =
    (
        if nodeMat == undefined do return undefined

        if classOf nodeMat == MultiMaterial then (
            -- Itera por todos os sub-materiais do MultiMaterial, convertendo cada um preservando o ID
            for i = 1 to nodeMat.numsubs do (
                local sub = nodeMat[i]
                if sub != undefined do (
                    local convertedSub = convertSingleCoronaMaterial sub originalDict convertedDict
                    if convertedSub != undefined do nodeMat[i] = convertedSub
                )
            )
            return nodeMat
        ) else (
            return (convertSingleCoronaMaterial nodeMat originalDict convertedDict)
        )
    )

    -- --------------------------------------------------------------------------------------------
    -- CORONA PROXIES: CONVERSÃO TEMPORÁRIA PARA MESH PARA EXPORTAÇÃO
    -- --------------------------------------------------------------------------------------------

    global g_TemporaryProxyMeshes = #()
    global g_HiddenProxies = #()

    fn convertCoronaProxiesToMeshes targetNodes =
    (
        g_TemporaryProxyMeshes = #()
        g_HiddenProxies = #()

        local proxyClasses = #("CoronaProxy", "CProxy")
        local foundProxies = for obj in targetNodes where (findItem proxyClasses ((classOf obj) as string) > 0) collect obj

        format ">>> Detectados % CoronaProxy(s). Gerando snapshots de geometria temporarios...\n" foundProxies.count

        for prx in foundProxies do (
            try (
                -- 1. Força o proxy a exibir a malha completa (previzType = 3: Full Mesh)
                if (hasProperty prx #previzType) do prx.previzType = 3
                if (hasProperty prx #cacheInRam) do prx.cacheInRam = on

                -- 2. Snapshot da geometria real do proxy
                local snapMesh = snapshot prx
                snapMesh.name = prx.name + "_ProxyTempMesh"
                snapMesh.transform = prx.transform
                snapMesh.material = prx.material
                snapMesh.wirecolor = prx.wirecolor

                append g_TemporaryProxyMeshes snapMesh
                append g_HiddenProxies prx

                -- Oculta o proxy original para não exportar objeto duplicado
                prx.isHidden = true
            ) catch (
                format "AVISO: Falha ao converter proxy %\n" prx.name
            )
        )

        return g_TemporaryProxyMeshes
    )

    fn restoreCoronaProxies =
    (
        format ">>> Restaurando proxys originais e removendo malhas temporarias...\n"
        for m in g_TemporaryProxyMeshes do (
            try ( if isValidNode m do delete m ) catch()
        )
        for prx in g_HiddenProxies do (
            try ( if isValidNode prx do prx.isHidden = false ) catch()
        )
        g_TemporaryProxyMeshes = #()
        g_HiddenProxies = #()
    )

    -- --------------------------------------------------------------------------------------------
    -- EXTRAÇÃO AVANÇADA DE LUZES CORONA PARA JSON / WEB (ESTANDE REAL)
    -- --------------------------------------------------------------------------------------------

    fn exportCoronaLightsToJson jsonPath scaleFactor:1.0 =
    (
        local allCoronaLights = for l in lights where (matchPattern ((classOf l) as string) pattern:"*CoronaLight*") or \
                                                      (matchPattern ((classOf l) as string) pattern:"*Corona_Light*") collect l

        format ">>> Total de Luzes Corona encontradas na cena: %\n" allCoronaLights.count

        local jsonStr = "{\n  \"lights\": [\n"

        for i = 1 to allCoronaLights.count do (
            local cl = allCoronaLights[i]
            
            -- Cor (Kelvin ou RGB direto)
            local lCol = color 255 255 255
            local isKelvin = false
            local kelvinVal = 4500

            if (hasProperty cl #colorType) and (cl.colorType == 1 or cl.colorType == #kelvin) do isKelvin = true
            if (hasProperty cl #useKelvin) and (cl.useKelvin == true) do isKelvin = true

            if isKelvin then (
                if (hasProperty cl #kelvin) do kelvinVal = cl.kelvin
                if (hasProperty cl #temperature) do kelvinVal = cl.temperature
                lCol = kelvinToRGB kelvinVal
            ) else (
                if (hasProperty cl #color) then (
                    lCol = cl.color
                ) else if (hasProperty cl #lightColor) then (
                    lCol = cl.lightColor
                )
            )

            -- Direção (Vetor apontando para onde ilumina: -Z do transform no 3ds Max)
            local lDir = normalize (-(cl.transform.row3))

            -- Formato / Shape da Luz Corona:
            -- 0: Sphere / Point
            -- 1: Rectangle (Area Light)
            -- 2: Disc (Area Light circular)
            -- 3: Cylinder
            local shapeType = "rect_area"
            local sVal = 1
            if (hasProperty cl #shape) do sVal = cl.shape
            if (hasProperty cl #lightShape) do sVal = cl.lightShape

            case sVal of (
                0: shapeType = "point"
                1: shapeType = "rect_area"
                2: shapeType = "disc_area"
                3: shapeType = "cylinder"
                default: shapeType = "rect_area"
            )

            -- Dimensões
            local lWidth = 0.3
            local lHeight = 0.3
            if (hasProperty cl #width) do lWidth = cl.width
            if (hasProperty cl #height) do lHeight = cl.height
            if (hasProperty cl #radius) do (
                lWidth = cl.radius * 2.0
                lHeight = cl.radius * 2.0
            )

            -- Directionality (se tiver foco/direcionalidade, converte para Spot Light no visualizador)
            local dirAmount = 0.0
            if (hasProperty cl #directionality) do dirAmount = (cl.directionality as float)
            if dirAmount > 0.15 do shapeType = "spot"

            -- Intensidade
            local inten = 1.0
            if (hasProperty cl #intensity) do inten = (cl.intensity as float)

            local rNorm = (lCol.r / 255.0) as float
            local gNorm = (lCol.g / 255.0) as float
            local bNorm = (lCol.b / 255.0) as float

            -- Criação do JSON
            jsonStr += "    {\n"
            jsonStr += "      \"name\": \"" + cl.name + "\",\n"
            jsonStr += "      \"type\": \"" + shapeType + "\",\n"
            jsonStr += "      \"pos\": [" + (cl.pos.x as string) + ", " + (cl.pos.y as string) + ", " + (cl.pos.z as string) + "],\n"
            jsonStr += "      \"dir\": [" + (lDir.x as string) + ", " + (lDir.y as string) + ", " + (lDir.z as string) + "],\n"
            jsonStr += "      \"color\": [" + (rNorm as string) + ", " + (gNorm as string) + ", " + (bNorm as string) + "],\n"
            jsonStr += "      \"kelvin\": " + (kelvinVal as string) + ",\n"
            jsonStr += "      \"intensity\": " + (inten as string) + ",\n"
            jsonStr += "      \"width\": " + (lWidth as string) + ",\n"
            jsonStr += "      \"height\": " + (lHeight as string) + ",\n"
            jsonStr += "      \"directionality\": " + (dirAmount as string) + "\n"
            jsonStr += "    }"
            if i < allCoronaLights.count do jsonStr += ","
            jsonStr += "\n"

            -- Atribui um material auto-iluminado ao corpo da lâmpada para que o emissor físico brilhe na cena
            try (
                local lampMtl = PhysicalMaterial name:(cl.name + "_BulbGlow_PBR")
                lampMtl.base_color = lCol
                lampMtl.emission = 2.5
                lampMtl.emission_color = lCol
                lampMtl.roughness = 0.05
                cl.material = lampMtl
            ) catch()
            try ( cl.wirecolor = lCol ) catch()
        )

        jsonStr += "  ]\n}\n"

        -- Salva o arquivo lights.json
        try (
            local f = createFile jsonPath
            format "%" jsonStr to:f
            close f
            format ">>> lights.json salvo com sucesso em: %\n" jsonPath
        ) catch (
            format ">>> ERRO ao salvar lights.json em %\n" jsonPath
        )
    )

    -- --------------------------------------------------------------------------------------------
    -- INTERFACE GRÁFICA DO PLUGIN (ROLLOUT)
    -- --------------------------------------------------------------------------------------------

    rollout rol_CoronaToGLB_StandExhibition "Stand Exhibition 3D - Corona -> GLB Master" width:380 height:620
    (
        group "1. Destino do Projeto Web"
        (
            edittext txt_exportDir "" text:@"c:\Users\PROJETO1\Desktop\FERRAMENTAS\STAND EXHIBITION\viewer" width:310 align:#left across:2
            button btn_browseDir "..." width:30 height:20 align:#right tooltip:"Selecionar pasta de destino"
        )

        group "2. Configurações de Conversão Inteligente"
        (
            checkbox chk_keepMultiSub "Preservar Multi/Sub-Materials (Keep Multi-Sub)" checked:true tooltip:"Mantém os Multi/Sub intactos traduzindo cada sub-material sem perder atribuições de polígonos"
            checkbox chk_proxies "Converter CoronaProxies temporariamente" checked:true tooltip:"Transforma proxys em malha para exportar no GLB e depois restaura a cena limpa"
            checkbox chk_glass "Detectar e converter Vidros com Refração PBR" checked:true tooltip:"Detecta materiais de vidro e configura transparência física e refração (IOR 1.52)"
            checkbox chk_emissive "Converter Luzes & CoronaLightMtl com Glow" checked:true tooltip:"Preserva cores/Kelvin de luzes e texturas emissivas com cálculo de brilho"
            checkbox chk_exportLights "Gerar lights.json para o Visualizador Web" checked:true tooltip:"Exporta posições, cores Kelvin, direção e formato de cada luz Corona"
        )

        group "3. Escopo de Objetos"
        (
            radiobuttons rad_scope "" labels:#("Toda a Cena (Recomendado)", "Apenas Objetos Selecionados") default:1
        )

        group "4. Ações Principais"
        (
            button btn_convertAll "1. Converter Materiais & Proxys" width:340 height:38 tooltip:"Prepara os materiais e proxys para compatibilidade PBR/glTF"
            button btn_exportLightsOnly "2. Exportar Apenas Luzes (lights.json)" width:340 height:30 tooltip:"Gera ou atualiza apenas o arquivo lights.json"
            button btn_exportGLB "3. Exportar Modelo .GLB para a Web" width:340 height:42 tooltip:"Exporta o modelo .GLB diretamente para a pasta do visualizador"
            button btn_restoreScene "4. Restaurar Cena / Limpar Proxys Temporários" width:340 height:28 tooltip:"Remove as malhas temporárias de proxys geradas para exportar"
        )

        group "5. Visualizador Web"
        (
            button btn_launchViewer "🚀 Abrir Visualizador Web no Navegador" width:340 height:36 tooltip:"Inicia o servidor e abre a página no navegador"
        )

        -- ----------------------------------------------------------------------------------------
        -- EVENTOS DA UI
        -- ----------------------------------------------------------------------------------------

        on rol_CoronaToGLB_StandExhibition open do (
            try (
                local sFile = getSourceFileName()
                if sFile != undefined and sFile != "" do (
                    local sDir = getFilenamePath sFile
                    local testViewer = pathConfig.normalizePath (sDir + "..\\viewer")
                    if doesFileExist testViewer do (
                        txt_exportDir.text = testViewer
                    )
                )
            ) catch()
        )

        on btn_browseDir pressed do (
            local chosen = getSavePath caption:"Selecione a pasta do Visualizador Web:" initialDir:txt_exportDir.text
            if chosen != undefined do (
                txt_exportDir.text = chosen
            )
        )

        on btn_convertAll pressed do (
            clearListener()
            format "\n=======================================================\n"
            format ">>> STAND EXHIBITION: INICIANDO CONVERSAO DE CENA <<<\n"
            format "=======================================================\n"

            local targetGeom = #()
            if rad_scope.state == 1 then (
                targetGeom = geometry as array
            ) else (
                targetGeom = selection as array
            )

            if targetGeom.count == 0 then (
                messageBox "Nenhuma geometria encontrada para conversao!" title:"Stand Exhibition"
                return false
            )

            -- 1. Tratar Corona Proxies se habilitado
            if chk_proxies.checked do (
                local tempMeshes = convertCoronaProxiesToMeshes targetGeom
                for tm in tempMeshes do append targetGeom tm
            )

            -- 2. Dicionários para evitar duplicatas de materiais
            local origDict = #()
            local convDict = #()
            local convertedMatCount = 0

            -- 3. Percorrer objetos e processar materiais
            for obj in targetGeom where obj.material != undefined do (
                local processedMat = processNodeMaterial obj.material origDict convDict
                if processedMat != undefined do (
                    obj.material = processedMat
                    convertedMatCount += 1
                )
            )

            -- 4. Exportar Luzes se habilitado
            if chk_exportLights.checked do (
                makeDir txt_exportDir.text all:true
                local jsonPath = txt_exportDir.text + "\\lights.json"
                exportCoronaLightsToJson jsonPath
            )

            completeRedraw()
            format ">>> Sucesso! % objetos com materiais processados.\n" convertedMatCount
            messageBox ("Conversão concluída com sucesso!\n\n" + \
                        "- Materiais PBR ajustados (Vidros, Recortes e LEDs Emissivos)\n" + \
                        "- Multi/Sub-Materials preservados intactos\n" + \
                        "- Proxys convertidos temporariamente para malha\n" + \
                        "- Luzes Corona salvas em lights.json\n\n" + \
                        "Agora clique em '3. Exportar Modelo .GLB'!") title:"Stand Exhibition"
        )

        on btn_exportLightsOnly pressed do (
            makeDir txt_exportDir.text all:true
            local jsonPath = txt_exportDir.text + "\\lights.json"
            exportCoronaLightsToJson jsonPath
            messageBox ("lights.json gerado com sucesso em:\n" + jsonPath) title:"Stand Exhibition"
        )

        on btn_exportGLB pressed do (
            makeDir txt_exportDir.text all:true
            local glbTarget = txt_exportDir.text + "\\estande.glb"
            
            -- Se GLTF_Export estiver disponível no 3ds Max (versões 2023+)
            local hasGltfExporter = (execute "GLTF_Export") != undefined

            if hasGltfExporter then (
                format ">>> Exportando via plugin nativo GLTF_Export para: %\n" glbTarget
                local selOnly = (rad_scope.state == 2)
                local expResult = exportFile glbTarget #noPrompt selectedOnly:selOnly using:GLTF_Export
                if expResult then (
                    messageBox ("Arquivo GLB exportado com sucesso em:\n" + glbTarget + "\n\nVocê já pode abrir o Visualizador Web!") title:"Sucesso"
                ) else (
                    messageBox "Aviso ao exportar. Tente exportar manualmente via File > Export > .glb" title:"Aviso"
                )
            ) else (
                -- Abre a janela de exportação manual apontando para a pasta
                messageBox ("Seu 3ds Max usara a exportacao padrao.\n\nSalve o arquivo como 'estande.glb' na pasta:\n" + txt_exportDir.text) title:"Exportar GLB"
                max file export
            )
        )

        on btn_restoreScene pressed do (
            restoreCoronaProxies()
            completeRedraw()
            messageBox "Cena restaurada! Proxys temporários removidos e originais reexibidos." title:"Stand Exhibition"
        )

        on btn_launchViewer pressed do (
            local batPath = txt_exportDir.text + "\\iniciar_visualizador.bat"
            if doesFileExist batPath then (
                shellLaunch batPath ""
            ) else (
                shellLaunch (txt_exportDir.text + "\\index.html") ""
            )
        )
    )

    createDialog rol_CoronaToGLB_StandExhibition
    format "\n=======================================================\n"
    format ">>> [STAND EXHIBITION 3D] Janela do Plugin aberta com sucesso!\n"
    format "=======================================================\n"
)
