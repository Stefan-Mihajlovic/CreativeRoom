"""Blender: --background --python convert-environment.py -- /path/to/boulder.gltf
Source: https://polyhaven.com/a/boulder_01 (Rico Cilliers, CC0).
Download the glTF 2K package with its bin and texture dependencies first.
"""
import bpy,math,sys
from pathlib import Path
source = Path(sys.argv[sys.argv.index('--')+1])
destination = Path(__file__).resolve().parents[2]/'CreativeRoom/MockupAssets/ScannedStone.usdz' 
from mathutils import Matrix,Vector
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=str(source))
meshes=[o for o in bpy.context.scene.objects if o.type=='MESH']
for o in meshes:
 world=o.matrix_world.copy()
 for v in o.data.vertices:v.co=Matrix.Rotation(-math.pi/2,4,'X')@world@v.co
 o.matrix_world=Matrix.Identity(4)
lo=Vector(tuple(min(v.co[i] for o in meshes for v in o.data.vertices) for i in range(3)));hi=Vector(tuple(max(v.co[i] for o in meshes for v in o.data.vertices) for i in range(3)))
for o in meshes:
 for v in o.data.vertices:v.co=(v.co-(lo+hi)/2)*(5/max(hi-lo))
 o.name='ScannedStone'
bpy.ops.wm.usd_export(filepath=str(destination),export_textures_mode='NEW',export_materials=True,generate_preview_surface=True)
