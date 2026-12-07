"""Lossless packaging of converted mockup assets (Pillow required).
Run after convert-models.py. Geometry, UVs and texture resolutions stay intact.
Device USD materials are replaced from sidecars by MockupScene; their embedded
texture payloads are therefore redundant. ScannedStone keeps its original maps.
"""
from pathlib import Path
import hashlib, io, json, struct, sys, zipfile
from PIL import Image
root = Path(sys.argv[1] if len(sys.argv)>1 else 'CreativeRoom/MockupAssets')
original_size = sum(p.stat().st_size for p in root.iterdir() if p.is_file())

def digest(data): return hashlib.sha256(data).hexdigest()
def write_usdz(path, members):
    # USDZ requires uncompressed entries with each payload aligned to 64 bytes.
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w', compression=zipfile.ZIP_STORED) as z:
        for name, data in members:
            item = zipfile.ZipInfo(name)
            padding = (-(out.tell()+30+len(name.encode())+4)) % 64
            item.extra = struct.pack('<HH',0x1986,padding)+b'\0'*padding
            z.writestr(item,data)
    path.write_bytes(out.getvalue())

for path in root.glob('*.usdz'):
    if not (root/(path.stem+'-materials.json')).exists(): continue
    with zipfile.ZipFile(path) as z:
        members=[]
        for name in z.namelist():
            data=z.read(name)
            if name.lower().endswith(('.png','.jpg','.jpeg','.webp')):
                image=Image.new('RGB',(1,1),(255,255,255)); b=io.BytesIO()
                image.save(b,format='JPEG' if name.lower().endswith(('.jpg','.jpeg')) else 'WEBP' if name.lower().endswith('.webp') else 'PNG')
                data=b.getvalue()
            members.append((name,data))
    write_usdz(path,members)

# Deduplicate byte-identical sidecar textures; keep references explicit (no symlinks).
canonical={};aliases={}
alias_path=root/'texture-aliases.json'
previous_aliases=json.loads(alias_path.read_text()) if alias_path.exists() else {}
for path in sorted(root.glob('*-texture-*')):
    key=digest(path.read_bytes())
    if key in canonical: aliases[path.name]=canonical[key]
    else: canonical[key]=path.name
for path in root.glob('*-materials.json'):
    data=path.read_text()
    for old,new in aliases.items(): data=data.replace('"'+old+'"','"'+new+'"')
    path.write_text(data)
for name in aliases: (root/name).unlink()
# This extracted alpha atlas has no material reference; other unused maps are retained.
references=''.join(p.read_text() for p in root.glob('*-materials.json'))
unused=root/'iPhone17Pro-texture-1.png'
if unused.exists() and unused.name not in references: unused.unlink()

# Lossless WebP: identical 8-bit samples, original dimensions, alpha and ICC profile.
# Preserve exceptional metadata-bearing PNGs; no color conversion or resizing.
conversions={}
for path in sorted(root.glob('*-texture-*.png')):
    image=Image.open(path)
    if path.read_bytes()[24] != 8 or any(k in image.info for k in ['gamma','srgb','chromaticity']): continue
    out=io.BytesIO()
    image.save(out,format='WEBP',lossless=True,exact=True,method=6,icc_profile=image.info.get('icc_profile',b''))
    encoded=out.getvalue()
    if len(encoded)>=path.stat().st_size*0.95: continue
    decoded=Image.open(io.BytesIO(encoded))
    assert decoded.size==image.size and decoded.convert('RGBA').tobytes()==image.convert('RGBA').tobytes(),path
    dest=path.with_suffix('.webp');dest.write_bytes(encoded)
    conversions[path.name]=dest.name;path.unlink()
for path in root.glob('*-materials.json'):
    data=path.read_text()
    for old,new in conversions.items(): data=data.replace('"'+old+'"','"'+new+'"')
    path.write_text(data)
manifest_path=root/'manifest.json'
manifest=json.loads(manifest_path.read_text())
for item in manifest:
    path=root/item['asset']
    if path.exists():
        item['assetSHA256']=digest(path.read_bytes())
        if path.suffix=='.usdz' and (root/(path.stem+'-materials.json')).exists():
            item['packaging']='Unchanged USD geometry; embedded texture payloads replaced by placeholders. Full-resolution lossless material textures are supplied by sidecars.'
manifest_path.write_text(json.dumps(manifest,indent=2)+'\n')
alias_path.write_text(json.dumps({**previous_aliases,**aliases,**conversions},indent=2)+'\n')
size=sum(p.stat().st_size for p in root.iterdir() if p.is_file())
print(f'Assets: {original_size/1e6:.1f} MB -> {size/1e6:.1f} MB; saved {(original_size-size)/1e6:.1f} MB')
