#!/usr/bin/env bash
# Sets up the M11 Qwen3-ASR tool outside the repo:
#   $QWEN_HOME (default ~/.local/share/meetingcapture/qwen)/venv  Python 3.12 + the hashed lock
#   $QWEN_HOME/hf                                                  the model, one pinned revision (~2.3 GB)
# Needs uv. Downloads from PyPI and Hugging Face once; transcribing is offline after that.
#   setup.sh [--model-from <existing HF_HOME>]   copy the model from a cache that has it, instead of downloading
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
Q=${QWEN_HOME:-$HOME/.local/share/meetingcapture/qwen}
REPO=mlx-community/Qwen3-ASR-1.7B-8bit
REV=a8379a2e2f9e313c9292cdf1af4055ab56d50d55
FROM=""
[ "${1:-}" = "--model-from" ] && FROM=${2:?}
command -v uv >/dev/null || { echo "uv is needed: https://docs.astral.sh/uv/" >&2; exit 1; }
mkdir -p "$Q"
export HF_HOME="$Q/hf" HF_HUB_DISABLE_TELEMETRY=1 DO_NOT_TRACK=1
if [ ! -x "$Q/venv/bin/python" ]; then
  uv venv --python 3.12 "$Q/venv"
fi
uv pip install --python "$Q/venv/bin/python" --require-hashes -r "$HERE/requirements.lock"
SNAP="$HF_HOME/hub/models--${REPO//\//--}/snapshots/$REV"
if [ ! -f "$SNAP/config.json" ]; then
  if [ -n "$FROM" ]; then
    SRC="$FROM/hub/models--${REPO//\//--}"
    [ -f "$SRC/snapshots/$REV/config.json" ] || { echo "no $REPO@$REV under $FROM" >&2; exit 1; }
    # only this revision's files, links followed (the source may link into its own blob store)
    mkdir -p "$(dirname "$SNAP")" && cp -RL "$SRC/snapshots/$REV" "$SNAP"
  else
    "$Q/venv/bin/python" -I -c "from huggingface_hub import snapshot_download as d; d('$REPO', revision='$REV')"
  fi
fi
# the weights must be the exact file the lab scored (its sha256 is also its Hugging Face blob name)
WANT=bf304b009cc7eca79283056f787b44c952d24ac22cec787b39732bba3c23c13c
GOT=$(shasum -a 256 "$SNAP/model.safetensors" | cut -d' ' -f1)
[ "$GOT" = "$WANT" ] || { echo "model.safetensors has sha256 $GOT, expected $WANT" >&2; exit 1; }
QWEN_HOME="$Q" "$Q/venv/bin/python" -I -c "
import sys; sys.path.insert(0, '$HERE')
from qwenasr import model; model.load(); print('ready:', model.snapshot())"
