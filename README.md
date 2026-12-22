# ComfyUI Zero-Touch Installer & Management Toolkit (Linux Mint / Ubuntu)

A collection of automated Bash scripts to install, configure, update, and maintain **ComfyUI** on **Linux Mint** and **Ubuntu**—with first-class support for **AMD Radeon GPUs (ROCm + Vulkan `llama-cpp-python`)**, **NVIDIA GPUs (CUDA)**, and **CPU-only** setups. For windows install, use the install_or_update_comfyui.bat

---

## Included Scripts

| Script | Purpose |
| :--- | :--- |
| `install_or_update_comfyui.sh` | **Zero-touch main installer & updater.** Detects your GPU, installs system packages, configures user groups/drivers (with automatic reboot & `systemd` resume), installs backend-matched PyTorch & Triton, compiles `llama-cpp-python`, syncs custom nodes, and generates `run.sh` + Desktop/Start Menu shortcuts. |
| `install_custom_nodes.sh` | **Interactive custom node installer.** Provides a checklist of popular ComfyUI nodes or accepts any GitHub URL, while automatically enforcing `~/ComfyUI/constraints.txt` so node dependencies never overwrite your ROCm/CUDA PyTorch wheels. |
| `download_comfyui_models.sh` | **Resumable model downloader.** Checks free disk space before downloading, resumes interrupted transfers via `wget -c`, supports `HF_TOKEN` for gated Hugging Face models, and accepts presets, direct URLs, or batch `.txt` files. |
| `link_external_models.sh` | **Shared model folder linker.** Generates `~/ComfyUI/extra_model_paths.yaml` pointing to an existing secondary drive or Windows/NTFS models folder without duplicating files. |
| `comfyui_health_and_clean.sh` | **Diagnostics & cache cleanup utility.** Verifies PyTorch GPU availability, free/total VRAM, Triton, and `llama-cpp-python`, reports per-folder disk usage, and prunes `pip`, `git`, and `temp` caches with `--clean`. |

---

## Quick Start

### 1. Clone the Repository & Make Scripts Executable

```bash
git clone https://github.com/abnajam/comfyui-installer-AIO.git
cd comfyui-installer-AIO
chmod +x *.sh
```

### 2. Run the Automated ComfyUI Installer

```bash
bash install_or_update_comfyui.sh
```

> **Note on Reboots:** On a fresh Linux Mint/Ubuntu install, if your user is added to the `render` and `video` groups (AMD) or NVIDIA proprietary drivers are installed, the script registers a temporary one-shot `systemd` user service (`comfyui-resume-install.service`), reboots automatically, and resumes setup right where it left off. Pass `--no-auto-reboot` if you prefer to reboot manually.

### 3. Launch ComfyUI

* **Desktop / Start Menu:** Double-click **ComfyUI** on your Desktop or search **ComfyUI** in your Application Menu.
* **Terminal:**
  ```bash
  ~/ComfyUI/run.sh
  ```
* Open `http://127.0.0.1:8188` in your browser.

---

## CLI Options Reference

### `install_or_update_comfyui.sh`

```bash
bash install_or_update_comfyui.sh                     # Full zero-touch auto-detect & install/update
bash install_or_update_comfyui.sh --no-auto-reboot    # Prompt instead of rebooting automatically
bash install_or_update_comfyui.sh --gpu amd|nvidia|cpu
bash install_or_update_comfyui.sh --arch gfx1031      # Override detected AMD GFX architecture
bash install_or_update_comfyui.sh --cuda cu132|cu126  # Override detected NVIDIA CUDA wheel tag
bash install_or_update_comfyui.sh --rebuild-llama     # Force recompile of llama-cpp-python
bash install_or_update_comfyui.sh --retune-launch     # Regenerate ~/ComfyUI/run.sh flags
```

### `install_custom_nodes.sh`

```bash
bash install_custom_nodes.sh                                        # Interactive node menu
bash install_custom_nodes.sh --all                                  # Install/update entire built-in catalog
bash install_custom_nodes.sh --url https://github.com/user/repo.git # Install a specific custom node
```

### `download_comfyui_models.sh`

```bash
bash download_comfyui_models.sh                                              # Interactive preset & URL menu
bash download_comfyui_models.sh --url "<HF_DIRECT_URL>" --dir checkpoints    # Download single file
bash download_comfyui_models.sh --batch models_list.txt                      # Batch download from .txt file
```

**Batch file format (`models_list.txt`):**
```text
# subfolder | direct_url | optional_custom_filename
checkpoints | https://huggingface.co/stabilityai/stable-diffusion-xl-base-1.0/resolve/main/sd_xl_base_1.0.safetensors
vae         | https://huggingface.co/madebyollin/sdxl-vae-fp16-fix/resolve/main/sdxl_vae.safetensors | sdxl_vae_fp16_fix.safetensors
LLM         | https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf
```

For gated Hugging Face repositories, export your token first:
```bash
export HF_TOKEN="hf_your_token_here"
bash download_comfyui_models.sh
```

### `link_external_models.sh`

```bash
bash link_external_models.sh "/mnt/data/comfy_models"
```

### `comfyui_health_and_clean.sh`

```bash
bash comfyui_health_and_clean.sh          # Check PyTorch GPU status, VRAM, Triton, llama-cpp, and disk usage
bash comfyui_health_and_clean.sh --clean  # Run diagnostics + purge pip, temp, and git caches
```

---

## How Hardware Tuning & Wheel Protection Work

1. **AMD RDNA 1 / RDNA 2 / RDNA 3 Auto-Tuning:**
   * Detects exact `gfx` targets via `rocminfo` and PCI IDs (e.g., `gfx1031` for **AMD Radeon RX 6700 / 6700 XT / 6750 XT**).
   * Automatically exports `HSA_OVERRIDE_GFX_VERSION=10.3.0` and appends `--use-pytorch-cross-attention` inside `~/ComfyUI/run.sh` for RDNA 2 targets (`gfx1031`–`gfx1036`).
   * Builds `llama-cpp-python` with `-DGGML_VULKAN=on` for hardware-accelerated local LLM/VLM inference alongside ROCm image/video generation.
2. **PyTorch Wheel Isolation (`constraints.txt`):**
   * Installs PyTorch directly from AMD's ROCm index (`stable.repo.amd.com/rocm/pytorch/whl-next/`) or PyTorch's CUDA index without falling back to CPU PyPI wheels.
   * Freezes `torch`, `torchvision`, `torchaudio`, and `triton` into `~/ComfyUI/constraints.txt` and enforces `PIP_CONSTRAINT` during all custom node `requirements.txt` and `install.py` executions.
3. **RAM-Safe Parallel Compilation:**
   * Caps CMake parallel build jobs (`CMAKE_BUILD_PARALLEL_LEVEL` / `MAX_JOBS`) based on `RAM_GB / 3` so compiling on 16 GB RAM machines never triggers out-of-memory kills.

---

## Troubleshooting

* **Full Setup Log:** Every run of `install_or_update_comfyui.sh` logs complete output to `~/comfyui_install.log`.
* **Verify GPU & Triton Status:** Run `bash comfyui_health_and_clean.sh` to confirm `GPU Available: True`, detected VRAM, and installed `triton` / `llama-cpp-python` versions.
* **Custom ComfyUI Path:** All helper scripts default to `~/ComfyUI` and respect `export COMFYUI_DIR="/custom/path"` if you install elsewhere.
