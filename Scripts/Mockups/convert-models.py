import bpy,sys,math,os,json,struct,re,subprocess
from mathutils import Matrix,Vector
# Run with Blender 5.2: blender -b --python Scripts/Mockups/convert-models.py -- SOURCE_DIR OUTPUT_DIR
args=sys.argv[sys.argv.index('--')+1:]
if len(args)!=2: raise SystemExit('Expected SOURCE_DIR OUTPUT_DIR')
src,out=args
os.makedirs(out,exist_ok=True)
configs=[('apple_iphone_15_pro_max_black(2).glb','iPhone15Pro','pIJKfZsazmcpEiU',math.pi),('iphone_17_pro.glb','iPhone17Pro','OLED',math.pi),('iphone_17_pro_max.glb','iPhone17ProMax','screen.001',math.pi/2)]
configs += [('ipad-mini.glb','iPadMini6','Screen',math.pi),('macbook-16.glb','MacBookPro16','sfCQkHOWyrsLmor',0),('macbook-13.glb','MacBookPro13','Material.002',0)]
configs += [('macbook-neo.glb','MacBookNeo','LCD',0),('galaxy-s26.glb','GalaxyS26Ultra','Material_173',0),('imac.glb','iMac2021','Screen',-math.pi/2),('display-xdr.glb','ProDisplayXDR','CRScreen',-math.pi/2),('iphone-duo.glb','iPhoneDuo','CRScreen',0)]
if os.environ.get('MOCKUP_MODELS'): configs=[c for c in configs if c[1] in os.environ['MOCKUP_MODELS'].split(',')]
for file,key,screen,yaw in configs:
 bpy.ops.wm.read_factory_settings(use_empty=True)
 bpy.ops.import_scene.gltf(filepath=src+'/'+file)
 meshes=[o for o in bpy.context.scene.objects if o.type=='MESH']
 if key=='iPhoneDuo':
  assembly=bpy.data.objects['iphone-duo.001']
  keep=set(assembly.children_recursive)
  base=Matrix.Rotation(math.pi/2,4,'Y')@assembly.matrix_world.inverted()
  matrices={o:base@o.matrix_world for o in keep if o.type=='MESH'}
  for o in list(meshes):
   if o not in keep: bpy.data.objects.remove(o,do_unlink=True)
  meshes=[o for o in meshes if o in keep]
  for o in meshes:
   # Bake the evaluated fold before removing its armature.
   evaluated=o.evaluated_get(bpy.context.evaluated_depsgraph_get())
   o.data=bpy.data.meshes.new_from_object(evaluated)
   o.modifiers.clear(); o.parent=None; o.matrix_world=matrices[o]
   if o.name in ['screen-foldable.001','screen.001']:
    for i,m in enumerate(o.data.materials):
     if m.name=='screen':
      copy=m.copy();copy.name='CRScreen' if o.name=='screen-foldable.001' else 'CRScreenOuter';o.data.materials[i]=copy
 if key=='ProDisplayXDR':
  for o in list(meshes):
   if any(m.name in ['Control','Cable'] for m in o.data.materials):
    bpy.data.objects.remove(o,do_unlink=True); meshes.remove(o)
  # Screen panel measured from the imported display's front plane; the original
  # atlas combines housing and glass, so artwork uses a dedicated inset surface.
  mesh=bpy.data.meshes.new('Display artwork')
  mesh.from_pydata([(-0.0988,-0.892,0.491),(-0.0988,0.892,0.491),(-0.0988,0.892,1.499),(-0.0988,-0.892,1.499)],[],[(0,1,2,3)])
  o=bpy.data.objects.new('Display artwork',mesh);bpy.context.collection.objects.link(o)
  m=bpy.data.materials.new('CRScreen');mesh.materials.append(m);meshes.append(o)
 # A material slot can share a mesh with the keyboard or chassis. Separate first
 # so planar artwork UVs never overwrite another part's texture coordinates.
 if key in ['MacBookNeo','iPhoneDuo']:
  bpy.ops.object.select_all(action='DESELECT')
  for o in meshes:o.select_set(True)
  bpy.context.view_layer.objects.active=meshes[0]
  bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT')
  bpy.ops.mesh.separate(type='MATERIAL');bpy.ops.object.mode_set(mode='OBJECT')
  meshes=[o for o in bpy.context.scene.objects if o.type=='MESH']
 if key=='MacBookPro13':
  hinge=Vector((0,0.106,0.009))
  opened=Matrix.Translation(hinge)@Matrix.Rotation(math.radians(-110),4,'X')@Matrix.Translation(-hinge)
  for o in meshes:
   if o.name in ['Object_4','Object_5','Object_6','Object_7','Object_8','Object_9','Object_12']:
    world=opened@o.matrix_world; o.parent=None; o.matrix_world=world
 # Bake glTF Y-up -> Blender Z-up back into a consistent studio Y-up, front +Z.
 orient=Matrix.Identity(4) if key=='iPhoneDuo' else Matrix.Rotation(yaw,4,'Y')@Matrix.Rotation(-math.pi/2,4,'X')
 for o in meshes:
  world=orient@o.matrix_world
  o.parent=None; o.matrix_world=world
 bpy.context.view_layer.update()
 pts=[o.matrix_world@Vector(c) for o in meshes for c in o.bound_box]
 lo=Vector([min(v[i] for v in pts) for i in range(3)]); hi=Vector([max(v[i] for v in pts) for i in range(3)])
 center=(lo+hi)/2; scale=(7.2/(hi.x-lo.x) if key.startswith('Mac') or key in ['iMac2021','ProDisplayXDR','iPhoneDuo'] else 5.4/(hi.y-lo.y))
 for o in meshes:
  o.data.transform(Matrix.Scale(scale,4)@Matrix.Translation(-center)@o.matrix_world)
  o.matrix_world=Matrix.Identity(4)
  for m in o.data.materials:
   if m.name in [screen,'CRScreenOuter'] and any(o.data.materials[p.material_index]==m for p in o.data.polygons):
    if m.name!='CRScreenOuter':m.name='CRScreen'
    # Screen's planar projection is independent of imported atlas UVs.
    uv=o.data.uv_layers.active or o.data.uv_layers.new()
    mn=Vector([min(v.co[i] for v in o.data.vertices) for i in range(3)]); mx=Vector([max(v.co[i] for v in o.data.vertices) for i in range(3)])
    for p in o.data.polygons:
     for li in p.loop_indices:
      v=o.data.vertices[o.data.loops[li].vertex_index].co
      u=(v.x-mn.x)/(mx.x-mn.x)
      uv.data[li].uv=(1-u if m.name=='CRScreenOuter' else u,(v.y-mn.y)/(mx.y-mn.y))
    print('SCREEN',key,tuple(mn),tuple(mx))
 # The Neo keycaps contain coincident surfaces with conflicting atlas islands.
 # Project the keyboard atlas consistently across the modeled keybed, then use
 # independent triangle vertices for reliable SceneKit USD interpolation.
 if key=='MacBookNeo':
  import bmesh
  for o in meshes:
   if any(m.name=='Keycap' for m in o.data.materials):
    mn=Vector([min(v.co[i] for v in o.data.vertices) for i in range(3)])
    mx=Vector([max(v.co[i] for v in o.data.vertices) for i in range(3)])
    uv=o.data.uv_layers.active
    for loop in o.data.loops:
     p=o.data.vertices[loop.vertex_index].co
     uv.data[loop.index].uv=((p.x-mn.x)/(mx.x-mn.x),(mx.z-p.z)/(mx.z-mn.z))
    bm=bmesh.new();bm.from_mesh(o.data)
    bmesh.ops.remove_doubles(bm,verts=list(bm.verts),dist=0.00001)
    bmesh.ops.recalc_face_normals(bm,faces=list(bm.faces))
    bmesh.ops.triangulate(bm,faces=list(bm.faces))
    bmesh.ops.split_edges(bm,edges=list(bm.edges))
    bm.to_mesh(o.data);bm.free();o.data.update()
 # Remove empties/cameras from imported hierarchy; meshes are already baked.
 for o in list(bpy.context.scene.objects):
  if o.type!='MESH':bpy.data.objects.remove(o,do_unlink=True)
 bpy.ops.wm.usd_export(filepath=out+'/'+key+'.usdc',export_materials=True,export_textures_mode='NEW',generate_preview_surface=True,export_animation=False)
 from pxr import Usd,UsdGeom,UsdUtils
 stage=Usd.Stage.Open(out+'/'+key+'.usdc'); UsdGeom.SetStageUpAxis(stage,UsdGeom.Tokens.y); stage.GetRootLayer().Save()
 if key=='MacBookNeo':
  for prim in stage.Traverse():
   if not prim.IsA(UsdGeom.Mesh):continue
   mesh=UsdGeom.Mesh(prim);points=mesh.GetPointsAttr().Get();indices=mesh.GetFaceVertexIndicesAttr().Get()
   if len(points)!=len(indices):continue
   for pv in UsdGeom.PrimvarsAPI(prim).GetPrimvars():
    if pv.GetInterpolation()!=UsdGeom.Tokens.faceVarying:continue
    values=pv.ComputeFlattened()
    if values is None or len(values)!=len(indices):continue
    vertex_values=type(values)(len(points))
    for i,vertex in enumerate(indices):vertex_values[vertex]=values[i]
    pv.Set(vertex_values);pv.BlockIndices();pv.SetInterpolation(UsdGeom.Tokens.vertex)
   normals=mesh.GetNormalsAttr().Get()
   if normals is not None and mesh.GetNormalsInterpolation()==UsdGeom.Tokens.faceVarying:
    vertex_normals=type(normals)(len(points))
    for i,vertex in enumerate(indices):vertex_normals[vertex]=normals[i]
    mesh.GetNormalsAttr().Set(vertex_normals);mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
  stage.GetRootLayer().Save()
 UsdUtils.CreateNewUsdzPackage(out+'/'+key+'.usdc',out+'/'+key+'.usdz')
 raw=open(src+'/'+file,'rb').read()
 gltf=json.loads(raw[20:20+struct.unpack_from('<I',raw,12)[0]])
 alpha={m['name'].replace('.','_'):m.get('pbrMetallicRoughness',{}).get('baseColorFactor',[1,1,1,1])[3] for m in gltf['materials'] if m.get('alphaMode')=='BLEND'}
 with open(out+'/'+key+'-opacity.json','w') as f: json.dump(alpha,f,indent=2)
 # Preserve glTF PBR values explicitly: USD Preview Surface import drops factors on macOS.
 binary_offset=20+struct.unpack_from('<I',raw,12)[0]
 binary=raw[binary_offset+8:]
 textures={}
 for i,t in enumerate(gltf.get('textures',[])):
  img=gltf['images'][t.get('source',t.get('extensions',{}).get('EXT_texture_webp',{}).get('source'))]; v=gltf['bufferViews'][img['bufferView']]
  ext={'image/png':'png','image/webp':'webp'}.get(img.get('mimeType'),'jpg')
  name=key+'-texture-'+str(i)+'.'+ext
  with open(out+'/'+name,'wb') as f:f.write(binary[v.get('byteOffset',0):v.get('byteOffset',0)+v['byteLength']])
  if ext=='webp':
   target=key+'-texture-'+str(i)+'.png'
   subprocess.run(['/usr/bin/sips','-s','format','png',out+'/'+name,'--out',out+'/'+target],check=True,capture_output=True)
   name=target
  textures[i]=name
 materials={}
 for m in gltf['materials']:
  name=re.sub('[^A-Za-z0-9_]','_',m['name'])
  if m['name']==screen:name='CRScreen'
  pbr=m.get('pbrMetallicRoughness',{})
  item={'color':pbr.get('baseColorFactor',[1,1,1,1]),'metal':pbr.get('metallicFactor',1),'rough':pbr.get('roughnessFactor',1),'alpha':m.get('alphaMode','OPAQUE'),'emission':m.get('emissiveFactor',[0,0,0])}
  for prop,source in [('base',pbr.get('baseColorTexture')),('metalRough',pbr.get('metallicRoughnessTexture')),('normal',m.get('normalTexture')),('occlusion',m.get('occlusionTexture')),('emissive',m.get('emissiveTexture'))]:
   if source:item[prop]={'file':textures[source['index']],'uv':source.get('texCoord',0),'strength':source.get('scale',1),'transform':source.get('extensions',{}).get('KHR_texture_transform')}
  materials[name]=item
 with open(out+'/'+key+'-materials.json','w') as f:json.dump(materials,f,indent=2)
 print('EXPORTED',key)
