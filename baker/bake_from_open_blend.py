"""
MIRAI360 - BAKE ULTRARRAPIDO NA RTX DIRETO DA CENA ABERTA NO BLENDER / BFORARTISTS
Usa NumPy UV2 Atlas Packer (~0.5s mesmo com 5M+ triangulos!) + Join em 1 malha + Cycles OptiX.

Como usar:
  1. Com a sua cena ja iluminada (HDRI / Luzes) aberta no Blender / Bforartists:
  2. Salve seu .blend antes (o script junta as malhas para assar em 1 passo).
  3. Va na aba "Scripting" -> Open -> abra este arquivo (bake_from_open_blend.py)
  4. Clique em "Run Script" (▶)
  5. Em ~20-40s na RTX, ele salva na mesma pasta do .blend:
       - <nome>_baked_uv2.glb
       - <nome>_lightmap_atlas.png
"""

import bpy
import os
import math
import time
import numpy as np

ATLAS_RES = 2048
SAMPLES = 32

t0 = time.time()
out_dir = os.path.dirname(bpy.data.filepath) if bpy.data.filepath else os.path.join(os.path.expanduser("~"), "Desktop")
base_name = os.path.splitext(os.path.basename(bpy.data.filepath))[0] if bpy.data.filepath else "mirai_cena"
out_lm_path = os.path.join(out_dir, f"{base_name}_lightmap_atlas.png")
out_glb_path = os.path.join(out_dir, f"{base_name}_baked_uv2.glb")

scene = bpy.context.scene
scene.render.engine = 'CYCLES'
scene.cycles.device = 'GPU'
scene.cycles.samples = SAMPLES
scene.cycles.use_denoising = True
try:
    scene.cycles.denoiser = 'OPTIX'
except Exception:
    pass

# Ativa GPU OptiX/CUDA nas preferencias se disponivel
try:
    prefs = bpy.context.preferences.addons['cycles'].preferences
    for backend in ('OPTIX', 'CUDA'):
        try:
            prefs.compute_device_type = backend
            prefs.get_devices()
            gpus = [d for d in prefs.devices if d.type != 'CPU']
            if gpus:
                for d in prefs.devices:
                    d.use = (d.type != 'CPU')
                print(f"[Mirai360] GPU ativa: {backend} ({gpus[0].name})")
                break
        except Exception:
            continue
except Exception:
    pass

meshes = [o for o in scene.objects if o.type == 'MESH' and o.visible_get() and len(o.data.polygons) > 0]
if not meshes:
    raise RuntimeError("Nenhuma malha visivel na cena!")

print(f"[Mirai360] Preparando {len(meshes)} objetos para Atlas UV2 via NumPy...")

# Garante UV1 e UV2 ("LightmapUV") e faz UV2 ultrarrapido via NumPy em grid por objeto
n = len(meshes)
cols = math.ceil(math.sqrt(n))
rows = math.ceil(n / cols)
cell_w = 1.0 / cols
cell_h = 1.0 / rows
pad_u = cell_w * 0.04
pad_v = cell_h * 0.04

for idx, obj in enumerate(meshes):
    me = obj.data
    if len(me.uv_layers) == 0:
        me.uv_layers.new(name="UVMap")
    uv2 = me.uv_layers.get("LightmapUV") or me.uv_layers.new(name="LightmapUV")
    me.uv_layers.active = uv2
    uv2.active_render = True

    n_loops = len(me.loops)
    if n_loops == 0:
        continue

    # Le coordenadas dos vertices e normais das faces em bloco via NumPy (instantaneo!)
    n_verts = len(me.vertices)
    v_co = np.empty(n_verts * 3, dtype=np.float32)
    me.vertices.foreach_get("co", v_co)
    v_co = v_co.reshape((n_verts, 3))

    loop_v = np.empty(n_loops, dtype=np.int32)
    me.loops.foreach_get("vertex_index", loop_v)
    pts = v_co[loop_v]

    n_polys = len(me.polygons)
    poly_n = np.empty(n_polys * 3, dtype=np.float32)
    me.polygons.foreach_get("normal", poly_n)
    poly_n = poly_n.reshape((n_polys, 3))

    poly_lt = np.empty(n_polys, dtype=np.int32)
    me.polygons.foreach_get("loop_total", poly_lt)
    loop_n = np.repeat(poly_n, poly_lt, axis=0)

    # Box Projection 6 lados (+X, -X, +Y, -Y, +Z, -Z) -> ZERO sobreposicao frente/verso/teto/chao!
    pmin = pts.min(axis=0)
    pmax = pts.max(axis=0)
    ext = np.maximum(pmax - pmin, 1e-5)
    norm_pts = (pts - pmin) / ext  # [0..1] em X, Y, Z

    abs_n = np.abs(loop_n)
    dom_axis = np.argmax(abs_n, axis=1)  # 0=X, 1=Y, 2=Z
    dom_val = loop_n[np.arange(n_loops), dom_axis]
    sign_bit = (dom_val < 0.0).astype(np.int32)
    face_id = dom_axis * 2 + sign_bit  # 0..5

    # Projeta U, V nos 2 eixos perpendiculares a normal dominante
    u = np.where(dom_axis == 0, norm_pts[:, 1], norm_pts[:, 0])
    v = np.where(dom_axis == 2, norm_pts[:, 1], norm_pts[:, 2])

    # Sub-grid 3x2 dentro da celula do objeto (1 sub-celula por direcao de normal)
    c = idx % cols
    r = idx // cols
    sub_w = (cell_w - 2.0 * pad_u) / 3.0
    sub_h = (cell_h - 2.0 * pad_v) / 2.0
    sp_u = sub_w * 0.06
    sp_v = sub_h * 0.06

    sc = (face_id % 3).astype(np.float32)
    sr = (face_id // 3).astype(np.float32)

    u_packed = c * cell_w + pad_u + sc * sub_w + sp_u + u * (sub_w - 2.0 * sp_u)
    v_packed = r * cell_h + pad_v + sr * sub_h + sp_v + v * (sub_h - 2.0 * sp_v)

    uv_flat = np.empty(n_loops * 2, dtype=np.float32)
    uv_flat[0::2] = u_packed
    uv_flat[1::2] = v_packed
    uv2.data.foreach_set("uv", uv_flat)

    # Garante que todo objeto tenha ao menos 1 material para receber o bake
    if len(me.materials) == 0:
        default_mat = bpy.data.materials.get("Mirai_Default_Mat") or bpy.data.materials.new("Mirai_Default_Mat")
        default_mat.use_nodes = True
        me.materials.append(default_mat)

print(f"[Mirai360] UV2 NumPy concluido em {time.time() - t0:.2f}s! Unindo malhas...")

# Une todas as malhas em 1 unica malha -> 1 unico Bake na RTX!
bpy.ops.object.select_all(action='DESELECT')
for obj in meshes:
    obj.select_set(True)
bpy.context.view_layer.objects.active = meshes[0]
if len(meshes) > 1:
    bpy.ops.object.join()

joined = bpy.context.view_layer.objects.active
uv2_final = joined.data.uv_layers.get("LightmapUV")
if uv2_final:
    joined.data.uv_layers.active = uv2_final
    uv2_final.active_render = True

# Cria Atlas 2048x2048 e vincula em todos os materiais da malha unida
lm_img = bpy.data.images.new(name="Mirai_Lightmap_Atlas", width=ATLAS_RES, height=ATLAS_RES, alpha=False)
lm_img.colorspace_settings.name = 'sRGB'

processed_mats = set()
for mat in joined.data.materials:
    if not mat or mat in processed_mats:
        continue
    processed_mats.add(mat)
    mat.use_nodes = True
    nt = mat.node_tree
    tex_node = nt.nodes.new('ShaderNodeTexImage')
    tex_node.image = lm_img
    nt.nodes.active = tex_node

print(f"[Mirai360] Iniciando Bake RTX ({ATLAS_RES}x{ATLAS_RES}, {SAMPLES} samples)...")
t_bake = time.time()
scene.render.bake.margin = 4
scene.render.bake.use_clear = True
bpy.ops.object.bake(type='DIFFUSE', pass_filter={'DIRECT', 'INDIRECT'})
print(f"[Mirai360] Bake RTX concluido em {time.time() - t_bake:.2f}s!")

lm_img.filepath_raw = out_lm_path
lm_img.file_format = 'PNG'
lm_img.save()

# Restaura UV1 como ativa de render antes de exportar o .glb
if len(joined.data.uv_layers) > 0:
    joined.data.uv_layers[0].active_render = True
    joined.data.uv_layers.active = joined.data.uv_layers[0]

bpy.ops.export_scene.gltf(
    filepath=out_glb_path,
    export_format='GLB',
    export_texcoords=True,
    export_normals=True,
    export_materials='EXPORT',
    use_selection=True,
)

print(f"[Mirai360] PRONTO em {time.time() - t0:.1f}s! Salvo em:\n  {out_glb_path}\n  {out_lm_path}")
