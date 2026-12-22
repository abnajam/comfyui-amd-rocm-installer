#!/bin/bash
set -e

# ==============================================================================
# ComfyUI Zero-Touch Automated Installer & Updater (Linux Mint / Ubuntu)
#
# Features:
#   - Resolves & displays actual commercial GPU names (e.g., RX 6700 XT, RTX 3080)
#   - 100% non-interactive apt/driver setup (fresh OS ready)
#   - Auto-detects NVIDIA (with driver-matched CUDA 13.x / 12.6 tag), AMD (exact gfx), or CPU
#   - Uses native system Python (e.g., Python 3.14) and isolates AMD/CUDA wheel indexes
#   - Locks torch/torchvision/torchaudio/triton via constraints.txt so node deps never overwrite GPU wheels
#   - Auto-reboots & auto-resumes via one-shot systemd service if drivers/groups change
#   - Live parallel custom node cloning/updating + [N/Total] dependency progress & failure summary
#   - Skips llama-cpp-python build if already functional (unless --rebuild-llama)
#   - Auto-tunes VRAM flags, compile jobs, launch script, Start Menu, & Desktop icon
#
# Usage:
#   bash install_or_update_comfyui.sh                     # Full zero-touch auto
#   bash install_or_update_comfyui.sh --no-auto-reboot    # Prompt instead of rebooting
#   bash install_or_update_comfyui.sh --gpu amd|nvidia|cpu
#   bash install_or_update_comfyui.sh --arch gfxXXXX
#   bash install_or_update_comfyui.sh --cuda cu132|cu130|cu126
#   bash install_or_update_comfyui.sh --rebuild-llama
#   bash install_or_update_comfyui.sh --retune-launch
# ==============================================================================

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export PIP_DISABLE_PIP_VERSION_CHECK=1

SCRIPT_PATH="$(realpath "$0")"
INSTALL_DIR="$HOME/ComfyUI"
LOG_FILE="$HOME/comfyui_install.log"

GPU_VENDOR="auto"
AMD_GPU_ARCH="auto"
NVIDIA_CUDA_TAG="auto"
REBUILD_LLAMA=false
RETUNE_LAUNCH=false
AUTO_REBOOT=true

exec > >(tee -a "$LOG_FILE") 2>&1
echo "=== Started ComfyUI Automated Setup at $(date) ==="

# ------------------------------------------------------------------------------
# Supported AMD Targets in whl-next:
#   CDNA / Instinct : gfx908, gfx90a, gfx942, gfx950
#   RDNA 1 (RX 5000): gfx1010, gfx1011, gfx1012
#   RDNA 2 (RX 6000): gfx1030, gfx1031, gfx1032, gfx1033, gfx1034, gfx1035, gfx1036
#   RDNA 3 (RX 7000): gfx1100, gfx1101, gfx1102, gfx1103, gfx110x
#   RDNA 3.5 (APUs) : gfx1150, gfx1151, gfx1152, gfx1153, gfx115x
#   RDNA 4 (RX 9000): gfx12-0, gfx1200, gfx1201, gfx1250
# ------------------------------------------------------------------------------

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild-llama)  REBUILD_LLAMA=true; shift ;;
        --retune-launch)  RETUNE_LAUNCH=true; shift ;;
        --no-auto-reboot) AUTO_REBOOT=false; shift ;;
        --gpu)            GPU_VENDOR="${2,,}"; shift 2 ;;
        --arch)           AMD_GPU_ARCH="${2,,}"; shift 2 ;;
        --cuda)           NVIDIA_CUDA_TAG="${2,,}"; shift 2 ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

pip_retry() {
    local attempt=1
    local max_attempts=3
    until pip install "$@"; do
        if [ $attempt -ge $max_attempts ]; then
            echo "ERROR: pip install failed after $max_attempts attempts: $*"
            return 1
        fi
        echo "Warning: pip install failed (attempt $attempt/$max_attempts). Retrying in 5s..."
        attempt=$((attempt + 1))
        sleep 5
    done
}

RESUME_SERVICE="$HOME/.config/systemd/user/comfyui-resume-install.service"
if [ -f "$RESUME_SERVICE" ]; then
    systemctl --user disable comfyui-resume-install.service >/dev/null 2>&1 || true
    rm -f "$RESUME_SERVICE"
    echo "Resumed automated installation after reboot."
fi

# Authenticate sudo once and cleanly terminate keep-alive loop on script exit
sudo -v
( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT

# ==============================================================================
# 0. ENSURE CORE HARDWARE DETECTION TOOLS EXIST
# ==============================================================================
echo ""
echo ">>> [Step 0/7] Checking core hardware detection tools..."
if ! command -v lspci >/dev/null 2>&1; then
    echo "  Installing pciutils..."
    sudo apt-get update -qq && sudo apt-get install -y -qq pciutils
fi
if command -v update-pciids >/dev/null 2>&1; then
    echo "  Updating local PCI ID database..."
    sudo update-pciids -q 2>/dev/null || true
fi

# ==============================================================================
# 1. HARDWARE PROFILING & ACTUAL COMMERCIAL GPU NAME RESOLUTION
# ==============================================================================
echo ""
echo ">>> [Step 1/7] Profiling CPU, RAM, and GPU hardware..."
CPU_CORES=$(nproc 2>/dev/null || echo 4)
CPU_NAME=$(lscpu 2>/dev/null | awk -F: '/Model name/ {print $2; exit}' | xargs || echo "CPU")
TOTAL_RAM_GB=$(awk '/MemTotal/ {printf "%.0f", $2/1024/1024}' /proc/meminfo)

RAM_SAFE_JOBS=$(( TOTAL_RAM_GB / 3 ))
if [ "$RAM_SAFE_JOBS" -lt 1 ]; then
    RAM_SAFE_JOBS=1
fi
BUILD_JOBS=$(( CPU_CORES < RAM_SAFE_JOBS ? CPU_CORES : RAM_SAFE_JOBS ))

if [ "$GPU_VENDOR" == "auto" ]; then
    if command -v nvidia-smi >/dev/null 2>&1 || lspci | grep -iE 'vga|3d|display' | grep -qi 'nvidia'; then
        GPU_VENDOR="nvidia"
    elif lspci | grep -iE 'vga|3d|display' | grep -qiE 'amd|ati|radeon'; then
        GPU_VENDOR="amd"
    else
        GPU_VENDOR="cpu"
    fi
fi

resolve_nvidia_name() {
    local pci_line="$1"
    local pci_id
    pci_id=$(echo "$pci_line" | grep -oE '\[10de:[0-9a-fA-F]{4}\]' | tr -d '[]' | tr '[:upper:]' '[:lower:]')
    case "$pci_id" in
        10de:2b85) echo "NVIDIA GeForce RTX 5090" ;;
        10de:2b87) echo "NVIDIA GeForce RTX 5090 D" ;;
        10de:2c02) echo "NVIDIA GeForce RTX 5080" ;;
        10de:2c05) echo "NVIDIA GeForce RTX 5070 Ti" ;;
        10de:2f04) echo "NVIDIA GeForce RTX 5070" ;;
        10de:2d04) echo "NVIDIA GeForce RTX 5060 Ti" ;;
        10de:2d05) echo "NVIDIA GeForce RTX 5060" ;;
        10de:2684) echo "NVIDIA GeForce RTX 4090" ;;
        10de:2685) echo "NVIDIA GeForce RTX 4090 D" ;;
        10de:2702) echo "NVIDIA GeForce RTX 4080 SUPER" ;;
        10de:2704) echo "NVIDIA GeForce RTX 4080" ;;
        10de:2705) echo "NVIDIA GeForce RTX 4070 Ti SUPER" ;;
        10de:2782) echo "NVIDIA GeForce RTX 4070 Ti" ;;
        10de:2783) echo "NVIDIA GeForce RTX 4070 SUPER" ;;
        10de:2786) echo "NVIDIA GeForce RTX 4070" ;;
        10de:2803|10de:2805) echo "NVIDIA GeForce RTX 4060 Ti" ;;
        10de:2882) echo "NVIDIA GeForce RTX 4060" ;;
        10de:2203) echo "NVIDIA GeForce RTX 3090 Ti" ;;
        10de:2204) echo "NVIDIA GeForce RTX 3090" ;;
        10de:2208) echo "NVIDIA GeForce RTX 3080 Ti" ;;
        10de:2206|10de:2216) echo "NVIDIA GeForce RTX 3080" ;;
        10de:2482) echo "NVIDIA GeForce RTX 3070 Ti" ;;
        10de:2484|10de:2488) echo "NVIDIA GeForce RTX 3070" ;;
        10de:2489|10de:24c9) echo "NVIDIA GeForce RTX 3060 Ti" ;;
        10de:2503|10de:2504|10de:2544) echo "NVIDIA GeForce RTX 3060" ;;
        10de:2507|10de:2582) echo "NVIDIA GeForce RTX 3050" ;;
        10de:1e04|10de:1e07) echo "NVIDIA GeForce RTX 2080 Ti" ;;
        10de:1e81) echo "NVIDIA GeForce RTX 2080 SUPER" ;;
        10de:1e82|10de:1e87) echo "NVIDIA GeForce RTX 2080" ;;
        10de:1e84) echo "NVIDIA GeForce RTX 2070 SUPER" ;;
        10de:1f02|10de:1f07) echo "NVIDIA GeForce RTX 2070" ;;
        10de:1f06) echo "NVIDIA GeForce RTX 2060 SUPER" ;;
        10de:1f08|10de:1e89) echo "NVIDIA GeForce RTX 2060" ;;
        10de:21c4) echo "NVIDIA GeForce GTX 1660 SUPER" ;;
        10de:2182) echo "NVIDIA GeForce GTX 1660 Ti" ;;
        10de:2184) echo "NVIDIA GeForce GTX 1660" ;;
        10de:26b1) echo "NVIDIA RTX 6000 Ada Generation" ;;
        10de:2230) echo "NVIDIA RTX A6000" ;;
        10de:2231) echo "NVIDIA RTX A5000" ;;
        10de:24b0) echo "NVIDIA RTX A4000" ;;
        *)
            local bracketed
            bracketed=$(echo "$pci_line" | grep -oE '\[[^]]+\]' | head -n 1 | tr -d '[]')
            if [ -n "$bracketed" ] && [[ "$bracketed" != 10de:* ]]; then
                echo "NVIDIA $bracketed"
            else
                echo "$pci_line" | sed -E 's/^[0-9a-fA-F:.]+ [^:]+: //; s/ \(rev [0-9a-fA-F]+\)//'
            fi
            ;;
    esac
}

resolve_amd_name() {
    local pci_line="$1"
    local pci_id
    pci_id=$(echo "$pci_line" | grep -oE '\[1002:[0-9a-fA-F]{4}\]' | tr -d '[]' | tr '[:upper:]' '[:lower:]')

    if command -v vulkaninfo >/dev/null 2>&1; then
        local vk_name
        vk_name=$(vulkaninfo --summary 2>/dev/null | awk -F= '/deviceName/ {print $2}' | grep -iE 'radeon|amd' | head -n 1 | xargs)
        if [ -n "$vk_name" ] && [[ "${vk_name,,}" != *"llvmpipe"* ]]; then
            echo "$vk_name"
            return
        fi
    fi

    case "$pci_id" in
        1002:7550) echo "AMD Radeon RX 9070 XT / RX 9070" ;;
        1002:7590) echo "AMD Radeon RX 9060 XT / RX 9060" ;;
        1002:1586) echo "AMD Radeon 8060S / 8050S (Ryzen AI Max Strix Halo)" ;;
        1002:150e) echo "AMD Radeon 890M / 880M (Ryzen AI 300)" ;;
        1002:744c) echo "AMD Radeon RX 7900 XTX / RX 7900 XT / RX 7900 GRE" ;;
        1002:7448) echo "AMD Radeon PRO W7900" ;;
        1002:744a) echo "AMD Radeon PRO W7800" ;;
        1002:747e) echo "AMD Radeon RX 7800 XT / RX 7700 XT" ;;
        1002:7480) echo "AMD Radeon RX 7600 XT / RX 7600" ;;
        1002:7483) echo "AMD Radeon PRO W7600 / W7500" ;;
        1002:15bf|1002:15c8) echo "AMD Radeon 780M / 760M / 740M" ;;
        1002:73a5) echo "AMD Radeon RX 6950 XT" ;;
        1002:73af) echo "AMD Radeon RX 6900 XT" ;;
        1002:73bf) echo "AMD Radeon RX 6800 XT / RX 6800" ;;
        1002:73df) echo "AMD Radeon RX 6750 XT / RX 6700 XT / RX 6700" ;;
        1002:73ef) echo "AMD Radeon RX 6650 XT / RX 6600 XT" ;;
        1002:73ff) echo "AMD Radeon RX 6600" ;;
        1002:743f) echo "AMD Radeon RX 6500 XT / RX 6400" ;;
        1002:731f) echo "AMD Radeon RX 5700 XT / RX 5700 / RX 5600 XT" ;;
        1002:7340) echo "AMD Radeon RX 5500 XT / RX 5500" ;;
        1002:74a1|1002:74a0) echo "AMD Instinct MI300X / MI300A" ;;
        1002:7408|1002:740c) echo "AMD Instinct MI250X / MI210" ;;
        1002:738c|1002:738e) echo "AMD Instinct MI100" ;;
        *)
            local bracketed
            bracketed=$(echo "$pci_line" | grep -oE '\[[^]]+\]' | head -n 1 | tr -d '[]')
            if [ -n "$bracketed" ] && [[ "$bracketed" != 1002:* ]]; then
                echo "AMD $bracketed"
            else
                echo "$pci_line" | sed -E 's/^[0-9a-fA-F:.]+ [^:]+: //; s/ \(rev [0-9a-fA-F]+\)//'
            fi
            ;;
    esac
}

GPU_NAME="None (CPU-Only Mode)"
VRAM_MB=0
EXTRA_ENV_LINES=""
EXTRA_COMFY_FLAGS=""

if [ "$GPU_VENDOR" == "nvidia" ]; then
    NV_PCI_LINE=$(lspci -nn | grep -iE 'vga|3d|display' | grep -i 'nvidia' | head -n 1 || true)
    if command -v nvidia-smi >/dev/null 2>&1; then
        GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | xargs)
        VRAM_MB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -n 1 | xargs)
        DRIVER_MAJOR=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n 1 | cut -d. -f1 | xargs)
        if [ "$NVIDIA_CUDA_TAG" == "auto" ]; then
            if [ "${DRIVER_MAJOR:-0}" -ge 580 ]; then
                NVIDIA_CUDA_TAG="cu132"
            else
                NVIDIA_CUDA_TAG="cu126"
            fi
        fi
    else
        GPU_NAME=$(resolve_nvidia_name "$NV_PCI_LINE")
        if [ "$NVIDIA_CUDA_TAG" == "auto" ]; then
            NVIDIA_CUDA_TAG="cu130"
        fi
    fi
elif [ "$GPU_VENDOR" == "amd" ]; then
    AMD_PCI_LINE=$(lspci -nn | grep -iE 'vga|3d|display' | grep -iE 'amd|ati|radeon' | head -n 1 || true)
    GPU_NAME=$(resolve_amd_name "$AMD_PCI_LINE")

    # Pick the largest dedicated VRAM device (ignores small iGPU carve-outs if both exist)
    for vram_file in /sys/class/drm/card*/device/mem_info_vram_total; do
        if [ -f "$vram_file" ]; then
            CUR_VRAM_MB=$(( $(cat "$vram_file") / 1024 / 1024 ))
            if [ "$CUR_VRAM_MB" -gt "$VRAM_MB" ]; then
                VRAM_MB="$CUR_VRAM_MB"
            fi
        fi
    done

    if [ "$AMD_GPU_ARCH" == "auto" ]; then
        if command -v rocminfo >/dev/null 2>&1; then
            AMD_GPU_ARCH=$(rocminfo | grep -oE 'gfx[0-9a-z-]+' | grep -v 'gfx000' | head -n 1 || true)
        fi
        if [ -z "$AMD_GPU_ARCH" ] || [ "$AMD_GPU_ARCH" == "auto" ]; then
            GPU_LOWER="${GPU_NAME,,}"
            case "$GPU_LOWER" in
                *"9070"*)                                      AMD_GPU_ARCH="gfx1201" ;;
                *"9060"*)                                      AMD_GPU_ARCH="gfx1200" ;;
                *"strix halo"*|*"8060s"*|*"8050s"*|*"ai max"*) AMD_GPU_ARCH="gfx1151" ;;
                *"890m"*|*"880m"*|*"strix"*)                   AMD_GPU_ARCH="gfx1150" ;;
                *"7900"*|*"w7900"*|*"w7800"*)                  AMD_GPU_ARCH="gfx1100" ;;
                *"7800"*|*"7700"*)                             AMD_GPU_ARCH="gfx1101" ;;
                *"7600"*|*"w7600"*|*"w7500"*)                  AMD_GPU_ARCH="gfx1102" ;;
                *"780m"*|*"760m"*|*"740m"*)                    AMD_GPU_ARCH="gfx1103" ;;
                *"6950"*|*"6900"*|*"6800"*|*"w6800"*)          AMD_GPU_ARCH="gfx1030" ;;
                *"6750"*|*"6700"*)                             AMD_GPU_ARCH="gfx1031" ;;
                *"6650"*|*"6600"*|*"w6600"*)                   AMD_GPU_ARCH="gfx1032" ;;
                *"6500"*|*"6400"*)                             AMD_GPU_ARCH="gfx1034" ;;
                *"5700"*|*"5600"*)                             AMD_GPU_ARCH="gfx1010" ;;
                *"5500"*)                                      AMD_GPU_ARCH="gfx1012" ;;
                *"mi300"*)                                     AMD_GPU_ARCH="gfx942"  ;;
                *"mi250"*|*"mi210"*|*"mi200"*)              AMD_GPU_ARCH="gfx90a"  ;;
                *"mi100"*)                                     AMD_GPU_ARCH="gfx908"  ;;
                *)                                             AMD_GPU_ARCH="gfx1100" ;;
            esac
        fi
    fi

    case "$AMD_GPU_ARCH" in
        gfx1031|gfx1032|gfx1034|gfx1035|gfx1036)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=10.3.0"
            EXTRA_COMFY_FLAGS="--use-pytorch-cross-attention"
            ;;
        gfx1010|gfx1011|gfx1012)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=10.1.0"
            EXTRA_COMFY_FLAGS="--use-pytorch-cross-attention"
            ;;
        gfx1101|gfx1102)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=11.0.0"
            ;;
    esac
else
    EXTRA_ENV_LINES="export OMP_NUM_THREADS=${CPU_CORES}
export OPENBLAS_NUM_THREADS=${CPU_CORES}"
    EXTRA_COMFY_FLAGS="--cpu"
fi

VRAM_GB=$(( VRAM_MB / 1024 ))
VRAM_FLAG=""
if [ "$GPU_VENDOR" != "cpu" ] && [ "$VRAM_MB" -gt 0 ]; then
    if [ "$VRAM_MB" -le 6500 ]; then
        VRAM_FLAG="--lowvram"
    elif [ "$VRAM_MB" -ge 15500 ] && [ "$TOTAL_RAM_GB" -ge 30 ]; then
        VRAM_FLAG="--highvram"
    fi
fi

echo "=============================================================================="
echo "Detected Hardware Profile:"
echo "  - Backend    : ${GPU_VENDOR^^}"
echo "  - CPU        : ${CPU_NAME} (${CPU_CORES} threads, ${TOTAL_RAM_GB} GB RAM)"
echo "  - GPU Model  : ${GPU_NAME}"
if [ "$GPU_VENDOR" == "amd" ]; then
    echo "  - AMD Target : ${AMD_GPU_ARCH}"
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    echo "  - CUDA Tag   : ${NVIDIA_CUDA_TAG}"
fi
if [ "$VRAM_MB" -gt 0 ]; then
    echo "  - GPU VRAM   : ${VRAM_GB} GB (${VRAM_MB} MB)"
fi
echo "  - Build Jobs : ${BUILD_JOBS}"
echo "=============================================================================="

# ==============================================================================
# 2. NON-INTERACTIVE SYSTEM PACKAGE INSTALLATION
# ==============================================================================
echo ""
echo ">>> [Step 2/7] Checking required APT system packages..."
GLIB_PKG="libglib2.0-0"
if apt-cache show libglib2.0-0t64 >/dev/null 2>&1; then
    GLIB_PKG="libglib2.0-0t64"
fi

REQUIRED_PKGS=(
    git git-lfs curl wget ca-certificates pciutils unzip tar
    python3 python3-venv python3-pip python3-dev python3-tk
    build-essential cmake ninja-build pkg-config
    libomp-dev libopenblas-dev libssl-dev libffi-dev
    ffmpeg libgl1 "$GLIB_PKG" libsm6 libxext6 libxrender1
    libsndfile1 libportaudio2 libjpeg-dev zlib1g-dev libpng-dev
)

if [ "$GPU_VENDOR" == "amd" ]; then
    REQUIRED_PKGS+=(libvulkan1 libvulkan-dev vulkan-tools glslang-tools glslc mesa-vulkan-drivers)
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    REQUIRED_PKGS+=(nvidia-cuda-toolkit gcc-12 g++-12)
fi

MISSING_PKGS=()
for pkg in "${REQUIRED_PKGS[@]}"; do
    if ! dpkg -s "$pkg" >/dev/null 2>&1; then
        MISSING_PKGS+=("$pkg")
    fi
done

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
    echo "  Installing ${#MISSING_PKGS[@]} missing system packages: ${MISSING_PKGS[*]}"
    sudo apt-get update -qq
    sudo apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" "${MISSING_PKGS[@]}"
else
    echo "  All required system packages are already installed."
fi

git lfs install >/dev/null 2>&1 || true

# ==============================================================================
# 3. AUTOMATIC GPU DRIVER / GROUP SETUP + ONE-SHOT AUTO-RESUME ON REBOOT
# ==============================================================================
echo ""
echo ">>> [Step 3/7] Verifying GPU drivers and render/video group permissions..."
NEEDS_REBOOT=false
if [ "$GPU_VENDOR" == "amd" ]; then
    if ! id -nG "$USER" | grep -qw "render" || ! id -nG "$USER" | grep -qw "video"; then
        echo "  Adding $USER to render and video groups..."
        sudo usermod -aG render,video "$USER"
        NEEDS_REBOOT=true
    else
        echo "  User $USER already belongs to render and video groups."
    fi
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    if ! command -v nvidia-smi >/dev/null 2>&1 && command -v ubuntu-drivers >/dev/null 2>&1; then
        echo "  Installing proprietary NVIDIA driver for ${GPU_NAME}..."
        sudo ubuntu-drivers install
        NEEDS_REBOOT=true
    else
        echo "  NVIDIA driver already present."
    fi
fi

if [ "$NEEDS_REBOOT" = true ]; then
    mkdir -p "$(dirname "$RESUME_SERVICE")"
    ESCAPED_ARGS=""
    if [ ${#ORIG_ARGS[@]} -gt 0 ]; then
        ESCAPED_ARGS=$(printf ' %q' "${ORIG_ARGS[@]}")
    fi

    cat << EOF > "$RESUME_SERVICE"
[Unit]
Description=Resume ComfyUI Automated Installation after Reboot
After=network-online.target graphical-session.target

[Service]
Type=oneshot
ExecStart=/usr/bin/env bash "$SCRIPT_PATH"${ESCAPED_ARGS}

[Install]
WantedBy=default.target
EOF
    systemctl --user enable comfyui-resume-install.service >/dev/null 2>&1 || true

    if [ "$AUTO_REBOOT" = true ]; then
        echo "GPU driver/group permissions applied. Rebooting in 5 seconds and resuming automatically..."
        sleep 5
        sudo reboot
        exit 0
    else
        echo "IMPORTANT: Reboot required to activate GPU permissions/drivers. After rebooting, setup will resume automatically (or run: bash $SCRIPT_PATH)."
        exit 0
    fi
fi

# ==============================================================================
# 4. INSTALL OR UPDATE COMFYUI & PYTHON VENV + TORCH LOCK
# ==============================================================================
echo ""
echo ">>> [Step 4/7] Setting up ComfyUI repository, Python venv, and PyTorch..."
GH_HOST="https://github.com"
COMFY_REPO="${GH_HOST}/Comfy-Org/ComfyUI.git"
LLAMA_REPO="${GH_HOST}/JamePeng/llama-cpp-python.git"

AMD_HOST="https://stable.repo.amd.com"
ROCM_INDEX="${AMD_HOST}/rocm/whl-next/"
AMD_TORCH_INDEX="${AMD_HOST}/rocm/pytorch/whl-next/"

TORCH_WHL_HOST="https://download.pytorch.org/whl"
NV_TORCH_INDEX="${TORCH_WHL_HOST}/${NVIDIA_CUDA_TAG}"
CPU_TORCH_INDEX="${TORCH_WHL_HOST}/cpu"

if [ -d "$INSTALL_DIR/.git" ]; then
    echo "  Updating existing ComfyUI installation..."
    git -C "$INSTALL_DIR" pull --ff-only
else
    echo "  Cloning ComfyUI into $INSTALL_DIR..."
    git clone --depth 1 --progress "$COMFY_REPO" "$INSTALL_DIR"
fi

cd "$INSTALL_DIR"
if [ ! -d ".venv" ]; then
    echo "  Creating Python virtual environment at $INSTALL_DIR/.venv..."
    python3 -m venv .venv
fi
source .venv/bin/activate
echo "  Using Python interpreter: $(python --version)"
echo "  Upgrading core build tools (pip, wheel, setuptools, packaging, ninja, cmake)..."
pip_retry --upgrade pip wheel setuptools packaging ninja cmake

if [ "$GPU_VENDOR" == "amd" ]; then
    echo "  Installing AMD ROCm PyTorch wheels for ${AMD_GPU_ARCH}..."
    pip_retry --upgrade       "torch[device-${AMD_GPU_ARCH}]"       "torchvision[device-${AMD_GPU_ARCH}]"       "torchaudio"       --index-url "$AMD_TORCH_INDEX"       --extra-index-url "$ROCM_INDEX"

    echo "  Installing optional AMD ROCm Triton wheel..."
    pip install --upgrade "triton"       --index-url "$ROCM_INDEX"       --extra-index-url "$AMD_TORCH_INDEX" || echo "  Warning: Optional triton wheel skipped."
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    echo "  Installing NVIDIA CUDA (${NVIDIA_CUDA_TAG}) PyTorch wheels..."
    pip_retry --upgrade torch torchvision torchaudio --index-url "$NV_TORCH_INDEX"
else
    echo "  Installing CPU-only PyTorch wheels..."
    pip_retry --upgrade torch torchvision torchaudio --index-url "$CPU_TORCH_INDEX"
fi

# Lock installed GPU/CPU torch stack into constraints.txt so PyPI never replaces it
CONSTRAINTS_FILE="$INSTALL_DIR/constraints.txt"
pip freeze | grep -iE '^(torch|torchvision|torchaudio|triton|pytorch-triton-rocm)==' > "$CONSTRAINTS_FILE" || true
echo "  Locked PyTorch packages in $CONSTRAINTS_FILE:"
sed 's/^/    /' "$CONSTRAINTS_FILE"

echo "  Installing ComfyUI core requirements..."
pip_retry --upgrade -c "$CONSTRAINTS_FILE" -r requirements.txt
if [ -f "manager_requirements.txt" ]; then
    echo "  Installing ComfyUI Manager requirements..."
    pip_retry --upgrade -c "$CONSTRAINTS_FILE" -r manager_requirements.txt
    echo "  Installing optional matrix-nio dependency for ComfyUI-Manager..."
    pip install --upgrade -c "$CONSTRAINTS_FILE" matrix-nio || echo "  Warning: Optional matrix-nio package skipped."
fi

# ==============================================================================
# 5. CHECK LLAMA-CPP-PYTHON (SKIP COMPILE IF ALREADY INSTALLED)
# ==============================================================================
echo ""
echo ">>> [Step 5/7] Checking / building llama-cpp-python..."
if [ "$REBUILD_LLAMA" = false ] && python -c "import llama_cpp; from llama_cpp import Llama; print('  Found existing llama-cpp-python:', getattr(llama_cpp, '__version__', 'installed'))" 2>/dev/null; then
    echo "  Skipping llama-cpp-python compilation (already installed)."
else
    echo "  Building/installing llama-cpp-python (${GPU_VENDOR^^}) using ${BUILD_JOBS} parallel jobs..."
    export CMAKE_BUILD_PARALLEL_LEVEL="$BUILD_JOBS"
    export MAX_JOBS="$BUILD_JOBS"
    if [ "$GPU_VENDOR" == "amd" ]; then
        CMAKE_ARGS="-DGGML_VULKAN=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"         pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
    elif [ "$GPU_VENDOR" == "nvidia" ]; then
        CUDA_WHEEL_INDEX="${GH_HOST}/JamePeng/llama-cpp-python/releases/expanded_assets/latest"
        if ! pip install --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" llama-cpp-python --extra-index-url "$CUDA_WHEEL_INDEX" 2>/dev/null; then
            CC=gcc-12 CXX=g++-12             CMAKE_ARGS="-DGGML_CUDA=on -DCMAKE_CUDA_HOST_COMPILER=g++-12 -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"             pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
        fi
    else
        CMAKE_ARGS="-DGGML_BLAS=ON -DGGML_BLAS_VENDOR=OpenBLAS -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"         pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
    fi
fi

# ==============================================================================
# 6. PARALLEL CUSTOM NODE CLONING/UPDATING & SEQUENTIAL PIP INSTALLS
# ==============================================================================
echo ""
echo ">>> [Step 6/7] Syncing custom nodes and installing node dependencies..."
if [ "$GPU_VENDOR" == "amd" ]; then
    LLM_NODE="${GH_HOST}/abnajam/ComfyUI-llama-cpp_vlm-amd.git"
else
    LLM_NODE="${GH_HOST}/lihaoyun6/ComfyUI-llama-cpp_vlm.git"
fi

CUSTOM_NODES=(
    "${GH_HOST}/pixaroma/ComfyUI-Pixaroma.git"
    "${GH_HOST}/kijai/ComfyUI-KJNodes.git"
    "${GH_HOST}/cubiq/ComfyUI_essentials.git"
    "${GH_HOST}/rgthree/rgthree-comfy.git"
    "${GH_HOST}/pythongosssss/ComfyUI-Custom-Scripts.git"
    "${GH_HOST}/crystian/ComfyUI-Crystools.git"
    "${GH_HOST}/yolain/ComfyUI-Easy-Use.git"
    "${GH_HOST}/WASasquatch/was-node-suite-comfyui.git"
    "$LLM_NODE"
    "${GH_HOST}/city96/ComfyUI-GGUF.git"
    "${GH_HOST}/ltdrdata/ComfyUI-Impact-Pack.git"
    "${GH_HOST}/ltdrdata/ComfyUI-Impact-Subpack.git"
    "${GH_HOST}/Fannovel16/comfyui_controlnet_aux.git"
    "${GH_HOST}/cubiq/ComfyUI_IPAdapter_plus.git"
    "${GH_HOST}/ssitu/ComfyUI_UltimateSDUpscale.git"
    "${GH_HOST}/Kosinkadink/ComfyUI-VideoHelperSuite.git"
    "${GH_HOST}/kijai/ComfyUI-WanVideoWrapper.git"
    "${GH_HOST}/Fannovel16/ComfyUI-Frame-Interpolation.git"
)

mkdir -p "$INSTALL_DIR/custom_nodes"
cd "$INSTALL_DIR/custom_nodes"

echo "=== Updating existing custom nodes in parallel ==="
UPDATE_PIDS=()
for dir in "$INSTALL_DIR/custom_nodes"/*/; do
    if [ -d "${dir}.git" ]; then
        node_name=$(basename "$dir")
        (
            if output=$(GIT_TERMINAL_PROMPT=0 git -C "$dir" pull --ff-only 2>&1); then
                summary=$(echo "$output" | tail -n 1)
                echo "  [UPDATED] ${node_name}: ${summary}"
            else
                echo "  [WARN]    Failed to update ${node_name}: ${output}"
            fi
        ) &
        UPDATE_PIDS+=($!)
    fi
done
if [ ${#UPDATE_PIDS[@]} -eq 0 ]; then
    echo "  No existing custom nodes to update."
else
    wait "${UPDATE_PIDS[@]}"
fi

echo "=== Cloning missing custom nodes in parallel ==="
CLONE_PIDS=()
for repo in "${CUSTOM_NODES[@]}"; do
    node_dir=$(basename "$repo" .git)
    if [ ! -d "$node_dir" ]; then
        (
            echo "  [CLONING] ${node_dir}..."
            if output=$(GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$repo" 2>&1); then
                echo "  [DONE]    Cloned ${node_dir}"
            else
                echo "  [WARN]    Failed to clone ${node_dir}: ${output}"
            fi
        ) &
        CLONE_PIDS+=($!)
    fi
done
if [ ${#CLONE_PIDS[@]} -eq 0 ]; then
    echo "  All curated custom nodes are already cloned."
else
    wait "${CLONE_PIDS[@]}"
fi

echo "=== Installing Python dependencies for all custom nodes ==="
export PIP_CONSTRAINT="$CONSTRAINTS_FILE"
shopt -s nullglob
NODE_DIRS=("$INSTALL_DIR/custom_nodes"/*/)
shopt -u nullglob
TOTAL_NODES=${#NODE_DIRS[@]}
CURRENT_NODE=0
FAILED_NODE_WARNINGS=()

for dir in "${NODE_DIRS[@]}"; do
    if [ -d "$dir" ]; then
        CURRENT_NODE=$((CURRENT_NODE + 1))
        node_name=$(basename "$dir")
        echo "  [${CURRENT_NODE}/${TOTAL_NODES}] Checking dependencies for ${node_name}..."
        if [ -f "${dir}requirements.txt" ]; then
            echo "    -> Installing requirements.txt for ${node_name}..."
            if ! pip install --upgrade-strategy only-if-needed -c "$CONSTRAINTS_FILE" -r "${dir}requirements.txt"; then
                echo "    [WARN] Some packages in ${node_name}/requirements.txt failed."
                FAILED_NODE_WARNINGS+=("${node_name} (requirements.txt)")
            fi
        fi
        if [ -f "${dir}install.py" ]; then
            echo "    -> Running install.py for ${node_name}..."
            if ! python "${dir}install.py"; then
                echo "    [WARN] ${node_name}/install.py exited with a non-zero status."
                FAILED_NODE_WARNINGS+=("${node_name} (install.py)")
            fi
        fi
    fi
done
unset PIP_CONSTRAINT

mkdir -p "$INSTALL_DIR/models"/{checkpoints,unet,loras,vae,clip,text_encoders,controlnet,upscale_models,embeddings,LLM}

# ==============================================================================
# 7. VERIFY & GENERATE LAUNCH SCRIPT, START MENU ENTRY & DESKTOP ICON
# ==============================================================================
echo ""
echo ">>> [Step 7/7] Verifying GPU acceleration and generating launchers..."
cd "$INSTALL_DIR"
if [ -n "$EXTRA_ENV_LINES" ]; then
    eval "$EXTRA_ENV_LINES"
fi
python -c "import torch; print('  PyTorch:', torch.__version__, '| GPU available:', torch.cuda.is_available(), '| Hardware: ${GPU_NAME}')"

if [ ! -f "$INSTALL_DIR/run.sh" ] || [ "$RETUNE_LAUNCH" = true ]; then
    TUNED_ARGS=$(echo "--enable-manager $VRAM_FLAG $EXTRA_COMFY_FLAGS --listen 127.0.0.1 --port 8188" | xargs)
    cat << EOF > "$INSTALL_DIR/run.sh"
#!/bin/bash
cd "\$(dirname "\$0")"
source .venv/bin/activate

# Auto-tuned hardware environment for: ${GPU_NAME} (${VRAM_GB} GB VRAM)
${EXTRA_ENV_LINES}

python main.py ${TUNED_ARGS} "\$@"
EOF
    chmod +x "$INSTALL_DIR/run.sh"
fi

mkdir -p "$HOME/.local/share/applications"
cat << EOF > "$HOME/.local/share/applications/comfyui.desktop"
[Desktop Entry]
Name=ComfyUI (${GPU_NAME})
Name[en_US]=ComfyUI (${GPU_NAME})
Comment=Node-based Stable Diffusion & LLM/VLM GUI
Exec=bash -c '${INSTALL_DIR}/run.sh; exec bash'
Icon=applications-graphics
Terminal=true
Type=Application
Categories=Graphics;ArtificialIntelligence;
EOF

if [ -d "$HOME/Desktop" ]; then
    cp "$HOME/.local/share/applications/comfyui.desktop" "$HOME/Desktop/ComfyUI.desktop"
    chmod +x "$HOME/Desktop/ComfyUI.desktop"
    gio set "$HOME/Desktop/ComfyUI.desktop" metadata::trusted true 2>/dev/null || true
fi

echo ""
echo "=============================================================================="
echo "Automated Setup Complete for ${GPU_NAME}!"
echo "  - Python Venv  : $($INSTALL_DIR/.venv/bin/python --version)"
echo "  - Desktop Icon : Double-click 'ComfyUI (${GPU_NAME})' on your Desktop"
echo "  - Start Menu   : Search 'ComfyUI'"
echo "  - Terminal     : $INSTALL_DIR/run.sh"
echo "  - Full Log     : $LOG_FILE"
if [ ${#FAILED_NODE_WARNINGS[@]} -gt 0 ]; then
    echo "------------------------------------------------------------------------------"
    echo "WARNING: The following custom node steps reported non-zero exit codes:"
    for warn_item in "${FAILED_NODE_WARNINGS[@]}"; do
        echo "  - ${warn_item}"
    done
    echo "  (Check $LOG_FILE for exact pip/python error details.)"
else
    echo "  - Custom Nodes : All ${TOTAL_NODES} node dependency checks succeeded!"
fi
echo "=============================================================================="#!/bin/bash
set -e

# ==============================================================================
# ComfyUI Zero-Touch Automated Installer & Updater (Linux Mint / Ubuntu)
#
# Features:
#   - Resolves & displays actual commercial GPU names (e.g., RX 6700 XT, RTX 3080)
#   - 100% non-interactive apt/driver setup (fresh OS ready)
#   - Auto-detects NVIDIA (with driver-matched CUDA 13.x / 12.6 tag), AMD (exact gfx), or CPU
#   - Uses native system Python (e.g., Python 3.14) and isolates AMD/CUDA wheel indexes
#   - Locks torch/torchvision/torchaudio/triton via constraints.txt so node deps never overwrite GPU wheels
#   - Auto-reboots & auto-resumes via one-shot systemd service if drivers/groups change
#   - Live parallel custom node cloning/updating + [N/Total] dependency progress & failure summary
#   - Skips llama-cpp-python build if already functional (unless --rebuild-llama)
#   - Auto-tunes VRAM flags, compile jobs, launch script, Start Menu, & Desktop icon
#
# Usage:
#   bash install_or_update_comfyui.sh                     # Full zero-touch auto
#   bash install_or_update_comfyui.sh --no-auto-reboot    # Prompt instead of rebooting
#   bash install_or_update_comfyui.sh --gpu amd|nvidia|cpu
#   bash install_or_update_comfyui.sh --arch gfxXXXX
#   bash install_or_update_comfyui.sh --cuda cu132|cu130|cu126
#   bash install_or_update_comfyui.sh --rebuild-llama
#   bash install_or_update_comfyui.sh --retune-launch
# ==============================================================================

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export PIP_DISABLE_PIP_VERSION_CHECK=1

SCRIPT_PATH="$(realpath "$0")"
INSTALL_DIR="$HOME/ComfyUI"
LOG_FILE="$HOME/comfyui_install.log"

GPU_VENDOR="auto"
AMD_GPU_ARCH="auto"
NVIDIA_CUDA_TAG="auto"
REBUILD_LLAMA=false
RETUNE_LAUNCH=false
AUTO_REBOOT=true

exec > >(tee -a "$LOG_FILE") 2>&1
echo "=== Started ComfyUI Automated Setup at $(date) ==="

# ------------------------------------------------------------------------------
# Supported AMD Targets in whl-next:
#   CDNA / Instinct : gfx908, gfx90a, gfx942, gfx950
#   RDNA 1 (RX 5000): gfx1010, gfx1011, gfx1012
#   RDNA 2 (RX 6000): gfx1030, gfx1031, gfx1032, gfx1033, gfx1034, gfx1035, gfx1036
#   RDNA 3 (RX 7000): gfx1100, gfx1101, gfx1102, gfx1103, gfx110x
#   RDNA 3.5 (APUs) : gfx1150, gfx1151, gfx1152, gfx1153, gfx115x
#   RDNA 4 (RX 9000): gfx12-0, gfx1200, gfx1201, gfx1250
# ------------------------------------------------------------------------------

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild-llama)  REBUILD_LLAMA=true; shift ;;
        --retune-launch)  RETUNE_LAUNCH=true; shift ;;
        --no-auto-reboot) AUTO_REBOOT=false; shift ;;
        --gpu)            GPU_VENDOR="${2,,}"; shift 2 ;;
        --arch)           AMD_GPU_ARCH="${2,,}"; shift 2 ;;
        --cuda)           NVIDIA_CUDA_TAG="${2,,}"; shift 2 ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

pip_retry() {
    local attempt=1
    local max_attempts=3
    until pip install "$@"; do
        if [ $attempt -ge $max_attempts ]; then
            echo "ERROR: pip install failed after $max_attempts attempts: $*"
            return 1
        fi
        echo "Warning: pip install failed (attempt $attempt/$max_attempts). Retrying in 5s..."
        attempt=$((attempt + 1))
        sleep 5
    done
}

RESUME_SERVICE="$HOME/.config/systemd/user/comfyui-resume-install.service"
if [ -f "$RESUME_SERVICE" ]; then
    systemctl --user disable comfyui-resume-install.service >/dev/null 2>&1 || true
    rm -f "$RESUME_SERVICE"
    echo "Resumed automated installation after reboot."
fi

# Authenticate sudo once and cleanly terminate keep-alive loop on script exit
sudo -v
( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT

# ==============================================================================
# 0. ENSURE CORE HARDWARE DETECTION TOOLS EXIST
# ==============================================================================
echo ""
echo ">>> [Step 0/7] Checking core hardware detection tools..."
if ! command -v lspci >/dev/null 2>&1; then
    echo "  Installing pciutils..."
    sudo apt-get update -qq && sudo apt-get install -y -qq pciutils
fi
if command -v update-pciids >/dev/null 2>&1; then
    echo "  Updating local PCI ID database..."
    sudo update-pciids -q 2>/dev/null || true
fi

# ==============================================================================
# 1. HARDWARE PROFILING & ACTUAL COMMERCIAL GPU NAME RESOLUTION
# ==============================================================================
echo ""
echo ">>> [Step 1/7] Profiling CPU, RAM, and GPU hardware..."
CPU_CORES=$(nproc 2>/dev/null || echo 4)
CPU_NAME=$(lscpu 2>/dev/null | awk -F: '/Model name/ {print $2; exit}' | xargs || echo "CPU")
TOTAL_RAM_GB=$(awk '/MemTotal/ {printf "%.0f", $2/1024/1024}' /proc/meminfo)

RAM_SAFE_JOBS=$(( TOTAL_RAM_GB / 3 ))
if [ "$RAM_SAFE_JOBS" -lt 1 ]; then
    RAM_SAFE_JOBS=1
fi
BUILD_JOBS=$(( CPU_CORES < RAM_SAFE_JOBS ? CPU_CORES : RAM_SAFE_JOBS ))

if [ "$GPU_VENDOR" == "auto" ]; then
    if command -v nvidia-smi >/dev/null 2>&1 || lspci | grep -iE 'vga|3d|display' | grep -qi 'nvidia'; then
        GPU_VENDOR="nvidia"
    elif lspci | grep -iE 'vga|3d|display' | grep -qiE 'amd|ati|radeon'; then
        GPU_VENDOR="amd"
    else
        GPU_VENDOR="cpu"
    fi
fi

resolve_nvidia_name() {
    local pci_line="$1"
    local pci_id
    pci_id=$(echo "$pci_line" | grep -oE '\[10de:[0-9a-fA-F]{4}\]' | tr -d '[]' | tr '[:upper:]' '[:lower:]')
    case "$pci_id" in
        10de:2b85) echo "NVIDIA GeForce RTX 5090" ;;
        10de:2b87) echo "NVIDIA GeForce RTX 5090 D" ;;
        10de:2c02) echo "NVIDIA GeForce RTX 5080" ;;
        10de:2c05) echo "NVIDIA GeForce RTX 5070 Ti" ;;
        10de:2f04) echo "NVIDIA GeForce RTX 5070" ;;
        10de:2d04) echo "NVIDIA GeForce RTX 5060 Ti" ;;
        10de:2d05) echo "NVIDIA GeForce RTX 5060" ;;
        10de:2684) echo "NVIDIA GeForce RTX 4090" ;;
        10de:2685) echo "NVIDIA GeForce RTX 4090 D" ;;
        10de:2702) echo "NVIDIA GeForce RTX 4080 SUPER" ;;
        10de:2704) echo "NVIDIA GeForce RTX 4080" ;;
        10de:2705) echo "NVIDIA GeForce RTX 4070 Ti SUPER" ;;
        10de:2782) echo "NVIDIA GeForce RTX 4070 Ti" ;;
        10de:2783) echo "NVIDIA GeForce RTX 4070 SUPER" ;;
        10de:2786) echo "NVIDIA GeForce RTX 4070" ;;
        10de:2803|10de:2805) echo "NVIDIA GeForce RTX 4060 Ti" ;;
        10de:2882) echo "NVIDIA GeForce RTX 4060" ;;
        10de:2203) echo "NVIDIA GeForce RTX 3090 Ti" ;;
        10de:2204) echo "NVIDIA GeForce RTX 3090" ;;
        10de:2208) echo "NVIDIA GeForce RTX 3080 Ti" ;;
        10de:2206|10de:2216) echo "NVIDIA GeForce RTX 3080" ;;
        10de:2482) echo "NVIDIA GeForce RTX 3070 Ti" ;;
        10de:2484|10de:2488) echo "NVIDIA GeForce RTX 3070" ;;
        10de:2489|10de:24c9) echo "NVIDIA GeForce RTX 3060 Ti" ;;
        10de:2503|10de:2504|10de:2544) echo "NVIDIA GeForce RTX 3060" ;;
        10de:2507|10de:2582) echo "NVIDIA GeForce RTX 3050" ;;
        10de:1e04|10de:1e07) echo "NVIDIA GeForce RTX 2080 Ti" ;;
        10de:1e81) echo "NVIDIA GeForce RTX 2080 SUPER" ;;
        10de:1e82|10de:1e87) echo "NVIDIA GeForce RTX 2080" ;;
        10de:1e84) echo "NVIDIA GeForce RTX 2070 SUPER" ;;
        10de:1f02|10de:1f07) echo "NVIDIA GeForce RTX 2070" ;;
        10de:1f06) echo "NVIDIA GeForce RTX 2060 SUPER" ;;
        10de:1f08|10de:1e89) echo "NVIDIA GeForce RTX 2060" ;;
        10de:21c4) echo "NVIDIA GeForce GTX 1660 SUPER" ;;
        10de:2182) echo "NVIDIA GeForce GTX 1660 Ti" ;;
        10de:2184) echo "NVIDIA GeForce GTX 1660" ;;
        10de:26b1) echo "NVIDIA RTX 6000 Ada Generation" ;;
        10de:2230) echo "NVIDIA RTX A6000" ;;
        10de:2231) echo "NVIDIA RTX A5000" ;;
        10de:24b0) echo "NVIDIA RTX A4000" ;;
        *)
            local bracketed
            bracketed=$(echo "$pci_line" | grep -oE '\[[^]]+\]' | head -n 1 | tr -d '[]')
            if [ -n "$bracketed" ] && [[ "$bracketed" != 10de:* ]]; then
                echo "NVIDIA $bracketed"
            else
                echo "$pci_line" | sed -E 's/^[0-9a-fA-F:.]+ [^:]+: //; s/ \(rev [0-9a-fA-F]+\)//'
            fi
            ;;
    esac
}

resolve_amd_name() {
    local pci_line="$1"
    local pci_id
    pci_id=$(echo "$pci_line" | grep -oE '\[1002:[0-9a-fA-F]{4}\]' | tr -d '[]' | tr '[:upper:]' '[:lower:]')

    if command -v vulkaninfo >/dev/null 2>&1; then
        local vk_name
        vk_name=$(vulkaninfo --summary 2>/dev/null | awk -F= '/deviceName/ {print $2}' | grep -iE 'radeon|amd' | head -n 1 | xargs)
        if [ -n "$vk_name" ] && [[ "${vk_name,,}" != *"llvmpipe"* ]]; then
            echo "$vk_name"
            return
        fi
    fi

    case "$pci_id" in
        1002:7550) echo "AMD Radeon RX 9070 XT / RX 9070" ;;
        1002:7590) echo "AMD Radeon RX 9060 XT / RX 9060" ;;
        1002:1586) echo "AMD Radeon 8060S / 8050S (Ryzen AI Max Strix Halo)" ;;
        1002:150e) echo "AMD Radeon 890M / 880M (Ryzen AI 300)" ;;
        1002:744c) echo "AMD Radeon RX 7900 XTX / RX 7900 XT / RX 7900 GRE" ;;
        1002:7448) echo "AMD Radeon PRO W7900" ;;
        1002:744a) echo "AMD Radeon PRO W7800" ;;
        1002:747e) echo "AMD Radeon RX 7800 XT / RX 7700 XT" ;;
        1002:7480) echo "AMD Radeon RX 7600 XT / RX 7600" ;;
        1002:7483) echo "AMD Radeon PRO W7600 / W7500" ;;
        1002:15bf|1002:15c8) echo "AMD Radeon 780M / 760M / 740M" ;;
        1002:73a5) echo "AMD Radeon RX 6950 XT" ;;
        1002:73af) echo "AMD Radeon RX 6900 XT" ;;
        1002:73bf) echo "AMD Radeon RX 6800 XT / RX 6800" ;;
        1002:73df) echo "AMD Radeon RX 6750 XT / RX 6700 XT / RX 6700" ;;
        1002:73ef) echo "AMD Radeon RX 6650 XT / RX 6600 XT" ;;
        1002:73ff) echo "AMD Radeon RX 6600" ;;
        1002:743f) echo "AMD Radeon RX 6500 XT / RX 6400" ;;
        1002:731f) echo "AMD Radeon RX 5700 XT / RX 5700 / RX 5600 XT" ;;
        1002:7340) echo "AMD Radeon RX 5500 XT / RX 5500" ;;
        1002:74a1|1002:74a0) echo "AMD Instinct MI300X / MI300A" ;;
        1002:7408|1002:740c) echo "AMD Instinct MI250X / MI210" ;;
        1002:738c|1002:738e) echo "AMD Instinct MI100" ;;
        *)
            local bracketed
            bracketed=$(echo "$pci_line" | grep -oE '\[[^]]+\]' | head -n 1 | tr -d '[]')
            if [ -n "$bracketed" ] && [[ "$bracketed" != 1002:* ]]; then
                echo "AMD $bracketed"
            else
                echo "$pci_line" | sed -E 's/^[0-9a-fA-F:.]+ [^:]+: //; s/ \(rev [0-9a-fA-F]+\)//'
            fi
            ;;
    esac
}

GPU_NAME="None (CPU-Only Mode)"
VRAM_MB=0
EXTRA_ENV_LINES=""
EXTRA_COMFY_FLAGS=""

if [ "$GPU_VENDOR" == "nvidia" ]; then
    NV_PCI_LINE=$(lspci -nn | grep -iE 'vga|3d|display' | grep -i 'nvidia' | head -n 1 || true)
    if command -v nvidia-smi >/dev/null 2>&1; then
        GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | xargs)
        VRAM_MB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -n 1 | xargs)
        DRIVER_MAJOR=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -n 1 | cut -d. -f1 | xargs)
        if [ "$NVIDIA_CUDA_TAG" == "auto" ]; then
            if [ "${DRIVER_MAJOR:-0}" -ge 580 ]; then
                NVIDIA_CUDA_TAG="cu132"
            else
                NVIDIA_CUDA_TAG="cu126"
            fi
        fi
    else
        GPU_NAME=$(resolve_nvidia_name "$NV_PCI_LINE")
        if [ "$NVIDIA_CUDA_TAG" == "auto" ]; then
            NVIDIA_CUDA_TAG="cu130"
        fi
    fi
elif [ "$GPU_VENDOR" == "amd" ]; then
    AMD_PCI_LINE=$(lspci -nn | grep -iE 'vga|3d|display' | grep -iE 'amd|ati|radeon' | head -n 1 || true)
    GPU_NAME=$(resolve_amd_name "$AMD_PCI_LINE")

    # Pick the largest dedicated VRAM device (ignores small iGPU carve-outs if both exist)
    for vram_file in /sys/class/drm/card*/device/mem_info_vram_total; do
        if [ -f "$vram_file" ]; then
            CUR_VRAM_MB=$(( $(cat "$vram_file") / 1024 / 1024 ))
            if [ "$CUR_VRAM_MB" -gt "$VRAM_MB" ]; then
                VRAM_MB="$CUR_VRAM_MB"
            fi
        fi
    done

    if [ "$AMD_GPU_ARCH" == "auto" ]; then
        if command -v rocminfo >/dev/null 2>&1; then
            AMD_GPU_ARCH=$(rocminfo | grep -oE 'gfx[0-9a-z-]+' | grep -v 'gfx000' | head -n 1 || true)
        fi
        if [ -z "$AMD_GPU_ARCH" ] || [ "$AMD_GPU_ARCH" == "auto" ]; then
            GPU_LOWER="${GPU_NAME,,}"
            case "$GPU_LOWER" in
                *"9070"*)                                      AMD_GPU_ARCH="gfx1201" ;;
                *"9060"*)                                      AMD_GPU_ARCH="gfx1200" ;;
                *"strix halo"*|*"8060s"*|*"8050s"*|*"ai max"*) AMD_GPU_ARCH="gfx1151" ;;
                *"890m"*|*"880m"*|*"strix"*)                   AMD_GPU_ARCH="gfx1150" ;;
                *"7900"*|*"w7900"*|*"w7800"*)                  AMD_GPU_ARCH="gfx1100" ;;
                *"7800"*|*"7700"*)                             AMD_GPU_ARCH="gfx1101" ;;
                *"7600"*|*"w7600"*|*"w7500"*)                  AMD_GPU_ARCH="gfx1102" ;;
                *"780m"*|*"760m"*|*"740m"*)                    AMD_GPU_ARCH="gfx1103" ;;
                *"6950"*|*"6900"*|*"6800"*|*"w6800"*)          AMD_GPU_ARCH="gfx1030" ;;
                *"6750"*|*"6700"*)                             AMD_GPU_ARCH="gfx1031" ;;
                *"6650"*|*"6600"*|*"w6600"*)                   AMD_GPU_ARCH="gfx1032" ;;
                *"6500"*|*"6400"*)                             AMD_GPU_ARCH="gfx1034" ;;
                *"5700"*|*"5600"*)                             AMD_GPU_ARCH="gfx1010" ;;
                *"5500"*)                                      AMD_GPU_ARCH="gfx1012" ;;
                *"mi300"*)                                     AMD_GPU_ARCH="gfx942"  ;;
                *"mi250"*|*"mi210"*|*"mi200"*)              AMD_GPU_ARCH="gfx90a"  ;;
                *"mi100"*)                                     AMD_GPU_ARCH="gfx908"  ;;
                *)                                             AMD_GPU_ARCH="gfx1100" ;;
            esac
        fi
    fi

    case "$AMD_GPU_ARCH" in
        gfx1031|gfx1032|gfx1034|gfx1035|gfx1036)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=10.3.0"
            EXTRA_COMFY_FLAGS="--use-pytorch-cross-attention"
            ;;
        gfx1010|gfx1011|gfx1012)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=10.1.0"
            EXTRA_COMFY_FLAGS="--use-pytorch-cross-attention"
            ;;
        gfx1101|gfx1102)
            EXTRA_ENV_LINES="export HSA_OVERRIDE_GFX_VERSION=11.0.0"
            ;;
    esac
else
    EXTRA_ENV_LINES="export OMP_NUM_THREADS=${CPU_CORES}
export OPENBLAS_NUM_THREADS=${CPU_CORES}"
    EXTRA_COMFY_FLAGS="--cpu"
fi

VRAM_GB=$(( VRAM_MB / 1024 ))
VRAM_FLAG=""
if [ "$GPU_VENDOR" != "cpu" ] && [ "$VRAM_MB" -gt 0 ]; then
    if [ "$VRAM_MB" -le 6500 ]; then
        VRAM_FLAG="--lowvram"
    elif [ "$VRAM_MB" -ge 15500 ] && [ "$TOTAL_RAM_GB" -ge 30 ]; then
        VRAM_FLAG="--highvram"
    fi
fi

echo "=============================================================================="
echo "Detected Hardware Profile:"
echo "  - Backend    : ${GPU_VENDOR^^}"
echo "  - CPU        : ${CPU_NAME} (${CPU_CORES} threads, ${TOTAL_RAM_GB} GB RAM)"
echo "  - GPU Model  : ${GPU_NAME}"
if [ "$GPU_VENDOR" == "amd" ]; then
    echo "  - AMD Target : ${AMD_GPU_ARCH}"
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    echo "  - CUDA Tag   : ${NVIDIA_CUDA_TAG}"
fi
if [ "$VRAM_MB" -gt 0 ]; then
    echo "  - GPU VRAM   : ${VRAM_GB} GB (${VRAM_MB} MB)"
fi
echo "  - Build Jobs : ${BUILD_JOBS}"
echo "=============================================================================="

# ==============================================================================
# 2. NON-INTERACTIVE SYSTEM PACKAGE INSTALLATION
# ==============================================================================
echo ""
echo ">>> [Step 2/7] Checking required APT system packages..."
GLIB_PKG="libglib2.0-0"
if apt-cache show libglib2.0-0t64 >/dev/null 2>&1; then
    GLIB_PKG="libglib2.0-0t64"
fi

REQUIRED_PKGS=(
    git git-lfs curl wget ca-certificates pciutils unzip tar
    python3 python3-venv python3-pip python3-dev python3-tk
    build-essential cmake ninja-build pkg-config
    libomp-dev libopenblas-dev libssl-dev libffi-dev
    ffmpeg libgl1 "$GLIB_PKG" libsm6 libxext6 libxrender1
    libsndfile1 libportaudio2 libjpeg-dev zlib1g-dev libpng-dev
)

if [ "$GPU_VENDOR" == "amd" ]; then
    REQUIRED_PKGS+=(libvulkan1 libvulkan-dev vulkan-tools glslang-tools glslc mesa-vulkan-drivers)
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    REQUIRED_PKGS+=(nvidia-cuda-toolkit gcc-12 g++-12)
fi

MISSING_PKGS=()
for pkg in "${REQUIRED_PKGS[@]}"; do
    if ! dpkg -s "$pkg" >/dev/null 2>&1; then
        MISSING_PKGS+=("$pkg")
    fi
done

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
    echo "  Installing ${#MISSING_PKGS[@]} missing system packages: ${MISSING_PKGS[*]}"
    sudo apt-get update -qq
    sudo apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" "${MISSING_PKGS[@]}"
else
    echo "  All required system packages are already installed."
fi

git lfs install >/dev/null 2>&1 || true

# ==============================================================================
# 3. AUTOMATIC GPU DRIVER / GROUP SETUP + ONE-SHOT AUTO-RESUME ON REBOOT
# ==============================================================================
echo ""
echo ">>> [Step 3/7] Verifying GPU drivers and render/video group permissions..."
NEEDS_REBOOT=false
if [ "$GPU_VENDOR" == "amd" ]; then
    if ! id -nG "$USER" | grep -qw "render" || ! id -nG "$USER" | grep -qw "video"; then
        echo "  Adding $USER to render and video groups..."
        sudo usermod -aG render,video "$USER"
        NEEDS_REBOOT=true
    else
        echo "  User $USER already belongs to render and video groups."
    fi
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    if ! command -v nvidia-smi >/dev/null 2>&1 && command -v ubuntu-drivers >/dev/null 2>&1; then
        echo "  Installing proprietary NVIDIA driver for ${GPU_NAME}..."
        sudo ubuntu-drivers install
        NEEDS_REBOOT=true
    else
        echo "  NVIDIA driver already present."
    fi
fi

if [ "$NEEDS_REBOOT" = true ]; then
    mkdir -p "$(dirname "$RESUME_SERVICE")"
    ESCAPED_ARGS=""
    if [ ${#ORIG_ARGS[@]} -gt 0 ]; then
        ESCAPED_ARGS=$(printf ' %q' "${ORIG_ARGS[@]}")
    fi

    cat << EOF > "$RESUME_SERVICE"
[Unit]
Description=Resume ComfyUI Automated Installation after Reboot
After=network-online.target graphical-session.target

[Service]
Type=oneshot
ExecStart=/usr/bin/env bash "$SCRIPT_PATH"${ESCAPED_ARGS}

[Install]
WantedBy=default.target
EOF
    systemctl --user enable comfyui-resume-install.service >/dev/null 2>&1 || true

    if [ "$AUTO_REBOOT" = true ]; then
        echo "GPU driver/group permissions applied. Rebooting in 5 seconds and resuming automatically..."
        sleep 5
        sudo reboot
        exit 0
    else
        echo "IMPORTANT: Reboot required to activate GPU permissions/drivers. After rebooting, setup will resume automatically (or run: bash $SCRIPT_PATH)."
        exit 0
    fi
fi

# ==============================================================================
# 4. INSTALL OR UPDATE COMFYUI & PYTHON VENV + TORCH LOCK
# ==============================================================================
echo ""
echo ">>> [Step 4/7] Setting up ComfyUI repository, Python venv, and PyTorch..."
GH_HOST="https://github.com"
COMFY_REPO="${GH_HOST}/Comfy-Org/ComfyUI.git"
LLAMA_REPO="${GH_HOST}/JamePeng/llama-cpp-python.git"

AMD_HOST="https://stable.repo.amd.com"
ROCM_INDEX="${AMD_HOST}/rocm/whl-next/"
AMD_TORCH_INDEX="${AMD_HOST}/rocm/pytorch/whl-next/"

TORCH_WHL_HOST="https://download.pytorch.org/whl"
NV_TORCH_INDEX="${TORCH_WHL_HOST}/${NVIDIA_CUDA_TAG}"
CPU_TORCH_INDEX="${TORCH_WHL_HOST}/cpu"

if [ -d "$INSTALL_DIR/.git" ]; then
    echo "  Updating existing ComfyUI installation..."
    git -C "$INSTALL_DIR" pull --ff-only
else
    echo "  Cloning ComfyUI into $INSTALL_DIR..."
    git clone --depth 1 --progress "$COMFY_REPO" "$INSTALL_DIR"
fi

cd "$INSTALL_DIR"
if [ ! -d ".venv" ]; then
    echo "  Creating Python virtual environment at $INSTALL_DIR/.venv..."
    python3 -m venv .venv
fi
source .venv/bin/activate
echo "  Using Python interpreter: $(python --version)"
echo "  Upgrading core build tools (pip, wheel, setuptools, packaging, ninja, cmake)..."
pip_retry --upgrade pip wheel setuptools packaging ninja cmake

if [ "$GPU_VENDOR" == "amd" ]; then
    echo "  Installing AMD ROCm PyTorch wheels for ${AMD_GPU_ARCH}..."
    pip_retry --upgrade       "torch[device-${AMD_GPU_ARCH}]"       "torchvision[device-${AMD_GPU_ARCH}]"       "torchaudio"       --index-url "$AMD_TORCH_INDEX"       --extra-index-url "$ROCM_INDEX"

    echo "  Installing optional AMD ROCm Triton wheel..."
    pip install --upgrade "triton"       --index-url "$ROCM_INDEX"       --extra-index-url "$AMD_TORCH_INDEX" || echo "  Warning: Optional triton wheel skipped."
elif [ "$GPU_VENDOR" == "nvidia" ]; then
    echo "  Installing NVIDIA CUDA (${NVIDIA_CUDA_TAG}) PyTorch wheels..."
    pip_retry --upgrade torch torchvision torchaudio --index-url "$NV_TORCH_INDEX"
else
    echo "  Installing CPU-only PyTorch wheels..."
    pip_retry --upgrade torch torchvision torchaudio --index-url "$CPU_TORCH_INDEX"
fi

# Lock installed GPU/CPU torch stack into constraints.txt so PyPI never replaces it
CONSTRAINTS_FILE="$INSTALL_DIR/constraints.txt"
pip freeze | grep -iE '^(torch|torchvision|torchaudio|triton|pytorch-triton-rocm)==' > "$CONSTRAINTS_FILE" || true
echo "  Locked PyTorch packages in $CONSTRAINTS_FILE:"
sed 's/^/    /' "$CONSTRAINTS_FILE"

echo "  Installing ComfyUI core requirements..."
pip_retry --upgrade -c "$CONSTRAINTS_FILE" -r requirements.txt
if [ -f "manager_requirements.txt" ]; then
    echo "  Installing ComfyUI Manager requirements..."
    pip_retry --upgrade -c "$CONSTRAINTS_FILE" -r manager_requirements.txt
fi

# ==============================================================================
# 5. CHECK LLAMA-CPP-PYTHON (SKIP COMPILE IF ALREADY INSTALLED)
# ==============================================================================
echo ""
echo ">>> [Step 5/7] Checking / building llama-cpp-python..."
if [ "$REBUILD_LLAMA" = false ] && python -c "import llama_cpp; from llama_cpp import Llama; print('  Found existing llama-cpp-python:', getattr(llama_cpp, '__version__', 'installed'))" 2>/dev/null; then
    echo "  Skipping llama-cpp-python compilation (already installed)."
else
    echo "  Building/installing llama-cpp-python (${GPU_VENDOR^^}) using ${BUILD_JOBS} parallel jobs..."
    export CMAKE_BUILD_PARALLEL_LEVEL="$BUILD_JOBS"
    export MAX_JOBS="$BUILD_JOBS"
    if [ "$GPU_VENDOR" == "amd" ]; then
        CMAKE_ARGS="-DGGML_VULKAN=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"         pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
    elif [ "$GPU_VENDOR" == "nvidia" ]; then
        CUDA_WHEEL_INDEX="${GH_HOST}/JamePeng/llama-cpp-python/releases/expanded_assets/latest"
        if ! pip install --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" llama-cpp-python --extra-index-url "$CUDA_WHEEL_INDEX" 2>/dev/null; then
            CC=gcc-12 CXX=g++-12             CMAKE_ARGS="-DGGML_CUDA=on -DCMAKE_CUDA_HOST_COMPILER=g++-12 -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"             pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
        fi
    else
        CMAKE_ARGS="-DGGML_BLAS=ON -DGGML_BLAS_VENDOR=OpenBLAS -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"         pip_retry --upgrade --force-reinstall --no-cache-dir -c "$CONSTRAINTS_FILE" "llama-cpp-python @ git+${LLAMA_REPO}"
    fi
fi

# ==============================================================================
# 6. PARALLEL CUSTOM NODE CLONING/UPDATING & SEQUENTIAL PIP INSTALLS
# ==============================================================================
echo ""
echo ">>> [Step 6/7] Syncing custom nodes and installing node dependencies..."
if [ "$GPU_VENDOR" == "amd" ]; then
    LLM_NODE="${GH_HOST}/abnajam/ComfyUI-llama-cpp_vlm-amd.git"
else
    LLM_NODE="${GH_HOST}/lihaoyun6/ComfyUI-llama-cpp_vlm.git"
fi

CUSTOM_NODES=(
    "${GH_HOST}/pixaroma/ComfyUI-Pixaroma.git"
    "${GH_HOST}/kijai/ComfyUI-KJNodes.git"
    "${GH_HOST}/cubiq/ComfyUI_essentials.git"
    "${GH_HOST}/rgthree/rgthree-comfy.git"
    "${GH_HOST}/pythongosssss/ComfyUI-Custom-Scripts.git"
    "${GH_HOST}/crystian/ComfyUI-Crystools.git"
    "${GH_HOST}/yolain/ComfyUI-Easy-Use.git"
    "${GH_HOST}/WASasquatch/was-node-suite-comfyui.git"
    "$LLM_NODE"
    "${GH_HOST}/city96/ComfyUI-GGUF.git"
    "${GH_HOST}/ltdrdata/ComfyUI-Impact-Pack.git"
    "${GH_HOST}/ltdrdata/ComfyUI-Impact-Subpack.git"
    "${GH_HOST}/Fannovel16/comfyui_controlnet_aux.git"
    "${GH_HOST}/cubiq/ComfyUI_IPAdapter_plus.git"
    "${GH_HOST}/ssitu/ComfyUI_UltimateSDUpscale.git"
    "${GH_HOST}/Kosinkadink/ComfyUI-VideoHelperSuite.git"
    "${GH_HOST}/kijai/ComfyUI-WanVideoWrapper.git"
    "${GH_HOST}/Fannovel16/ComfyUI-Frame-Interpolation.git"
)

mkdir -p "$INSTALL_DIR/custom_nodes"
cd "$INSTALL_DIR/custom_nodes"

echo "=== Updating existing custom nodes in parallel ==="
UPDATE_PIDS=()
for dir in "$INSTALL_DIR/custom_nodes"/*/; do
    if [ -d "${dir}.git" ]; then
        node_name=$(basename "$dir")
        (
            if output=$(GIT_TERMINAL_PROMPT=0 git -C "$dir" pull --ff-only 2>&1); then
                summary=$(echo "$output" | tail -n 1)
                echo "  [UPDATED] ${node_name}: ${summary}"
            else
                echo "  [WARN]    Failed to update ${node_name}: ${output}"
            fi
        ) &
        UPDATE_PIDS+=($!)
    fi
done
if [ ${#UPDATE_PIDS[@]} -eq 0 ]; then
    echo "  No existing custom nodes to update."
else
    wait "${UPDATE_PIDS[@]}"
fi

echo "=== Cloning missing custom nodes in parallel ==="
CLONE_PIDS=()
for repo in "${CUSTOM_NODES[@]}"; do
    node_dir=$(basename "$repo" .git)
    if [ ! -d "$node_dir" ]; then
        (
            echo "  [CLONING] ${node_dir}..."
            if output=$(GIT_TERMINAL_PROMPT=0 git clone --depth 1 "$repo" 2>&1); then
                echo "  [DONE]    Cloned ${node_dir}"
            else
                echo "  [WARN]    Failed to clone ${node_dir}: ${output}"
            fi
        ) &
        CLONE_PIDS+=($!)
    fi
done
if [ ${#CLONE_PIDS[@]} -eq 0 ]; then
    echo "  All curated custom nodes are already cloned."
else
    wait "${CLONE_PIDS[@]}"
fi

echo "=== Installing Python dependencies for all custom nodes ==="
export PIP_CONSTRAINT="$CONSTRAINTS_FILE"
shopt -s nullglob
NODE_DIRS=("$INSTALL_DIR/custom_nodes"/*/)
shopt -u nullglob
TOTAL_NODES=${#NODE_DIRS[@]}
CURRENT_NODE=0
FAILED_NODE_WARNINGS=()

for dir in "${NODE_DIRS[@]}"; do
    if [ -d "$dir" ]; then
        CURRENT_NODE=$((CURRENT_NODE + 1))
        node_name=$(basename "$dir")
        echo "  [${CURRENT_NODE}/${TOTAL_NODES}] Checking dependencies for ${node_name}..."
        if [ -f "${dir}requirements.txt" ]; then
            echo "    -> Installing requirements.txt for ${node_name}..."
            if ! pip install --upgrade-strategy only-if-needed -c "$CONSTRAINTS_FILE" -r "${dir}requirements.txt"; then
                echo "    [WARN] Some packages in ${node_name}/requirements.txt failed."
                FAILED_NODE_WARNINGS+=("${node_name} (requirements.txt)")
            fi
        fi
        if [ -f "${dir}install.py" ]; then
            echo "    -> Running install.py for ${node_name}..."
            if ! python "${dir}install.py"; then
                echo "    [WARN] ${node_name}/install.py exited with a non-zero status."
                FAILED_NODE_WARNINGS+=("${node_name} (install.py)")
            fi
        fi
    fi
done
unset PIP_CONSTRAINT

mkdir -p "$INSTALL_DIR/models"/{checkpoints,unet,loras,vae,clip,text_encoders,controlnet,upscale_models,embeddings,LLM}

# ==============================================================================
# 7. VERIFY & GENERATE LAUNCH SCRIPT, START MENU ENTRY & DESKTOP ICON
# ==============================================================================
echo ""
echo ">>> [Step 7/7] Verifying GPU acceleration and generating launchers..."
cd "$INSTALL_DIR"
if [ -n "$EXTRA_ENV_LINES" ]; then
    eval "$EXTRA_ENV_LINES"
fi
python -c "import torch; print('  PyTorch:', torch.__version__, '| GPU available:', torch.cuda.is_available(), '| Hardware: ${GPU_NAME}')"

if [ ! -f "$INSTALL_DIR/run.sh" ] || [ "$RETUNE_LAUNCH" = true ]; then
    TUNED_ARGS=$(echo "--enable-manager $VRAM_FLAG $EXTRA_COMFY_FLAGS --listen 127.0.0.1 --port 8188" | xargs)
    cat << EOF > "$INSTALL_DIR/run.sh"
#!/bin/bash
cd "\$(dirname "\$0")"
source .venv/bin/activate

# Auto-tuned hardware environment for: ${GPU_NAME} (${VRAM_GB} GB VRAM)
${EXTRA_ENV_LINES}

python main.py ${TUNED_ARGS} "\$@"
EOF
    chmod +x "$INSTALL_DIR/run.sh"
fi

mkdir -p "$HOME/.local/share/applications"
cat << EOF > "$HOME/.local/share/applications/comfyui.desktop"
[Desktop Entry]
Name=ComfyUI (${GPU_NAME})
Name[en_US]=ComfyUI (${GPU_NAME})
Comment=Node-based Stable Diffusion & LLM/VLM GUI
Exec=bash -c '${INSTALL_DIR}/run.sh; exec bash'
Icon=applications-graphics
Terminal=true
Type=Application
Categories=Graphics;ArtificialIntelligence;
EOF

if [ -d "$HOME/Desktop" ]; then
    cp "$HOME/.local/share/applications/comfyui.desktop" "$HOME/Desktop/ComfyUI.desktop"
    chmod +x "$HOME/Desktop/ComfyUI.desktop"
    gio set "$HOME/Desktop/ComfyUI.desktop" metadata::trusted true 2>/dev/null || true
fi

echo ""
echo "=============================================================================="
echo "Automated Setup Complete for ${GPU_NAME}!"
echo "  - Python Venv  : $($INSTALL_DIR/.venv/bin/python --version)"
echo "  - Desktop Icon : Double-click 'ComfyUI (${GPU_NAME})' on your Desktop"
echo "  - Start Menu   : Search 'ComfyUI'"
echo "  - Terminal     : $INSTALL_DIR/run.sh"
echo "  - Full Log     : $LOG_FILE"
if [ ${#FAILED_NODE_WARNINGS[@]} -gt 0 ]; then
    echo "------------------------------------------------------------------------------"
    echo "WARNING: The following custom node steps reported non-zero exit codes:"
    for warn_item in "${FAILED_NODE_WARNINGS[@]}"; do
        echo "  - ${warn_item}"
    done
    echo "  (Check $LOG_FILE for exact pip/python error details.)"
else
    echo "  - Custom Nodes : All ${TOTAL_NODES} node dependency checks succeeded!"
fi
echo "=============================================================================="
