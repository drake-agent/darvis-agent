#!/bin/zsh
set -euo pipefail
OCR_HOME="${DARVIS_OCR_HOME:-$HOME/Library/Application Support/Darvis/ocr}"
MODEL="${DARVIS_OCR_MODEL:-mlx-community/PaddleOCR-VL-1.5-bf16}"
mkdir -p "$OCR_HOME" && chmod 700 "$OCR_HOME"
UV="$(command -v uv || true)"
[[ -z "$UV" && -x "$HOME/.local/bin/uv" ]] && UV="$HOME/.local/bin/uv"
if [[ -n "$UV" ]]; then
  [[ -x "$OCR_HOME/venv/bin/python" ]] || "$UV" venv -q -p 3.12 "$OCR_HOME/venv"
  VIRTUAL_ENV="$OCR_HOME/venv" "$UV" pip install -q "mlx-vlm==0.7.4"
else
  [[ -x "$OCR_HOME/venv/bin/python" ]] || python3 -m venv "$OCR_HOME/venv"
  "$OCR_HOME/venv/bin/pip" install -q "mlx-vlm==0.7.4"
fi
HF_HOME="$OCR_HOME/hf" "$OCR_HOME/venv/bin/python" -c "from huggingface_hub import snapshot_download; print(snapshot_download('$MODEL'))"
echo "DARVIS_OCR_SETUP_OK $OCR_HOME"
