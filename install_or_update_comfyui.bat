@echo off
setlocal EnableDelayedExpansion
title ComfyUI Portable Automated Installer ^& Updater (Windows 11 - Embedded Python)

:: ==============================================================================
:: ComfyUI Portable Automated Installer & Updater (Windows 11)
::
:: Features:
::   - Installs portable ComfyUI directly in the current directory (%~dp0ComfyUI)
::     alongside self-contained Embedded Python (%~dp0python_embeded)
::   - Requires NO system-wide Python install (automatically downloads Python
::     3.12.10 embeddable zip, enables site-packages in ._pth, & installs pip)
::   - Auto-detects NVIDIA (with legacy Kepler GPU check), AMD, or CPU-only
::   - Displays actual commercial GPU names (e.g., RX 6700 XT, RTX 3080, GT 740)
::   - Skips llama-cpp-python build if already functional (unless --rebuild-llama)
::   - Clones/updates ComfyUI + built-in Manager + all 18 custom nodes
::   - Generates portable run.bat, update.bat, and a Windows Desktop shortcut
::
:: Directory Layout Created Where You Run This Script:
::   .\python_embeded\   <- Self-contained Python 3.12 + pip + PyTorch + packages
::   .\ComfyUI\          <- ComfyUI core, custom_nodes, and models
::   .\run.bat           <- Portable launcher (uses .\python_embeded\python.exe)
::   .\update.bat        <- Quick updater shortcut
::
:: Usage:
::   install_or_update_comfyui.bat                     (Full auto-detect)
::   install_or_update_comfyui.bat --gpu amd           (Force AMD)
::   install_or_update_comfyui.bat --gpu nvidia        (Force NVIDIA)
::   install_or_update_comfyui.bat --gpu cpu           (Force CPU-only)
::   install_or_update_comfyui.bat --arch gfx1100      (Override AMD gfx target)
::   install_or_update_comfyui.bat --cuda cu132        (Override CUDA tag: cu132/cu130/cu126)
::   install_or_update_comfyui.bat --rebuild-llama     (Force recompile llama.cpp)
::   install_or_update_comfyui.bat --retune-launch     (Regenerate run.bat)
:: ==============================================================================

set "BASE_DIR=%~dp0"
if "%BASE_DIR:~-1%"=="\" set "BASE_DIR=%BASE_DIR:~0,-1%"
set "INSTALL_DIR=%BASE_DIR%\ComfyUI"
set "PYTHON_DIR=%BASE_DIR%\python_embeded"
set "PYTHON_EXE=%PYTHON_DIR%\python.exe"

set "PY_VER=3.12.10"
set "PY_EMBED_URL=https://www.python.org/ftp/python/%PY_VER%/python-%PY_VER%-embed-amd64.zip"
set "GET_PIP_URL=https://bootstrap.pypa.io/get-pip.py"

set "GPU_VENDOR=auto"
set "AMD_GPU_ARCH=auto"
set "NVIDIA_CUDA_TAG=auto"
set "REBUILD_LLAMA=0"
set "RETUNE_LAUNCH=0"

:parse_args
if "%~1"=="" goto :args_done
if /i "%~1"=="--rebuild-llama" (set "REBUILD_LLAMA=1" & shift & goto :parse_args)
if /i "%~1"=="--retune-launch" (set "RETUNE_LAUNCH=1" & shift & goto :parse_args)
if /i "%~1"=="--gpu" (set "GPU_VENDOR=%~2" & shift & shift & goto :parse_args)
if /i "%~1"=="--arch" (set "AMD_GPU_ARCH=%~2" & shift & shift & goto :parse_args)
if /i "%~1"=="--cuda" (set "NVIDIA_CUDA_TAG=%~2" & shift & shift & goto :parse_args)
echo Unknown option: %~1
exit /b 1
:args_done

echo ==============================================================================
echo  1. Checking Core Tools (Git, CMake, FFmpeg) ^& Setting Up Python Embedded
echo ==============================================================================

for /f "tokens=2*" %%A in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v Path 2^>nul') do set "SYS_PATH=%%B"
for /f "tokens=2*" %%A in ('reg query "HKCU\Environment" /v Path 2^>nul') do set "USR_PATH=%%B"
set "PATH=%SYS_PATH%;%USR_PATH%;C:\Program Files\Git\cmd;C:\Program Files\CMake\bin;%PATH%"

where git >nul 2>&1 || (
    echo Installing Git via winget...
    winget install --id Git.Git -e --source winget --accept-package-agreements --accept-source-agreements
)

where cmake >nul 2>&1 || (
    echo Installing CMake via winget...
    winget install --id Kitware.CMake -e --source winget --accept-package-agreements --accept-source-agreements
)

where ffmpeg >nul 2>&1 || (
    echo Installing FFmpeg via winget...
    winget install --id Gyan.FFmpeg -e --source winget --accept-package-agreements --accept-source-agreements
)

for /f "tokens=2*" %%A in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v Path 2^>nul') do set "SYS_PATH=%%B"
for /f "tokens=2*" %%A in ('reg query "HKCU\Environment" /v Path 2^>nul') do set "USR_PATH=%%B"
set "PATH=%PYTHON_DIR%;%PYTHON_DIR%\Scripts;%SYS_PATH%;%USR_PATH%;C:\Program Files\Git\cmd;C:\Program Files\CMake\bin;%PATH%"

:: Download & configure portable Python Embedded in .\python_embeded if not present
if not exist "%PYTHON_EXE%" (
    echo Downloading Python %PY_VER% Embedded into %PYTHON_DIR%...
    if not exist "%PYTHON_DIR%" mkdir "%PYTHON_DIR%"
    set "PY_ZIP=%TEMP%\python-%PY_VER%-embed-amd64.zip"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%PY_EMBED_URL%' -OutFile '!PY_ZIP!'; Expand-Archive -Path '!PY_ZIP!' -DestinationPath '%PYTHON_DIR%' -Force; Remove-Item '!PY_ZIP!' -Force"

    :: Enable import site and add ..\ComfyUI + Lib\site-packages to python312._pth
    for %%F in ("%PYTHON_DIR%\python*._pth") do (
        > "%%~fF" (
            echo python312.zip
            echo .
            echo ..\ComfyUI
            echo Lib\site-packages
            echo import site
        )
    )

    :: Bootstrap pip inside python_embeded
    echo Installing pip into %PYTHON_DIR%...
    set "GET_PIP=%TEMP%\get-pip.py"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%GET_PIP_URL%' -OutFile '!GET_PIP!'"
    "%PYTHON_EXE%" "!GET_PIP!" --no-warn-script-location
    del "!GET_PIP!" >nul 2>&1
) else (
    echo Reusing existing Embedded Python at %PYTHON_DIR%...
)

"%PYTHON_EXE%" -m pip install --upgrade pip wheel setuptools packaging ninja cmake --no-warn-script-location

echo ==============================================================================
echo  2. Profiling Hardware (CPU, RAM, GPU Model, VRAM)
echo ==============================================================================

set "DETECTED_VENDOR=cpu"
set "DETECTED_GPU=None (CPU-Only Mode)"
set "DETECTED_VRAM_MB=0"
set "DETECTED_CUDA_TAG=cu130"
set "DETECTED_CPU=CPU"
set "DETECTED_CORES=%NUMBER_OF_PROCESSORS%"
set "DETECTED_RAM_GB=16"
set "LEGACY_GPU_WARN=0"

set "PS_DETECT=%TEMP%\comfy_hw_detect.ps1"
if exist "%PS_DETECT%" del "%PS_DETECT%" >nul 2>&1

>> "%PS_DETECT%" echo $cpu = (Get-CimInstance Win32_Processor ^| Select-Object -First 1).Name.Trim()
>> "%PS_DETECT%" echo $cores = [Environment]::ProcessorCount
>> "%PS_DETECT%" echo $ramGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
>> "%PS_DETECT%" echo $gpus = Get-CimInstance Win32_VideoController
>> "%PS_DETECT%" echo $vendor = $env:GPU_VENDOR.ToLower()
>> "%PS_DETECT%" echo $cudaTag = $env:NVIDIA_CUDA_TAG.ToLower()
>> "%PS_DETECT%" echo $gpuName = 'None (CPU-Only Mode)'
>> "%PS_DETECT%" echo $vramMb = 0
>> "%PS_DETECT%" echo $legacyWarn = 0
>> "%PS_DETECT%" echo $nvGpu = $gpus ^| Where-Object { $_.Name -match 'NVIDIA' } ^| Select-Object -First 1
>> "%PS_DETECT%" echo $amdGpu = $gpus ^| Where-Object { $_.Name -match 'AMD^|Radeon^|ATI' -and $_.Name -notmatch 'Microsoft Basic' } ^| Select-Object -First 1
>> "%PS_DETECT%" echo if ($vendor -eq 'auto') {
>> "%PS_DETECT%" echo     if ($nvGpu) { $vendor = 'nvidia' }
>> "%PS_DETECT%" echo     elseif ($amdGpu) { $vendor = 'amd' }
>> "%PS_DETECT%" echo     else { $vendor = 'cpu' }
>> "%PS_DETECT%" echo }
>> "%PS_DETECT%" echo if ($vendor -eq 'nvidia') {
>> "%PS_DETECT%" echo     if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
>> "%PS_DETECT%" echo         $gpuName = (nvidia-smi --query-gpu=name --format=csv,noheader ^| Select-Object -First 1).Trim()
>> "%PS_DETECT%" echo         $vramMb = [int](nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits ^| Select-Object -First 1).Trim()
>> "%PS_DETECT%" echo         $drv = (nvidia-smi --query-gpu=driver_version --format=csv,noheader ^| Select-Object -First 1).Trim()
>> "%PS_DETECT%" echo         $drvMajor = [int]($drv.Split('.')[0])
>> "%PS_DETECT%" echo         if ($cudaTag -eq 'auto') {
>> "%PS_DETECT%" echo             if ($drvMajor -ge 580) { $cudaTag = 'cu132' } else { $cudaTag = 'cu126' }
>> "%PS_DETECT%" echo         }
>> "%PS_DETECT%" echo     } elseif ($nvGpu) {
>> "%PS_DETECT%" echo         $gpuName = $nvGpu.Name.Trim()
>> "%PS_DETECT%" echo         $vramMb = [math]::Round($nvGpu.AdapterRAM / 1MB)
>> "%PS_DETECT%" echo         if ($cudaTag -eq 'auto') { $cudaTag = 'cu130' }
>> "%PS_DETECT%" echo     }
>> "%PS_DETECT%" echo     if ($gpuName -match 'GT\s*(6\d\d^|710^|720^|730^|740)^|GTX\s*(6\d\d^|760^|770^|780)') {
>> "%PS_DETECT%" echo         if ($env:GPU_VENDOR.ToLower() -eq 'auto') {
>> "%PS_DETECT%" echo             $vendor = 'cpu'
>> "%PS_DETECT%" echo             $legacyWarn = 1
>> "%PS_DETECT%" echo         }
>> "%PS_DETECT%" echo     }
>> "%PS_DETECT%" echo } elseif ($vendor -eq 'amd' -and $amdGpu) {
>> "%PS_DETECT%" echo     $gpuName = $amdGpu.Name.Trim()
>> "%PS_DETECT%" echo     $vramMb = [math]::Round($amdGpu.AdapterRAM / 1MB)
>> "%PS_DETECT%" echo }
>> "%PS_DETECT%" echo Write-Output "DETECTED_VENDOR=$vendor"
>> "%PS_DETECT%" echo Write-Output "DETECTED_GPU=$gpuName"
>> "%PS_DETECT%" echo Write-Output "DETECTED_VRAM_MB=$vramMb"
>> "%PS_DETECT%" echo Write-Output "DETECTED_CUDA_TAG=$cudaTag"
>> "%PS_DETECT%" echo Write-Output "DETECTED_CPU=$cpu"
>> "%PS_DETECT%" echo Write-Output "DETECTED_CORES=$cores"
>> "%PS_DETECT%" echo Write-Output "DETECTED_RAM_GB=$ramGb"
>> "%PS_DETECT%" echo Write-Output "LEGACY_GPU_WARN=$legacyWarn"

for /f "usebackq tokens=1* delims==" %%A in (`powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_DETECT%"`) do (
    set "%%A=%%B"
)
del "%PS_DETECT%" >nul 2>&1

set "GPU_VENDOR=%DETECTED_VENDOR%"
set "GPU_NAME=%DETECTED_GPU%"
set "NVIDIA_CUDA_TAG=%DETECTED_CUDA_TAG%"
set /a "VRAM_GB=%DETECTED_VRAM_MB% / 1024"
set /a "BUILD_JOBS=%DETECTED_RAM_GB% / 3"
if %BUILD_JOBS% LSS 1 set "BUILD_JOBS=1"
if %BUILD_JOBS% GTR %DETECTED_CORES% set "BUILD_JOBS=%DETECTED_CORES%"

if /i "%GPU_VENDOR%"=="amd" if /i "%AMD_GPU_ARCH%"=="auto" (
    set "AMD_GPU_ARCH=gfx1100"
    echo %GPU_NAME% | findstr /i "9070" >nul && set "AMD_GPU_ARCH=gfx1201"
    echo %GPU_NAME% | findstr /i "9060" >nul && set "AMD_GPU_ARCH=gfx1200"
    echo %GPU_NAME% | findstr /i "8060S 8050S Halo" >nul && set "AMD_GPU_ARCH=gfx1151"
    echo %GPU_NAME% | findstr /i "890M 880M" >nul && set "AMD_GPU_ARCH=gfx1150"
    echo %GPU_NAME% | findstr /i "7900 W7900 W7800" >nul && set "AMD_GPU_ARCH=gfx1100"
    echo %GPU_NAME% | findstr /i "7800 7700" >nul && set "AMD_GPU_ARCH=gfx1101"
    echo %GPU_NAME% | findstr /i "7600 W7600 W7500" >nul && set "AMD_GPU_ARCH=gfx1102"
    echo %GPU_NAME% | findstr /i "780M 760M 740M" >nul && set "AMD_GPU_ARCH=gfx1103"
    echo %GPU_NAME% | findstr /i "6950 6900 6800 W6800" >nul && set "AMD_GPU_ARCH=gfx1030"
    echo %GPU_NAME% | findstr /i "6750 6700" >nul && set "AMD_GPU_ARCH=gfx1031"
    echo %GPU_NAME% | findstr /i "6650 6600 W6600" >nul && set "AMD_GPU_ARCH=gfx1032"
    echo %GPU_NAME% | findstr /i "6500 6400" >nul && set "AMD_GPU_ARCH=gfx1034"
    echo %GPU_NAME% | findstr /i "5700 5600" >nul && set "AMD_GPU_ARCH=gfx1010"
    echo %GPU_NAME% | findstr /i "5500" >nul && set "AMD_GPU_ARCH=gfx1012"
)

if /i "%GPU_VENDOR%"=="nvidia" if /i "%NVIDIA_CUDA_TAG%"=="auto" (
    set "NVIDIA_CUDA_TAG=cu130"
)

set "EXTRA_COMFY_FLAGS="
if /i "%GPU_VENDOR%"=="cpu" (
    set "EXTRA_COMFY_FLAGS=--cpu"
) else (
    if %DETECTED_VRAM_MB% GTR 0 (
        if %DETECTED_VRAM_MB% LEQ 6500 set "EXTRA_COMFY_FLAGS=--lowvram"
        if %DETECTED_VRAM_MB% GEQ 15500 if %DETECTED_RAM_GB% GEQ 30 set "EXTRA_COMFY_FLAGS=--highvram"
    )
)

echo   - Install Dir: %INSTALL_DIR%
echo   - Python Dir : %PYTHON_DIR% (Embedded Python %PY_VER%)
echo   - Backend    : %GPU_VENDOR%
echo   - CPU / RAM  : %DETECTED_CPU% (%DETECTED_CORES% threads, %DETECTED_RAM_GB% GB RAM)
echo   - GPU Model  : %GPU_NAME%
if "%LEGACY_GPU_WARN%"=="1" (
    echo   - Notice     : %GPU_NAME% uses legacy Kepler architecture ^(sm_30/35^), unsupported by modern CUDA PyTorch.
    echo                  Automatically switched to CPU mode ^(pass --gpu nvidia to override^).
)
if /i "%GPU_VENDOR%"=="amd" echo   - AMD Target : %AMD_GPU_ARCH%
if /i "%GPU_VENDOR%"=="nvidia" echo   - CUDA Tag   : %NVIDIA_CUDA_TAG%
if %DETECTED_VRAM_MB% GTR 0 echo   - GPU VRAM   : %VRAM_GB% GB (%DETECTED_VRAM_MB% MB)
echo   - Comfy Flags: --enable-manager %EXTRA_COMFY_FLAGS%

echo ==============================================================================
echo  3. Cloning or Updating ComfyUI Core (Current Folder)
echo ==============================================================================
set "GH_HOST=https://github.com"
set "COMFY_REPO=%GH_HOST%/Comfy-Org/ComfyUI.git"
set "LLAMA_REPO=%GH_HOST%/JamePeng/llama-cpp-python.git"

if exist "%INSTALL_DIR%\.git" (
    echo Updating existing ComfyUI installation at %INSTALL_DIR%...
    git -C "%INSTALL_DIR%" pull --ff-only
) else (
    echo Cloning ComfyUI into %INSTALL_DIR%...
    git clone --depth 1 "%COMFY_REPO%" "%INSTALL_DIR%"
)

cd /d "%INSTALL_DIR%"

echo ==============================================================================
echo  4. Installing or Updating PyTorch (%GPU_VENDOR%) into Embedded Python
echo ==============================================================================
set "AMD_HOST=https://stable.repo.amd.com/rocm"
set "ROCM_INDEX=%AMD_HOST%/whl-next/"
set "AMD_TORCH_INDEX=%AMD_HOST%/pytorch/whl-next/"
set "TORCH_WHL=https://download.pytorch.org/whl"

if /i "%GPU_VENDOR%"=="amd" (
    "%PYTHON_EXE%" -m pip install --upgrade "torch[device-%AMD_GPU_ARCH%]" "torchvision[device-%AMD_GPU_ARCH%]" "torchaudio" --index-url "%ROCM_INDEX%" --extra-index-url "%AMD_TORCH_INDEX%" --no-warn-script-location
) else if /i "%GPU_VENDOR%"=="nvidia" (
    "%PYTHON_EXE%" -m pip install --upgrade torch torchvision torchaudio --index-url "%TORCH_WHL%/%NVIDIA_CUDA_TAG%" --no-warn-script-location
) else (
    "%PYTHON_EXE%" -m pip install --upgrade torch torchvision torchaudio --index-url "%TORCH_WHL%/cpu" --no-warn-script-location
)

"%PYTHON_EXE%" -m pip install --upgrade -r requirements.txt --no-warn-script-location
"%PYTHON_EXE%" -m pip install --upgrade -r manager_requirements.txt --no-warn-script-location

echo ==============================================================================
echo  5. Checking llama-cpp-python (Skips build if already installed)
echo ==============================================================================
set "LLAMA_OK=0"
if "%REBUILD_LLAMA%"=="0" (
    "%PYTHON_EXE%" -c "import llama_cpp; from llama_cpp import Llama; print('Found existing llama-cpp-python')" >nul 2>&1 && set "LLAMA_OK=1"
)

if "%LLAMA_OK%"=="1" (
    echo Skipping llama-cpp-python installation (already installed). Pass --rebuild-llama to force rebuild.
) else (
    echo Installing llama-cpp-python for %GPU_VENDOR%...
    set "CMAKE_BUILD_PARALLEL_LEVEL=%BUILD_JOBS%"
    set "MAX_JOBS=%BUILD_JOBS%"
    if /i "%GPU_VENDOR%"=="nvidia" (
        set "CUDA_WHEEL_INDEX=%GH_HOST%/JamePeng/llama-cpp-python/releases/expanded_assets/latest"
        "%PYTHON_EXE%" -m pip install --upgrade --force-reinstall --no-cache-dir llama-cpp-python --extra-index-url "!CUDA_WHEEL_INDEX!" --no-warn-script-location || (
            set "CMAKE_ARGS=-DGGML_CUDA=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
            "%PYTHON_EXE%" -m pip install --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" --no-warn-script-location
        )
    ) else if /i "%GPU_VENDOR%"=="amd" (
        set "CMAKE_ARGS=-DGGML_VULKAN=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
        "%PYTHON_EXE%" -m pip install --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" --no-warn-script-location
    ) else (
        set "CMAKE_ARGS=-DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
        "%PYTHON_EXE%" -m pip install --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" --no-warn-script-location
    )
)

echo ==============================================================================
echo  6. Installing Missing & Updating Existing Custom Nodes
echo ==============================================================================
if not exist "%INSTALL_DIR%\custom_nodes" mkdir "%INSTALL_DIR%\custom_nodes"
cd /d "%INSTALL_DIR%\custom_nodes"

if /i "%GPU_VENDOR%"=="amd" (
    set "LLM_NODE=%GH_HOST%/abnajam/ComfyUI-llama-cpp_vlm-amd.git"
) else (
    set "LLM_NODE=%GH_HOST%/lihaoyun6/ComfyUI-llama-cpp_vlm.git"
)

set "NODES=%GH_HOST%/pixaroma/ComfyUI-Pixaroma.git %GH_HOST%/kijai/ComfyUI-KJNodes.git %GH_HOST%/cubiq/ComfyUI_essentials.git %GH_HOST%/rgthree/rgthree-comfy.git %GH_HOST%/pythongosssss/ComfyUI-Custom-Scripts.git %GH_HOST%/crystian/ComfyUI-Crystools.git %GH_HOST%/yolain/ComfyUI-Easy-Use.git %GH_HOST%/WASasquatch/was-node-suite-comfyui.git %LLM_NODE% %GH_HOST%/city96/ComfyUI-GGUF.git %GH_HOST%/ltdrdata/ComfyUI-Impact-Pack.git %GH_HOST%/ltdrdata/ComfyUI-Impact-Subpack.git %GH_HOST%/Fannovel16/comfyui_controlnet_aux.git %GH_HOST%/cubiq/ComfyUI_IPAdapter_plus.git %GH_HOST%/ssitu/ComfyUI_UltimateSDUpscale.git %GH_HOST%/Kosinkadink/ComfyUI-VideoHelperSuite.git %GH_HOST%/kijai/ComfyUI-WanVideoWrapper.git %GH_HOST%/Fannovel16/ComfyUI-Frame-Interpolation.git"

for %%R in (%NODES%) do (
    for %%F in ("%%~nR") do (
        if exist "%%~F\.git" (
            echo Updating %%~F...
            git -C "%%~F" pull --ff-only >nul 2>&1
        ) else if not exist "%%~F" (
            echo Cloning %%~F...
            git clone --depth 1 "%%R"
        )
        if exist "%%~F\requirements.txt" "%PYTHON_EXE%" -m pip install -r "%%~F\requirements.txt" --no-warn-script-location
        if exist "%%~F\install.py" "%PYTHON_EXE%" "%%~F\install.py"
    )
)

for /d %%D in ("%INSTALL_DIR%\custom_nodes\*") do (
    if exist "%%~fD\.git" (
        git -C "%%~fD" pull --ff-only >nul 2>&1
    )
)

for %%M in (checkpoints unet loras vae clip text_encoders controlnet upscale_models embeddings LLM) do (
    if not exist "%INSTALL_DIR%\models\%%M" mkdir "%INSTALL_DIR%\models\%%M"
)

echo ==============================================================================
echo  7. Verifying Setup & Generating Portable run.bat + Desktop Shortcut
echo ==============================================================================
cd /d "%INSTALL_DIR%"
"%PYTHON_EXE%" -c "import torch; print('PyTorch:', torch.__version__, '| CUDA/ROCm available:', torch.cuda.is_available(), '| Hardware: %GPU_NAME%')"

if not exist "%BASE_DIR%\run.bat" set "RETUNE_LAUNCH=1"
if "%RETUNE_LAUNCH%"=="1" (
    > "%BASE_DIR%\run.bat" (
        echo @echo off
        echo cd /d "%%~dp0"
        echo :: Portable ComfyUI Launcher using .\python_embeded ^(Auto-tuned for: %GPU_NAME%^)
        echo ".\python_embeded\python.exe" -s "ComfyUI\main.py" --windows-standalone-build --enable-manager %EXTRA_COMFY_FLAGS% --listen 127.0.0.1 --port 8188 %%*
        echo pause
    )
    echo Generated portable launch script: %BASE_DIR%\run.bat
)

:: Also generate a quick update.bat in the current folder
> "%BASE_DIR%\update.bat" (
    echo @echo off
    echo cd /d "%%~dp0"
    echo call "install_or_update_comfyui.bat" %%*
)

powershell -NoProfile -ExecutionPolicy Bypass -Command "$ws = New-Object -ComObject WScript.Shell; $s = $ws.CreateShortcut([Environment]::GetFolderPath('Desktop') + '\ComfyUI (%GPU_NAME%).lnk'); $s.TargetPath = '%BASE_DIR%\run.bat'; $s.WorkingDirectory = '%BASE_DIR%'; $s.IconLocation = 'shell32.dll,13'; $s.Save()"

echo ==============================================================================
echo  Portable Setup Complete for %GPU_NAME%!
echo    - Folder Layout : %BASE_DIR%\ComfyUI  and  %BASE_DIR%\python_embeded
echo    - Launch Script : %BASE_DIR%\run.bat
echo    - Update Script : %BASE_DIR%\update.bat
echo    - Desktop Icon  : Double-click 'ComfyUI (%GPU_NAME%)' on your Desktop
echo ==============================================================================
pause
