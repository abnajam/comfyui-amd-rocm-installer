#!/bin/bash
set -e

# ==============================================================================
# ComfyUI Resumable Model Downloader (with Batch .txt Support & Disk Guard)
#
# Usage:
#   bash download_comfyui_models.sh                         # Interactive menu
#   bash download_comfyui_models.sh --batch urls.txt        # Batch download from file
#   bash download_comfyui_models.sh --url <url> --dir vae   # Single file download
#
# Batch file format (one entry per line, # comments allowed):
#   checkpoints | https://huggingface.co/.../model.safetensors
#   LLM         | https://huggingface.co/.../Qwen3-4B.gguf | custom_name.gguf
# ==============================================================================

INSTALL_DIR="${COMFYUI_DIR:-$HOME/ComfyUI}"
MODELS_DIR="$INSTALL_DIR/models"

mkdir -p "$MODELS_DIR"/{checkpoints,unet,loras,vae,clip,text_encoders,controlnet,upscale_models,embeddings,LLM}

check_space() {
    local free_gb
    free_gb=$(df -BG "$MODELS_DIR" | awk 'NR==2 {gsub("G","",$4); print $4}')
    echo "Free space on target drive: ${free_gb} GB"
    if [ "${free_gb:-0}" -lt 8 ]; then
        echo "WARNING: Under 8 GB free space remaining!"
        read -r -p "Continue download anyway? [y/N]: " ANS </dev/tty
        [[ "${ANS,,}" != "y" ]] && exit 1
    fi
}

fetch_model() {
    local subfolder="$1"
    local url="$2"
    local custom_name="$3"
    local target_dir="$MODELS_DIR/$subfolder"

    mkdir -p "$target_dir"
    local filename="$custom_name"
    [ -z "$filename" ] && filename=$(basename "${url%%\?*}")

    check_space
    echo "Downloading: $filename -> models/$subfolder/"

    local headers=()
    [ -n "$HF_TOKEN" ] && headers=(--header="Authorization: Bearer $HF_TOKEN")

    wget -c --show-progress "${headers[@]}" -O "$target_dir/$filename" "$url"
    echo "Completed: $target_dir/$filename"
}

process_batch_file() {
    local file="$1"
    if [ ! -f "$file" ]; then
        echo "ERROR: Batch file not found: $file"
        exit 1
    fi
    while IFS='|' read -r raw_dir raw_url raw_name; do
        dir=$(echo "$raw_dir" | xargs)
        url=$(echo "$raw_url" | xargs)
        name=$(echo "$raw_name" | xargs)
        [[ -z "$dir" || "$dir" == \#* || -z "$url" ]] && continue
        fetch_model "$dir" "$url" "$name"
    done < "$file"
}

if [ "$1" == "--batch" ] && [ -n "$2" ]; then
    process_batch_file "$2"
    exit 0
elif [ "$1" == "--url" ] && [ -n "$2" ]; then
    SUBFOLDER="checkpoints"
    OUT_FILE=""
    URL="$2"
    shift 2
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dir)  SUBFOLDER="$2"; shift 2 ;;
            --name) OUT_FILE="$2"; shift 2 ;;
            *) shift ;;
        esac
    done
    fetch_model "$SUBFOLDER" "$URL" "$OUT_FILE"
    exit 0
fi

echo "=============================================================================="
echo "ComfyUI Resumable Model Downloader ($MODELS_DIR)"
check_space
echo "=============================================================================="
echo "  1) SDXL Base 1.0 (fp16, ~6.9 GB)               -> checkpoints"
echo "  2) SDXL VAE fp16-fix (~335 MB)                 -> vae"
echo "  3) FLUX.1-dev Q4_K_S GGUF (~6.8 GB)            -> unet"
echo "  4) Qwen3-4B Instruct Q4_K_M GGUF (~2.5 GB)     -> LLM"
echo "  5) RealESRGAN x4 Upscaler (~67 MB)             -> upscale_models"
echo "  6) Paste a custom Hugging Face / direct URL"
echo "  7) Import from a batch .txt file"
echo "=============================================================================="
read -r -p "Select option [1-7]: " OPT </dev/tty

case "$OPT" in
    1) fetch_model "checkpoints" "https://huggingface.co/stabilityai/stable-diffusion-xl-base-1.0/resolve/main/sd_xl_base_1.0.safetensors" "" ;;
    2) fetch_model "vae" "https://huggingface.co/madebyollin/sdxl-vae-fp16-fix/resolve/main/sdxl_vae.safetensors" "sdxl_vae_fp16_fix.safetensors" ;;
    3) fetch_model "unet" "https://huggingface.co/city96/FLUX.1-dev-gguf/resolve/main/flux1-dev-Q4_K_S.gguf" "" ;;
    4) fetch_model "LLM" "https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf" "" ;;
    5) fetch_model "upscale_models" "https://huggingface.co/ai-forever/Real-ESRGAN/resolve/main/RealESRGAN_x4.pth" "" ;;
    6)
        read -r -p "Direct URL: " USER_URL </dev/tty
        echo "Subfolders: checkpoints | unet | loras | vae | clip | text_encoders | controlnet | upscale_models | LLM"
        read -r -p "Target subfolder [checkpoints]: " USER_DIR </dev/tty
        read -r -p "Optional filename (Enter for default): " USER_NAME </dev/tty
        fetch_model "${USER_DIR:-checkpoints}" "$USER_URL" "$USER_NAME"
        ;;
    7)
        read -r -p "Path to .txt batch file: " BATCH_PATH </dev/tty
        process_batch_file "$BATCH_PATH"
        ;;
    *)
        echo "Invalid selection."
        exit 1
        ;;
esac
