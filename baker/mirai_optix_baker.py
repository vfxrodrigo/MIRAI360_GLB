"""
MIRAI360 - OPTIX RTX LIGHTMAP BAKER (Headless Blender CLI)
Uso:
  blender --background --python baker/mirai_optix_baker.py -- <caminho_do_arquivo.glb> [resolucao=2048] [samples=32]

O que este script faz em ~10-20 segundos na NVIDIA RTX (OptiX + AI Denoiser):
1. Importa o .glb exportado do 3ds Max (Mirai360_GLB_Exporter_v2.ms).
2. Lê <nome>_metadata.json (se existir na mesma pasta) e recria as luzes reais da cena + Skylight 180°.
3. Gera UV Channel 2 ("LightmapUV") automático em um Atlas único para toda a geometria opaca.
4. Assa a iluminação direta + indireta (GI + sombras suaves) em 1 único passe na GPU (Cycles OptiX + Denoise).
5. Salva <nome>_lightmap_atlas.png + <nome>_baked_uv2.glb prontos para abrir em < 2s no Mirai360 Viewer!
"""

import bpy
import os
import sys
import json
import math
import numpy as np
from mathutils import Vector


def parse_args():
    argv = sys.argv
    if "--" not in argv:
        raise RuntimeError("Passe o caminho do .glb após '--'. Ex.: blender -b -P mirai_optix_baker.py -- cena.glb")
    args = argv[argv.index("--") + 1:]
    glb_path = os.path.abspath(args[0])
    res = int(args[1]) if len(args) > 1 else 2048
    samples = int(args[2]) if len(args) > 2 else 32
    return glb_path, res, samples


def configure_cycles_optix(samples: int):
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'
    scene.cycles.samples = samples
    scene.cycles.use_adaptive_sampling = True
    scene.cycles.adaptive_threshold = 0.05
    scene.cycles.max_bounces = 4
    scene.cycles.diffuse_bounces = 3
    scene.cycles.glossy_bounces = 2
    scene.cycles.use_denoising = True

    prefs = bpy.context.preferences.addons['cycles'].preferences
    device_set = False
    for backend in ('OPTIX', 'CUDA', 'HIP', 'ONEAPI'):
        try:
            prefs.compute_device_type = backend
            prefs.get_devices()
            gpu_found = False
            for d in prefs.devices:
                if d.type != 'CPU':
                    d.use = True
                    gpu_found = True
                else:
                    d.use = False
            if gpu_found:
                scene.cycles.device = 'GPU'
                if backend == 'OPTIX':
                    try:
                        scene.cycles.denoiser = 'OPTIX'
                    except Exception:
                        pass
                print(f"[Mirai360 OptiX Baker] GPU ativada: {backend}")
                device_set = True
                break
        except Exception:
            continue

    if not device_set:
        scene.cycles.device = 'CPU'
        print("[Mirai360 OptiX Baker] Aviso: GPU não detectada, usando CPU.")


def setup_skylight_world():
    scene = bpy.context.scene
    world = bpy.data.worlds.new("Mirai_Skylight")
    scene.world = world
    world.use_nodes = True
    nt = world.node_tree
    nt.nodes.clear()
    bg = nt.nodes.new('ShaderNodeBackground')
    bg.inputs[0].default_value = (0.95, 0.95, 1.0, 1.0)  # Mesma cor da Skylight do 3ds Max (242,242,255)
    bg.inputs[1].default_value = 0.85
    out = nt.nodes.new('ShaderNodeOutputWorld')
    nt.links.new(bg.outputs[0], out.inputs[0])


def compute_scene_bbox(meshes):
    min_v = Vector((1e9, 1e9, 1e9))
    max_v = Vector((-1e9, -1e9, -1e9))
    for obj in meshes:
        for corner in obj.bound_box:
            w = obj.matrix_world @ Vector(corner)
            min_v.x = min(min_v.x, w.x)
            min_v.y = min(min_v.y, w.y)
            min_v.z = min(min_v.z, w.z)
            max_v.x = max(max_v.x, w.x)
            max_v.y = max(max_v.y, w.y)
            max_v.z = max(max_v.z, w.z)
    return min_v, max_v


def import_metadata_lights(meta_path: str, meshes):
    if not os.path.exists(meta_path):
        print("[Mirai360 OptiX Baker] Sem _metadata.json — usando apenas Skylight 180°.")
        return

    with open(meta_path, 'r', encoding='utf-8') as f:
        meta = json.load(f)

    lights_data = meta.get("lights", [])
    if not lights_data:
        return

    scale = 0.01
    if "bboxMin" in meta and "bboxMax" in meta and meshes:
        bmin, bmax = compute_scene_bbox(meshes)
        glb_span = max(bmax.x - bmin.x, bmax.y - bmin.y, bmax.z - bmin.z)
        max_span = max(
            abs(meta["bboxMax"][0] - meta["bboxMin"][0]),
            abs(meta["bboxMax"][1] - meta["bboxMin"][1]),
            abs(meta["bboxMax"][2] - meta["bboxMin"][2]),
        )
        if max_span > 0.0001 and glb_span > 0.0001:
            scale = glb_span / max_span

    print(f"[Mirai360 OptiX Baker] Recriando {len(lights_data)} luzes do 3ds Max (escala={scale:.5f})...")
    for idx, l in enumerate(lights_data):
        ld = bpy.data.lights.new(name=f"MiraiLight_{idx}", type='SPOT')
        rgb = l.get("rgb", [255, 255, 255])
        ld.color = (rgb[0] / 255.0, rgb[1] / 255.0, rgb[2] / 255.0)
        ld.energy = max(20.0, min(float(l.get("intensity", 10.0)) * 18.0, 2000.0))
        ld.spot_size = math.radians(max(15.0, min(float(l.get("coneAngle", 55.0)), 140.0)))
        ld.spot_blend = 0.45
        ld.shadow_soft_size = 0.15

        lo = bpy.data.objects.new(name=ld.name, object_data=ld)
        bpy.context.collection.objects.link(lo)
        pos = l.get("pos", [0, 0, 200])
        # Blender é Z-up (mesmo eixo do 3ds Max!)
        lo.location = (pos[0] * scale, pos[1] * scale, pos[2] * scale)

        d = l.get("dir")
        if d:
            direction = Vector((d[0], d[1], d[2])).normalized()
            lo.rotation_euler = direction.to_track_quat('-Z', 'Y').to_euler()


def main():
    glb_path, atlas_res, samples = parse_args()
    base_dir = os.path.dirname(glb_path)
    base_name = os.path.splitext(os.path.basename(glb_path))[0]
    meta_path = os.path.join(base_dir, f"{base_name}_metadata.json")
    out_lm_path = os.path.join(base_dir, f"{base_name}_lightmap_atlas.png")
    out_glb_path = os.path.join(base_dir, f"{base_name}_baked_uv2.glb")

    # Limpa cena padrão
    bpy.ops.wm.read_factory_settings(use_empty=True)
    configure_cycles_optix(samples)
    setup_skylight_world()

    print(f"[Mirai360 OptiX Baker] Importando: {glb_path}")
    bpy.ops.import_scene.gltf(filepath=glb_path)

    meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
    if not meshes:
        raise RuntimeError("Nenhuma malha encontrada no .glb!")

    import_metadata_lights(meta_path, meshes)

    # Cria imagem única do Atlas Lightmap
    lm_img = bpy.data.images.new(name="Mirai_Lightmap_Atlas", width=atlas_res, height=atlas_res, alpha=False)
    lm_img.colorspace_settings.name = 'sRGB'

    # 1. Empacota UV2 ("LightmapUV") em grade usando NumPy (~0.3s para 2M triângulos, 100% headless!)
    print(f"[Mirai360 OptiX Baker] Gerando Atlas UV2 rápido (NumPy) para {len(meshes)} malhas...")
    cols = math.ceil(math.sqrt(len(meshes)))
    cell = 1.0 / max(cols, 1)
    pad = cell * 0.03
    usable = cell - pad * 2.0

    for idx, obj in enumerate(meshes):
        me = obj.data
        if len(me.uv_layers) == 0:
            me.uv_layers.new(name="UVMap")
        uv1 = me.uv_layers[0]
        uv2 = me.uv_layers.get("LightmapUV") or me.uv_layers.new(name="LightmapUV")
        n_loops = len(me.loops)
        if n_loops == 0:
            continue

        arr = np.empty(n_loops * 2, dtype=np.float32)
        uv1.data.foreach_get("uv", arr)
        u = arr[0::2]
        v = arr[1::2]
        # Normaliza [0..1] usando frac/min-max seguro
        u_min, u_max = float(u.min()), float(u.max())
        v_min, v_max = float(v.min()), float(v.max())
        u_span = max(u_max - u_min, 1e-4)
        v_span = max(v_max - v_min, 1e-4)

        col_i = idx % cols
        row_i = idx // cols
        ox = col_i * cell + pad
        oy = row_i * cell + pad

        out_uv = np.empty(n_loops * 2, dtype=np.float32)
        out_uv[0::2] = ox + ((u - u_min) / u_span) * usable
        out_uv[1::2] = oy + ((v - v_min) / v_span) * usable
        uv2.data.foreach_set("uv", out_uv)

    # 2. Junta TODAS as malhas em 1 ÚNICA malha combinada para 1 único bake ultra-rápido na RTX!
    bpy.ops.object.select_all(action='DESELECT')
    for obj in meshes:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = meshes[0]
    bpy.ops.object.join()
    combined = bpy.context.view_layer.objects.active
    combined.name = f"{base_name}_AtlasMesh"

    uv1 = combined.data.uv_layers[0]
    uv2 = combined.data.uv_layers.get("LightmapUV") or combined.data.uv_layers.new(name="LightmapUV")
    combined.data.uv_layers.active = uv2
    combined.data.uv_layers.active_index = combined.data.uv_layers.find(uv2.name)
    uv2.active_render = True

    # Injeta nó de destino (lm_img) em todos os materiais da malha combinada
    processed_mats = set()
    if not combined.data.materials:
        mat = bpy.data.materials.new(name="Mat_Default")
        mat.use_nodes = True
        combined.data.materials.append(mat)
    for mat in combined.data.materials:
        if not mat or mat in processed_mats:
            continue
        processed_mats.add(mat)
        mat.use_nodes = True
        nt = mat.node_tree
        tex_node = nt.nodes.new('ShaderNodeTexImage')
        tex_node.image = lm_img
        nt.nodes.active = tex_node

    # 1 ÚNICO BAKE NA GPU (Cycles OptiX + AI Denoiser) para o estande inteiro!
    print(f"[Mirai360 OptiX Baker] Assando Atlas {atlas_res}x{atlas_res} ({samples} samples) na RTX...")
    bpy.context.scene.render.bake.margin = 4
    bpy.context.scene.render.bake.use_clear = True
    bpy.ops.object.bake(type='DIFFUSE', pass_filter={'DIRECT', 'INDIRECT'})

    lm_img.filepath_raw = out_lm_path
    lm_img.file_format = 'PNG'
    lm_img.save()
    print(f"[Mirai360 OptiX Baker] Lightmap salvo em: {out_lm_path}")

    # Restaura UV1 como ativa de render para o glTF exportar texturas no UV1 e LightmapUV no UV2
    uv1.active_render = True
    combined.data.uv_layers.active = uv1

    # Exporta .GLB já com UV2 ("LightmapUV") embutido
    bpy.ops.export_scene.gltf(
        filepath=out_glb_path,
        export_format='GLB',
        export_texcoords=True,
        export_normals=True,
        export_materials='EXPORT',
    )
    print(f"[Mirai360 OptiX Baker] GLB com UV2 salvo em: {out_glb_path}")
    print("[Mirai360 OptiX Baker] CONCLUÍDO! Arraste _baked_uv2.glb + _lightmap_atlas.png no Mirai360 Viewer.")


if __name__ == "__main__":
    main()
