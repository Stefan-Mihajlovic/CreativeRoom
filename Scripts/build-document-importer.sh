#!/bin/bash
# Build the native helper on each release architecture. Keep both outputs for packaging.
set -euo pipefail
out="${1:?Provide an output folder}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
python="${PYTHON_FOR_IMPORTER:-$(command -v python3)}"
cache="${CREATIVEROOM_BUILD_CACHE:-$HOME/Library/Caches/CreativeRoom-build}/importer"
mkdir -p "$out"
cpu="$(uname -m)"
case "$cpu" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture: $cpu" >&2; exit 1 ;; esac
if [[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    echo "Run this build from a native shell on the target architecture." >&2
    exit 1
fi
stage="$cache/$cpu"
mkdir -p "$stage"
/usr/bin/arch "-$cpu" "$python" -m venv "$stage/venv"
run=(/usr/bin/arch "-$cpu" "$stage/venv/bin/python")
"${run[@]}" -m pip install --only-binary=:all: -r "$repo/Scripts/document-import-requirements.txt" 'PyInstaller==6.22.3'
"${run[@]}" -m PyInstaller --noconfirm --clean --onefile --target-arch "$cpu" \
    --distpath "$out" --workpath "$stage/work" --specpath "$stage" \
    --name "document-import-$cpu" --collect-all pypdfium2_raw --collect-data pypdfium2 \
    --copy-metadata pillow --copy-metadata lxml --copy-metadata pypdfium2 \
    --add-data "$repo/CreativeRoom/DocumentImporter/paginate_word.applescript:." \
    --add-data "$("${run[@]}" -c 'import sysconfig;print(sysconfig.get_path("stdlib"))')/LICENSE.txt:licenses/python" \
    "$repo/CreativeRoom/DocumentImporter/import_document.py"
"$out/document-import-$cpu" --help >/dev/null
