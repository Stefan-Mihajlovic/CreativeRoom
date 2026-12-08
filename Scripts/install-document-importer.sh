#!/bin/bash
# Install dependencies for the local editable-document preview.
set -euo pipefail
runtime="$HOME/Library/Application Support/CreativeRoom/Converters/document-python"
python3 -m venv "$runtime"
"$runtime/bin/python" -m pip install -r "$(dirname "$0")/document-import-requirements.txt"
