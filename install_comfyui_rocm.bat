@echo off
setlocal EnableDelayedExpansion
title ComfyUI + Python 3.12 Embeddable + AMD ROCm + JamePeng Vulkan

:: ============================================================================
:: GPU SELECTION MENU
:: ============================================================================
:SELECT_GPU
cls
echo ============================================================================
echo  Select Your AMD Radeon GPU
echo ============================================================================
echo.
echo   [1] Radeon RX 6600 / RX 6600 XT / RX 6650 XT / RX 6700 (10GB)
echo   [2] Radeon RX 6700 XT / RX 6750 XT / RX 6800 / RX 6800 XT / RX 6900 XT / RX 6950 XT
echo   [3] Radeon RX 7600 / RX 7600 XT
echo   [4] Radeon RX 7700 XT / RX 7800 XT
echo   [5] Radeon RX 7900 GRE / RX 7900 XT / RX 7900 XTX
echo   [6] Radeon RX 9070 / RX 9070 XT
echo.
set /p "GPU_CHOICE=Enter the number for your GPU (1-6): "

if "%GPU_CHOICE%"=="1" (
    set "GPU_NAME=Radeon RX 6600 / 6650 XT / 6700"
    set "GFX_ARCH=gfx1031"
) else if "%GPU_CHOICE%"=="2" (
    set "GPU_NAME=Radeon RX 6700 XT - 6950 XT"
    set "GFX_ARCH=gfx1030"
) else if "%GPU_CHOICE%"=="3" (
    set "GPU_NAME=Radeon RX 7600 / 7600 XT"
    set "GFX_ARCH=gfx1102"
) else if "%GPU_CHOICE%"=="4" (
    set "GPU_NAME=Radeon RX 7700 XT / 7800 XT"
    set "GFX_ARCH=gfx1101"
) else if "%GPU_CHOICE%"=="5" (
    set "GPU_NAME=Radeon RX 7900 GRE / 7900 XT / 7900 XTX"
    set "GFX_ARCH=gfx1100"
) else if "%GPU_CHOICE%"=="6" (
    set "GPU_NAME=Radeon RX 9070 / 9070 XT"
    set "GFX_ARCH=gfx1201"
) else (
    echo.
    echo [ERROR] Invalid selection. Please enter a number between 1 and 6.
    timeout /t 2 >nul
    goto SELECT_GPU
)

:: ============================================================================
:: CONFIGURATION (ComfyUI First -> python_embeded inside ComfyUI)
:: ============================================================================
set "PYTHON_VER=3.12.10"
set "PYTHON_SHORT=312"

:: Hostnames and paths kept separate so copy-paste never strips subpaths
set "GH_HOST=github.com"
set "PY_HOST=www.python.org"
set "PY_PATH=ftp/python/3.12.10/python-3.12.10-embed-amd64.zip"
set "PIP_HOST=bootstrap.pypa.io"
set "PIP_PATH=get-pip.py"
set "AMD_SUB=stable.repo"
set "AMD_DOM=amd.com"
set "AMD_ROCM_PATH=rocm/whl-next/"
set "AMD_PT_PATH=rocm/pytorch/whl-next/"
set "JAMEPENG_REPO=JamePeng/llama-cpp-python.git"

set "PYTHON_URL=https://%PY_HOST%/%PY_PATH%"
set "GET_PIP_URL=https://%PIP_HOST%/%PIP_PATH%"
set "AMD_INDEX=https://%AMD_SUB%.%AMD_DOM%/%AMD_ROCM_PATH%"
set "AMD_PYTORCH_INDEX=https://%AMD_SUB%.%AMD_DOM%/%AMD_PT_PATH%"
set "JAMEPENG_GIT_URL=git+https://%GH_HOST%/%JAMEPENG_REPO%"

set "ROOT_DIR=%~dp0"
set "COMFY_DIR=%ROOT_DIR%ComfyUI"
set "PY_DIR=%COMFY_DIR%\python_embeded"
set "PY_EXE=%PY_DIR%\python.exe"
set "NODES_DIR=%COMFY_DIR%\custom_nodes"
set "PATH=%PY_DIR%;%PY_DIR%\Scripts;%PATH%"

cls
echo ============================================================================
echo  ComfyUI + Embedded Python %PYTHON_VER% + AMD ROCm Installer
echo  Selected GPU: %GPU_NAME%
echo  ComfyUI Path: %COMFY_DIR%
echo  Python Path:  %PY_DIR%
echo  AMD Index:    %AMD_INDEX%
echo  PyTorch Idx:  %AMD_PYTORCH_INDEX%
echo ============================================================================
echo.

:: Check for Git
where git >nul 2>&1
if %errorlevel% neq 0 (
    echo [ERROR] Git is not installed or not in PATH. Please install Git for Windows first.
    pause
    exit /b 1
)

:: 1. Clone ComfyUI First
echo [1/7] Cloning ComfyUI...
if not exist "%COMFY_DIR%" (
    git clone "https://%GH_HOST%/Comfy-Org/ComfyUI.git" "%COMFY_DIR%"
    if %errorlevel% neq 0 (
        echo [ERROR] Failed to clone ComfyUI.
        pause
        exit /b 1
    )
)

:: 2. Setup Embedded Python 3.12.10 inside ComfyUI\python_embeded
echo.
echo [2/7] Downloading and configuring Python %PYTHON_VER% inside ComfyUI\python_embeded...
if not exist "%PY_DIR%" mkdir "%PY_DIR%"
curl -fL -o "%COMFY_DIR%\python_embed.zip" "%PYTHON_URL%"
if %errorlevel% neq 0 (
    echo [ERROR] Failed to download Python %PYTHON_VER% from %PYTHON_URL%
    pause
    exit /b 1
)
tar -xf "%COMFY_DIR%\python_embed.zip" -C "%PY_DIR%"
del "%COMFY_DIR%\python_embed.zip"

:: Enable site-packages and add parent ComfyUI directory (..) in python312._pth
set "PTH_FILE=%PY_DIR%\python%PYTHON_SHORT%._pth"
powershell -NoProfile -Command "(Get-Content '%PTH_FILE%') -replace '#import site', 'import site' | Set-Content '%PTH_FILE%'"
echo .. >> "%PTH_FILE%"

:: Install pip into ComfyUI\python_embeded
curl -fL -o "%PY_DIR%\get-pip.py" "%GET_PIP_URL%"
if %errorlevel% neq 0 (
    echo [ERROR] Failed to download get-pip.py from %GET_PIP_URL%
    pause
    exit /b 1
)
"%PY_EXE%" "%PY_DIR%\get-pip.py" --no-warn-script-location
del "%PY_DIR%\get-pip.py"

:: 3. Install Build Tools, PyTorch + ROCm packages for selected GPU
echo.
echo [3/7] Installing Build Tools, PyTorch, TorchVision, TorchAudio ^& ROCm packages for %GPU_NAME%...
"%PY_EXE%" -m pip install --upgrade pip wheel setuptools scikit-build-core cmake ninja cython --no-warn-script-location
"%PY_EXE%" -m pip install --extra-index-url "%AMD_INDEX%" --extra-index-url "%AMD_PYTORCH_INDEX%" torch torchvision torchaudio amd-torch-device-%GFX_ARCH% amd-torchvision-device-%GFX_ARCH% rocm-sdk-device-%GFX_ARCH% --no-warn-script-location
if %errorlevel% neq 0 (
    echo [ERROR] Failed to install PyTorch/ROCm packages. Check your internet connection or AMD repo availability.
    pause
    exit /b 1
)

:: Initialize ROCm SDK if required by the installed wheel
"%PY_EXE%" -m rocm_sdk init 2>nul

:: 4. Build & Install JamePeng/llama-cpp-python with Vulkan Support
echo.
echo [4/7] Building JamePeng/llama-cpp-python with Vulkan (-DGGML_VULKAN=ON)...
echo       (Requires LunarG Vulkan SDK + Visual Studio C++ Build Tools)
set "CMAKE_ARGS=-DGGML_VULKAN=ON -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
"%PY_EXE%" -m pip install "llama-cpp-python @ %JAMEPENG_GIT_URL%" --no-build-isolation --no-warn-script-location
set "CMAKE_ARGS="
if %errorlevel% neq 0 (
    echo [WARNING] JamePeng Vulkan source build failed. Verify LunarG Vulkan SDK and VS Build Tools are installed.
)

:: 5. Install ComfyUI Core + Common Node Dependencies
echo.
echo [5/7] Installing ComfyUI core + shared node dependencies...
"%PY_EXE%" -m pip install -r "%COMFY_DIR%\requirements.txt" --upgrade-strategy only-if-needed --no-warn-script-location
"%PY_EXE%" -m pip install huggingface-hub onnxruntime opencv-python-headless imageio-ffmpeg scipy tqdm psutil pyyaml requests safetensors transformers accelerate einops --upgrade-strategy only-if-needed --no-warn-script-location

:: 6. Clone All Essential Custom Nodes & Install Dependencies
echo.
echo [6/7] Cloning ComfyUI-Manager, GGUF, and Essential Custom Nodes...
if not exist "%NODES_DIR%" mkdir "%NODES_DIR%"

for %%R in (
    "Comfy-Org/ComfyUI-Manager"
    "city96/ComfyUI-GGUF"
    "kijai/ComfyUI-KJNodes"
    "rgthree/rgthree-comfy"
    "crystian/ComfyUI-Crystools"
    "ltdrdata/ComfyUI-Impact-Pack"
    "Fannovel16/comfyui_controlnet_aux"
    "ssitu/ComfyUI_UltimateSDUpscale"
    "Kosinkadink/ComfyUI-VideoHelperSuite"
    "yolain/ComfyUI-Easy-Use"
) do (
    echo Cloning %%~R...
    git -C "%NODES_DIR%" clone "https://%GH_HOST%/%%~R.git"
)

echo.
echo Installing dependencies for all cloned custom nodes...
for /d %%D in ("%NODES_DIR%\*") do (
    if exist "%%D\requirements.txt" (
        echo Installing requirements for %%~nxD...
        "%PY_EXE%" -m pip install -r "%%D\requirements.txt" --upgrade-strategy only-if-needed --no-warn-script-location
    )
    if exist "%%D\install.py" (
        echo Running install.py for %%~nxD...
        pushd "%%D"
        "%PY_EXE%" install.py
        popd
    )
)

:: 7. Create Launch & Update Scripts inside ComfyUI\ (No HSA_OVERRIDE)
echo.
echo [7/7] Creating launch and update batch files inside ComfyUI\...

(
echo @echo off
echo cd /d "%%~dp0"
echo set "PATH=%%~dp0python_embeded;%%~dp0python_embeded\Scripts;%%PATH%%"
echo set "TORCH_ROCM_AOTRITON_ENABLE_EXPERIMENTAL=1"
echo ".\python_embeded\python.exe" -s "main.py" --windows-standalone-build --use-pytorch-cross-attention --fp16-unet
echo pause
) > "%COMFY_DIR%\run_amd_gpu.bat"

(
echo @echo off
echo cd /d "%%~dp0"
echo set "PATH=%%~dp0python_embeded;%%~dp0python_embeded\Scripts;%%PATH%%"
echo echo Updating ComfyUI...
echo git pull
echo ".\python_embeded\python.exe" -m pip install -r "requirements.txt" --upgrade-strategy only-if-needed --no-warn-script-location
echo pause
) > "%COMFY_DIR%\update_comfyui.bat"

:: Verify GPU Detection (PyTorch ROCm + JamePeng llama-cpp Vulkan)
echo.
echo ============================================================================
echo  Verifying PyTorch ROCm ^& JamePeng Vulkan GPU Detection...
echo ============================================================================
"%PY_EXE%" -c "import torch; print('PyTorch:', torch.__version__); print('ROCm/HIP:', torch.version.hip); print('ROCm GPU Available:', torch.cuda.is_available()); print('Device:', torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'None')"
"%PY_EXE%" -c "from llama_cpp import llama_supports_gpu_offload; print('JamePeng llama-cpp Vulkan Offload:', llama_supports_gpu_offload())"

echo.
echo Installation complete! Open "ComfyUI" and double-click "run_amd_gpu.bat" to start.
pause
