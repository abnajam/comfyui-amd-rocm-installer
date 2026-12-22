#!/bin/bash
set -e

# ==============================================================================
# ComfyUI Interactive Custom Node Installer & Updater
#
# Features:
#   - Interactive checklist of popular ComfyUI custom nodes
#   - Accepts custom GitHub repository URLs on the fly
#   - Clones missing repos or pulls updates for existing ones
#   - Automatically enforces ~/ComfyUI/constraints.txt (and PIP_CONSTRAINT) so
#     custom node dependencies never overwrite ROCm/CUDA PyTorch wheels
#
# Usage:
#   bash install_custom_nodes.sh                  # Interactive menu
#   bash install_custom_nodes.sh --all            # Install/update entire catalog
#   bash install_custom_nodes.sh --url <repo_url> # Install a single repo directly
# ==============================================================================

INSTALL_DIR="${COMFYUI_DIR:-$HOME/ComfyUI}"
NODES_DIR="$INSTALL_DIR/custom_nodes"
VENV_ACTIVATE="$INSTALL_DIR/.venv/bin/activate"
CONSTRAINTS_FILE="$INSTALL_DIR/constraints.txt"

if [ ! -d "$INSTALL_DIR" ]; then
    echo "ERROR: ComfyUI not found at $INSTALL_DIR"
    exit 1
fi

[ -f "$VENV_ACTIVATE" ] && source "$VENV_ACTIVATE"
mkdir -p "$NODES_DIR"

# Auto-generate constraints.txt from active PyTorch stack if missing
if [ ! -f "$CONSTRAINTS_FILE" ] && command -v pip >/dev/null 2>&1; then
    pip freeze | grep -iE '^(torch|torchvision|torchaudio|triton|pytorch-triton-rocm)==' > "$CONSTRAINTS_FILE" || true
fi

CONSTRAINT_ARGS=()
if [ -s "$CONSTRAINTS_FILE" ]; then
    export PIP_CONSTRAINT="$CONSTRAINTS_FILE"
    CONSTRAINT_ARGS=(-c "$CONSTRAINTS_FILE")
    echo "Enforcing PyTorch constraints from $CONSTRAINTS_FILE"
fi

trap 'unset PIP_CONSTRAINT 2>/dev/null || true' EXIT

CATALOG=(
    "ComfyUI-Manager|https://github.com/Comfy-Org/ComfyUI-Manager.git"
    "ComfyUI-KJNodes|https://github.com/kijai/ComfyUI-KJNodes.git"
    "rgthree-comfy|https://github.com/rgthree/rgthree-comfy.git"
    "ComfyUI-Easy-Use|https://github.com/yolain/ComfyUI-Easy-Use.git"
    "ComfyUI-GGUF|https://github.com/city96/ComfyUI-GGUF.git"
    "ComfyUI-Impact-Pack|https://github.com/ltdrdata/ComfyUI-Impact-Pack.git"
    "ComfyUI-ControlNet-Aux|https://github.com/Fannovel16/comfyui_controlnet_aux.git"
    "ComfyUI-IPAdapter-Plus|https://github.com/cubiq/ComfyUI_IPAdapter_plus.git"
    "ComfyUI-UltimateSDUpscale|https://github.com/ssitu/ComfyUI_UltimateSDUpscale.git"
    "ComfyUI-VideoHelperSuite|https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite.git"
    "ComfyUI-WanVideoWrapper|https://github.com/kijai/ComfyUI-WanVideoWrapper.git"
    "ComfyUI-llama-cpp-vlm-amd|https://github.com/abnajam/ComfyUI-llama-cpp_vlm-amd.git"
)

install_one() {
    local url="$1"
    url="${url%/}"
    [[ "$url" != *.git ]] && url="${url}.git"
    local name
    name=$(basename "$url" .git)
    local dest="$NODES_DIR/$name"

    echo "------------------------------------------------------------------------------"
    if [ -d "$dest/.git" ]; then
        echo "Updating $name..."
        git -C "$dest" pull --ff-only || echo "Warning: git pull failed for $name"
    else
        echo "Cloning $name..."
        git clone --depth 1 "$url" "$dest"
    fi

    if [ -f "$dest/requirements.txt" ]; then
        echo "Installing Python dependencies for $name..."
        pip install --upgrade-strategy only-if-needed "${CONSTRAINT_ARGS[@]}" -r "$dest/requirements.txt" ||             echo "Warning: Some packages failed for $name"
    fi

    if [ -f "$dest/install.py" ]; then
        echo "Running install.py for $name..."
        python "$dest/install.py" || echo "Warning: install.py failed for $name"
    fi
    echo "Ready: $name"
}

if [ "$1" == "--all" ]; then
    for entry in "${CATALOG[@]}"; do
        install_one "${entry#*|}"
    done
    exit 0
elif [ "$1" == "--url" ] && [ -n "$2" ]; then
    install_one "$2"
    exit 0
fi

echo "=============================================================================="
echo "ComfyUI Custom Node Installer ($NODES_DIR)"
echo "=============================================================================="
for i in "${!CATALOG[@]}"; do
    label="${CATALOG[$i]%%|*}"
    url="${CATALOG[$i]#*|}"
    folder=$(basename "$url" .git)
    status="[ ]"
    [ -d "$NODES_DIR/$folder" ] && status="[Installed]"
    printf "  %2d) %-28s %s\n" "$((i + 1))" "$label" "$status"
done
echo "   A) Install / Update ALL listed nodes"
echo "   U) Enter a custom GitHub URL"
echo "=============================================================================="
read -r -p "Enter numbers separated by spaces (e.g., 1 2 5), A, or U: " SELECTION </dev/tty

if [[ "${SELECTION^^}" == "A" ]]; then
    for entry in "${CATALOG[@]}"; do
        install_one "${entry#*|}"
    done
elif [[ "${SELECTION^^}" == "U" ]]; then
    read -r -p "Paste GitHub repository URL: " CUSTOM_URL </dev/tty
    [ -n "$CUSTOM_URL" ] && install_one "$CUSTOM_URL"
else
    for num in $SELECTION; do
        if [[ "$num" =~ ^[0-9]+$ ]] && [ "$num" -ge 1 ] && [ "$num" -le "${#CATALOG[@]}" ]; then
            idx=$((num - 1))
            install_one "${CATALOG[$idx]#*|}"
        else
            echo "Skipping invalid choice: $num"
        fi
    done
fi
