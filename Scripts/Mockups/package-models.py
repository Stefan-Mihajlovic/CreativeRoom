"""Losslessly compress USDZ resources in a built app, never in the source tree.
Uses only macOS tools. Decode and byte-compare before removing a bundled original.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
for source in sorted(root.glob('*.usdz')):
    packed = source.with_suffix('.usdz.lzfse')
    subprocess.run(['/usr/bin/compression_tool', '-encode', '-a', 'lzfse', '-i', str(source), '-o', str(packed)], check=True)
    with tempfile.TemporaryDirectory(prefix='creativeroom-model-') as tmp:
        decoded = Path(tmp) / source.name
        subprocess.run(['/usr/bin/compression_tool', '-decode', '-a', 'lzfse', '-i', str(packed), '-o', str(decoded)], check=True)
        assert source.read_bytes() == decoded.read_bytes(), f'Lossless verification failed: {source.name}'
    if packed.stat().st_size >= source.stat().st_size:
        packed.unlink()
    else:
        print(f'{source.name}: {source.stat().st_size} -> {packed.stat().st_size} bytes (verified identical)')
        source.unlink()
