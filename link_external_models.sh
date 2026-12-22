#!/bin/bash
set -e

# ==============================================================================
# ComfyUI External Model Paths Generator (extra_model_paths.yaml)
#
# Use this if you want to link an existing Windows/NTFS or secondary drive's
# ComfyUI models folder without duplicating gigabytes of checkpoints/LLMs.
#
# Usage:
#   bash link_external_models.sh "/mnt/data/comfy_models"
# ==============================================================================

INSTALL_DIR="${COMFYUI_DIR:-$HOME/ComfyUI}"
EXTERNAL_ROOT="$1"

if [ -z "$EXTERNAL_ROOT" ]; then
    read -r -p "Enter full path to external models root folder: " EXTERNAL_ROOT </dev/tty
fi

EXTERNAL_ROOT="${EXTERNAL_ROOT%/}"

if [ ! -d "$EXTERNAL_ROOT" ]; then
    echo "ERROR: Directory does not exist: $EXTERNAL_ROOT"
    exit 1
fi

YAML_FILE="$INSTALL_DIR/extra_model_paths.yaml"

cat << EOF > "$YAML_FILE"
external_shared_models:
    base_path: ${EXTERNAL_ROOT}/
    checkpoints: checkpoints/
    clip: clip/
    clip_vision: clip_vision/
    configs: configs/
    controlnet: controlnet/
    embeddings: embeddings/
    loras: loras/
    upscale_models: upscale_models/
    vae: vae/
    unet: unet/
    text_encoders: text_encoders/
    LLM: LLM/
    insightface: insightface/
EOF

echo "Created $YAML_FILE pointing to $EXTERNAL_ROOT"
