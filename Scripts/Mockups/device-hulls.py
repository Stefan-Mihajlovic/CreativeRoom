"""Build lightweight support hulls from the shipped USDZ geometry.
Run: blender -b --python Scripts/Mockups/device-hulls.py -- CreativeRoom/MockupAssets
The sampled hull is used for contact and framing, never for visible geometry.
"""
import json
import sys
from pathlib import Path

import bmesh
from pxr import Usd, UsdGeom

assets = Path(sys.argv[sys.argv.index("--") + 1])
hulls = {}
for spec in sorted(assets.glob("*-materials.json")):
    name = spec.name.removesuffix("-materials.json")
    stage = Usd.Stage.Open(str(assets / (name + ".usdz")))
    xforms = UsdGeom.XformCache()
    points = set()
    for prim in stage.Traverse():
        if prim.IsA(UsdGeom.Mesh):
            matrix = xforms.GetLocalToWorldTransform(prim)
            for vertex in UsdGeom.Mesh(prim).GetPointsAttr().Get():
                points.add(tuple(round(v, 3) for v in matrix.Transform(vertex)))
    mesh = bmesh.new()
    for position in sorted(points):
        mesh.verts.new(position)
    surface = bmesh.ops.convex_hull(mesh, input=list(mesh.verts))["geom"]
    hulls[name] = sorted([list(round(x, 3) for x in v.co) for v in surface if isinstance(v, bmesh.types.BMVert)])
    mesh.free()
    print(name, len(hulls[name]))
(assets / "device-hulls.json").write_text(json.dumps(hulls, separators=(",", ":")) + "\n")
