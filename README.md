# ComfyUI Zero-Touch Automated Installer & Toolkit (Linux Mint / Ubuntu)

A zero-touch, hardware-aware Bash installer and management toolkit for **ComfyUI** on Linux Mint and Ubuntu. Designed to run unattended from a fresh OS install while protecting GPU-specific PyTorch wheels (AMD ROCm `whl-next` / NVIDIA CUDA) and supporting native Python 3.14. For windows install, use the install_or_update_comfyui.bat or install_or_update_comfyui_embeded.bat

---

## Features

* **Commercial GPU Resolution & Auto-Tuning:** Resolves PCI IDs and Vulkan device names into readable GPU models (e.g., `AMD Radeon RX 6700`, `NVIDIA GeForce RTX 4080`), reads dedicated VRAM (ignoring smaller iGPU carve-outs), and configures optimal VRAM flags (`--lowvram`, `--highvram`) and parallel CMake build jobs (`RAM_GB / 3`).
* **AMD RDNA 2 / RX 6700 (`gfx1031`) Ready:** Automatically exports `HSA_OVERRIDE_GFX_VERSION=10.3.0` and passes `--use-pytorch-cross-attention` for `gfx1031`–`gfx1036` GPUs, and installs the optional ROCm `triton` wheel safely.
* **Native Python & `constraints.txt` Wheel Protection:** Uses your system's native Python (including Python 3.14), isolates AMD's `pytorch/whl-next/` index so PyPI never overrides ROCm wheels, and freezes `torch`, `torchvision`, `torchaudio`, and `triton` into `~/ComfyUI/constraints.txt` (`PIP_CONSTRAINT`).
* **Unattended Reboot & Auto-Resume:** Adds your user to the `render` and `video` groups (or installs NVIDIA proprietary drivers), registers a one-shot `systemd` user service (`comfyui-resume-install.service`), reboots automatically, and resumes setup cleanly.
* **Vulkan-Accelerated `llama-cpp-python`:** Builds `JamePeng/llama-cpp-python` with `-DGGML_VULKAN=on` for AMD GPUs (or CUDA/OpenBLAS for NVIDIA/CPU) and skips recompilation on subsequent updates unless `--rebuild-llama` is passed.
* **Live Progress & Error Tracking:** Displays `[Step 0/7]`–`[Step 7/7]` progress banners, non-overlapping `[CLONING]` / `[DONE]` / `[UPDATED]` parallel node logs, `[current/total]` dependency installation counters, and a final warning summary if any node dependency fails.

---

## Repository Contents

| File | Description |
| :--- | :--- |
| `install_or_update_comfyui.sh` | Main zero-touch installer & updater for ComfyUI, PyTorch, `llama-cpp-python`, custom nodes, and desktop shortcuts. |
| `install_custom_nodes.sh` | Interactive checklist and CLI manager to add, update, or remove custom nodes while enforcing `constraints.txt`. |
| `download_comfyui_models.sh` | Resumable (`wget -c`) model downloader with free-disk-space checks, `HF_TOKEN` support, presets, and batch `.txt` list support. |
| `link_external_models.sh` | Generates `~/ComfyUI/extra_model_paths.yaml` to link external/shared model folders (e.g., on secondary NTFS/ext4 drives). |
| `comfyui_health_and_clean.sh` | Verifies GPU acceleration, VRAM, Triton, and `llama-cpp-python` GPU offload, and cleans pip/temp/git caches (`--clean`). |
| `models_list.txt` | Sample batch download file for `download_comfyui_models.sh` (SDXL, FLUX.1-dev GGUF, Qwen3-4B GGUF, Real-ESRGAN). |
| `.github/workflows/lint.yml` | GitHub Actions CI workflow enforcing LF line endings, `bash -n` syntax checks, and `shellcheck` validation. |

---

## Quick Start

### 1. Run the Main Installer
```bash
git clone https://github.com/abnajam/comfyui-amd-rocm-installer.git
cd comfyui-amd-rocm-installer
bash install_or_update_comfyui.sh
```
*Full logs are saved automatically to `~/comfyui_install.log`.*

### 2. CLI Options for `install_or_update_comfyui.sh`
```bash
bash install_or_update_comfyui.sh                     # Full zero-touch auto-detect
bash install_or_update_comfyui.sh --no-auto-reboot    # Prompt instead of rebooting if groups/drivers change
bash install_or_update_comfyui.sh --gpu amd|nvidia|cpu
bash install_or_update_comfyui.sh --arch gfx1031      # Override AMD target architecture
bash install_or_update_comfyui.sh --cuda cu132|cu126  # Override NVIDIA CUDA wheel tag
bash install_or_update_comfyui.sh --rebuild-llama     # Force recompilation of llama-cpp-python
bash install_or_update_comfyui.sh --retune-launch     # Regenerate ~/ComfyUI/run.sh launch flags
```

---

## Managing Custom Nodes & Models

### Add or Update Custom Nodes Safely
```bash
bash install_custom_nodes.sh
```
Automatically enforces `~/ComfyUI/constraints.txt` (`PIP_CONSTRAINT`) so third-party node requirements never overwrite your ROCm or CUDA PyTorch installation.

### Link Existing Models on Another Drive
```bash
bash link_external_models.sh "/mnt/Data-HDD/Abdullah/comfy models/models"
```

### Download Models (Interactive, Single URL, or Batch List)
```bash
# Interactive menu
bash download_comfyui_models.sh

# Batch download from models_list.txt
bash download_comfyui_models.sh --batch models_list.txt

# Gated Hugging Face models (e.g., FLUX.1-dev VAE)
HF_TOKEN="hf_your_token_here" bash download_comfyui_models.sh --batch models_list.txt
```

### Verify Health & Reclaim Disk Space
```bash
bash comfyui_health_and_clean.sh          # Check PyTorch GPU, Triton, and Vulkan llama-cpp-python
bash comfyui_health_and_clean.sh --clean  # Prune pip, temp, and git caches
```

---

## Troubleshooting

* **Dual-Boot Windows NTFS Drives Mounting Read-Only:** Disable **Fast Startup** in Windows (*Control Panel → Power Options → Choose what the power buttons do → uncheck "Turn on fast startup"*), otherwise Windows leaves NTFS volumes marked dirty.
* **Custom Node Dependency Warnings:** If the final summary lists a node warning, inspect `~/comfyui_install.log` and re-run that node's `requirements.txt` manually inside `~/ComfyUI/.venv` with `-c ~/ComfyUI/constraints.txt`.
