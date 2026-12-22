@echo off
setlocal EnableDelayedExpansion
title ComfyUI Automated Installer ^& Updater (Windows 11 - python_embeded)

:: ==============================================================================
:: ComfyUI Automated Installer & Updater (Windows 11 - Portable python_embeded)
::
:: Features:
::   - Downloads & configures Python 3.12 Embeddable in %~dp0ComfyUI\python_embeded
::     (Uses official Python 3.12.10 Windows embeddable zip, the latest official
::      3.12 Windows binary build on python.org, as 3.12.11–3.12.16 are source-only)
::   - Bootstraps pip, site-packages, and Python C headers/libs (for C extensions)
::   - Installs/updates ComfyUI in %~dp0ComfyUI
::   - Auto-detects NVIDIA (with legacy Kepler GPU check), AMD, or CPU-only
::   - Preserves existing ROCm/CUDA PyTorch builds so custom nodes or re-runs never
::     overwrite them with CPU PyTorch (unless --reinstall-torch is passed)
::   - Tunes ComfyUI launch flags automatically from detected GPU, VRAM, and RAM
::   - Enforces numpy<=2.3.2 constraint and unified single-pass dependency install
::   - Replaces onnxruntime-gpu with CPU onnxruntime automatically in CPU mode
::   - Skips llama-cpp-python build if already functional (unless --rebuild-llama)
::   - Clones/updates ComfyUI + built-in Manager + all 18 custom nodes
::   - Generates run.bat, update.bat, and a Windows Desktop shortcut
::
:: Directory Layout Created Where You Run This Script:
::   .\ComfyUI\                  <- ComfyUI core, custom_nodes, and models
::   .\ComfyUI\python_embeded\   <- Standalone Python 3.12 + PyTorch + packages
::   .\ComfyUI\run.bat           <- Portable launcher (.\python_embeded\python.exe -s main.py)
::   .\ComfyUI\update.bat        <- Quick updater shortcut
::
:: Usage:
::   install_or_update_comfyui.bat                     (Full auto-detect)
::   install_or_update_comfyui.bat --gpu amd           (Force AMD)
::   install_or_update_comfyui.bat --gpu nvidia        (Force NVIDIA)
::   install_or_update_comfyui.bat --gpu cpu           (Force CPU-only)
::   install_or_update_comfyui.bat --arch gfx1100      (Override AMD gfx target)
::   install_or_update_comfyui.bat --cuda cu132        (Override CUDA tag: cu132/cu130/cu126)
::   install_or_update_comfyui.bat --reinstall-torch   (Force reinstall/upgrade PyTorch)
::   install_or_update_comfyui.bat --rebuild-llama     (Force recompile llama.cpp)
::   install_or_update_comfyui.bat --retune-launch     (Regenerate run.bat)
:: ==============================================================================

set "BASE_DIR=%~dp0"
if "%BASE_DIR:~-1%"=="\" set "BASE_DIR=%BASE_DIR:~0,-1%"
set "INSTALL_DIR=%BASE_DIR%\ComfyUI"
set "PY_DIR=%INSTALL_DIR%\python_embeded"
set "PY_EXE=%PY_DIR%\python.exe"
:: Python 3.12.16 is source-only; 3.12.10 is the latest official Windows binary/embeddable release
set "PY_VER=3.12.10"

set "GPU_VENDOR=auto"
set "AMD_GPU_ARCH=auto"
set "NVIDIA_CUDA_TAG=auto"
set "REINSTALL_TORCH=0"
set "REBUILD_LLAMA=0"
set "RETUNE_LAUNCH=0"

:parse_args
if "%~1"=="" goto :args_done
if /i "%~1"=="--reinstall-torch" (set "REINSTALL_TORCH=1" & shift & goto :parse_args)
if /i "%~1"=="--rebuild-llama" (set "REBUILD_LLAMA=1" & shift & goto :parse_args)
if /i "%~1"=="--retune-launch" (set "RETUNE_LAUNCH=1" & shift & goto :parse_args)
if /i "%~1"=="--gpu" (set "GPU_VENDOR=%~2" & shift & shift & goto :parse_args)
if /i "%~1"=="--arch" (set "AMD_GPU_ARCH=%~2" & shift & shift & goto :parse_args)
if /i "%~1"=="--cuda" (set "NVIDIA_CUDA_TAG=%~2" & shift & shift & goto :parse_args)
echo Unknown option: %~1
exit /b 1
:args_done

echo ==============================================================================
echo  1. Checking Core Tools (Git, CMake, FFmpeg)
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

:: Refresh PATH after potential winget installs
for /f "tokens=2*" %%A in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v Path 2^>nul') do set "SYS_PATH=%%B"
for /f "tokens=2*" %%A in ('reg query "HKCU\Environment" /v Path 2^>nul') do set "USR_PATH=%%B"
set "PATH=%PY_DIR%;%PY_DIR%\Scripts;%SYS_PATH%;%USR_PATH%;C:\Program Files\Git\cmd;C:\Program Files\CMake\bin;%PATH%"

echo ==============================================================================
echo  2. Profiling Hardware (CPU, RAM, GPU Model, VRAM)
echo ==============================================================================

set "DETECTED_VENDOR=cpu"
set "DETECTED_GPU=None (CPU-Only Mode)"
set "DETECTED_VRAM_MB=0"
set "DETECTED_CUDA_TAG=cu130"
set "DETECTED_CPU=CPU"
set "DETECTED_CORES=%NUMBER_OF_PROCESSORS%"
set "PHYS_CORES=%NUMBER_OF_PROCESSORS%"
set "DETECTED_RAM_GB=16"
set "LEGACY_GPU_WARN=0"

set "PS_DETECT=%TEMP%\comfy_hw_detect.ps1"
if exist "%PS_DETECT%" del "%PS_DETECT%" >nul 2>&1

>> "%PS_DETECT%" echo $cpuObj = Get-CimInstance Win32_Processor ^| Select-Object -First 1
>> "%PS_DETECT%" echo $cpu = $cpuObj.Name.Trim()
>> "%PS_DETECT%" echo $physCores = $cpuObj.NumberOfCores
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
>> "%PS_DETECT%" echo     try {
>> "%PS_DETECT%" echo         $regVram = (Get-ItemProperty -Path 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*' -Name 'HardwareInformation.qwMemorySize' -ErrorAction SilentlyContinue ^| Select-Object -First 1).'HardwareInformation.qwMemorySize'
>> "%PS_DETECT%" echo         if ($regVram -gt 0) { $vramMb = [math]::Round($regVram / 1MB) }
>> "%PS_DETECT%" echo     } catch {}
>> "%PS_DETECT%" echo }
>> "%PS_DETECT%" echo Write-Output "DETECTED_VENDOR=$vendor"
>> "%PS_DETECT%" echo Write-Output "DETECTED_GPU=$gpuName"
>> "%PS_DETECT%" echo Write-Output "DETECTED_VRAM_MB=$vramMb"
>> "%PS_DETECT%" echo Write-Output "DETECTED_CUDA_TAG=$cudaTag"
>> "%PS_DETECT%" echo Write-Output "DETECTED_CPU=$cpu"
>> "%PS_DETECT%" echo Write-Output "PHYS_CORES=$physCores"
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

:: Build hardware-tuned ComfyUI launch flags based on detected vendor, GPU architecture, VRAM, and RAM
set "EXTRA_COMFY_FLAGS="
if /i "%GPU_VENDOR%"=="cpu" (
    set "EXTRA_COMFY_FLAGS=--cpu --mmap-torch-files --fp16-unet --fp32-vae --cache-lru 2 --use-pytorch-cross-attention --preview-method latent2rgb"
) else if /i "%GPU_VENDOR%"=="amd" (
    :: RDNA1/RDNA2 (gfx10xx) lacks native FlashAttention on Windows ROCm; use quad/pytorch cross-attention
    echo %AMD_GPU_ARCH% | findstr /b /i "gfx10" >nul && (
        set "EXTRA_COMFY_FLAGS=--use-quad-cross-attention --fp16-unet --fp32-vae"
    ) || (
        set "EXTRA_COMFY_FLAGS=--use-pytorch-cross-attention --fp16-unet"
    )
    if %DETECTED_VRAM_MB% GTR 0 (
        if %DETECTED_VRAM_MB% LEQ 6500 (
            set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --lowvram"
        ) else if %DETECTED_VRAM_MB% LEQ 10500 (
            set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --reserve-vram 1.0"
        ) else if %DETECTED_VRAM_MB% GEQ 15500 if %DETECTED_RAM_GB% GEQ 30 (
            set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --highvram"
        )
    )
    if %DETECTED_RAM_GB% LEQ 16 (
        set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --disable-pinned-memory --cache-none"
    )
    set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --preview-method auto"
) else if /i "%GPU_VENDOR%"=="nvidia" (
    if %DETECTED_VRAM_MB% GTR 0 (
        if %DETECTED_VRAM_MB% LEQ 6500 (
            set "EXTRA_COMFY_FLAGS=--lowvram"
        ) else if %DETECTED_VRAM_MB% GEQ 15500 if %DETECTED_RAM_GB% GEQ 30 (
            set "EXTRA_COMFY_FLAGS=--highvram"
        )
    )
    if %DETECTED_RAM_GB% LEQ 16 (
        set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --disable-pinned-memory"
    )
    set "EXTRA_COMFY_FLAGS=!EXTRA_COMFY_FLAGS! --preview-method auto"
)

echo   - Install Dir: %INSTALL_DIR%
echo   - Python Env : %PY_DIR% (Python %PY_VER% Embeddable)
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
echo  3. Cloning or Updating ComfyUI Core ^& Setting Up ComfyUI\python_embeded
echo ==============================================================================
set "GH_HOST=https://github.com"
set "COMFY_REPO=%GH_HOST%/Comfy-Org/ComfyUI.git"
set "LLAMA_REPO=%GH_HOST%/JamePeng/llama-cpp-python.git"

if exist "%INSTALL_DIR%\.git" (
    echo Updating ComfyUI in %INSTALL_DIR%...
    git -C "%INSTALL_DIR%" fetch --depth 1 origin main
    git -C "%INSTALL_DIR%" reset --hard origin/main
) else (
    echo Cloning ComfyUI into %INSTALL_DIR%...
    git clone --depth 1 "%COMFY_REPO%" "%INSTALL_DIR%"
)

if not exist "%PY_EXE%" (
    echo Downloading Python %PY_VER% Embeddable ^(latest official 3.12 Windows binary^) into %PY_DIR%...
    if not exist "%PY_DIR%" mkdir "%PY_DIR%"
    set "PY_ZIP=%TEMP%\python-%PY_VER%-embed-amd64.zip"
    set "PY_URL=https://www.python.org/ftp/python/%PY_VER%/python-%PY_VER%-embed-amd64.zip"
    curl -f -L -sS "!PY_URL!" -o "!PY_ZIP!"
    if errorlevel 1 (
        echo ERROR: Failed to download python-%PY_VER%-embed-amd64.zip.
        exit /b 1
    )
    tar -xf "!PY_ZIP!" -C "%PY_DIR%"
    del "!PY_ZIP!" >nul 2>&1
) else (
    echo Reusing existing python_embeded at %PY_DIR%...
)

:: Configure python312._pth to enable site-packages and parent ComfyUI imports (..)
for %%F in ("%PY_DIR%\python*._pth") do (
    findstr /x /c:".." "%%~fF" >nul 2>&1 || (
        echo Configuring %%~nxF for site-packages and ComfyUI...
        powershell -NoProfile -Command "$p='%%~fF'; $c=(Get-Content $p) -replace '^#import site','import site'; if ($c -notcontains '..') { $c = @('..') + $c }; Set-Content -Path $p -Value $c"
    )
)

:: Install Python C headers & libs (include/ and libs/) from NuGet package so C extensions like llama-cpp-python can compile
if not exist "%PY_DIR%\include\Python.h" (
    echo Fetching Python %PY_VER% C headers and libraries for C++ builds...
    set "PY_NUGET=%TEMP%\python.%PY_VER%.nupkg.zip"
    set "PY_NUGET_DIR=%TEMP%\py_nuget_extract"
    set "NUGET_URL=https://www.nuget.org/api/v2/package/python/%PY_VER%"
    curl -f -L -sS "!NUGET_URL!" -o "!PY_NUGET!"
    if exist "!PY_NUGET!" (
        if exist "!PY_NUGET_DIR!" rmdir /s /q "!PY_NUGET_DIR!"
        mkdir "!PY_NUGET_DIR!"
        tar -xf "!PY_NUGET!" -C "!PY_NUGET_DIR!" >nul 2>&1
        if exist "!PY_NUGET_DIR!\tools\include" xcopy /E /I /Y /Q "!PY_NUGET_DIR!\tools\include" "%PY_DIR%\include\" >nul
        if exist "!PY_NUGET_DIR!\tools\libs" xcopy /E /I /Y /Q "!PY_NUGET_DIR!\tools\libs" "%PY_DIR%\libs\" >nul
        rmdir /s /q "!PY_NUGET_DIR!" >nul 2>&1
        del "!PY_NUGET!" >nul 2>&1
    )
)

:: Bootstrap pip in python_embeded if missing
"%PY_EXE%" -m pip --version >nul 2>&1
if errorlevel 1 (
    echo Bootstrapping pip into python_embeded...
    set "GET_PIP=%TEMP%\get-pip.py"
    set "PIP_URL=https://bootstrap.pypa.io/get-pip.py"
    curl -f -L -sS "!PIP_URL!" -o "!GET_PIP!"
    "%PY_EXE%" "!GET_PIP!" --no-warn-script-location
    del "!GET_PIP!" >nul 2>&1
)

cd /d "%INSTALL_DIR%"

:: Pin NumPy <= 2.3.2 so llama-cpp-python and custom nodes never conflict or ping-pong
> "%INSTALL_DIR%\constraints.txt" (
    echo numpy^<=2.3.2,^>=1.26.4
)

"%PY_EXE%" -m pip install --no-warn-script-location --upgrade pip wheel setuptools packaging ninja cmake

echo ==============================================================================
echo  4. Checking ^& Installing PyTorch (%GPU_VENDOR%) into ComfyUI\python_embeded
echo ==============================================================================
set "ROCM_SUB=stable.repo"
set "ROCM_DOM=amd.com"
set "AMD_HOST=https://%ROCM_SUB%.%ROCM_DOM%/rocm"
set "ROCM_INDEX=%AMD_HOST%/whl-next/"
set "AMD_TORCH_INDEX=%AMD_HOST%/pytorch/whl-next/"
set "TORCH_SUB=download"
set "TORCH_WHL=https://%TORCH_SUB%.pytorch.org/whl"

:: Check if a GPU-accelerated PyTorch (ROCm/HIP or CUDA) is already installed
set "EXISTING_TORCH_TYPE=none"
set "EXISTING_TORCH_VER="
for /f "usebackq tokens=1,2 delims=|" %%A in (`"%PY_EXE%" -c "import torch; v=torch.__version__; hip=getattr(torch.version,'hip',None); cuda=getattr(torch.version,'cuda',None); t='rocm' if (hip or 'rocm' in v) else ('cuda' if (cuda or '+cu' in v) else 'cpu'); print(t+'|'+v)" 2^>nul`) do (
    set "EXISTING_TORCH_TYPE=%%A"
    set "EXISTING_TORCH_VER=%%B"
)

set "SKIP_TORCH_INSTALL=0"
if "%REINSTALL_TORCH%"=="0" (
    if /i "%EXISTING_TORCH_TYPE%"=="rocm" (
        echo Found existing PyTorch ROCm ^(%EXISTING_TORCH_VER%^) -- skipping PyTorch download so ROCm build is preserved.
        echo ^(Pass --reinstall-torch to force reinstall/upgrade.^)
        set "SKIP_TORCH_INSTALL=1"
    ) else if /i "%EXISTING_TORCH_TYPE%"=="cuda" (
        echo Found existing PyTorch CUDA ^(%EXISTING_TORCH_VER%^) -- skipping PyTorch download so CUDA build is preserved.
        echo ^(Pass --reinstall-torch to force reinstall/upgrade.^)
        set "SKIP_TORCH_INSTALL=1"
    )
)

if "%SKIP_TORCH_INSTALL%"=="0" (
    if /i "%GPU_VENDOR%"=="amd" (
        "%PY_EXE%" -m pip install --no-warn-script-location --upgrade "torch[device-%AMD_GPU_ARCH%]" "torchvision[device-%AMD_GPU_ARCH%]" "torchaudio" -c "%INSTALL_DIR%\constraints.txt" --index-url "%ROCM_INDEX%"
    ) else if /i "%GPU_VENDOR%"=="nvidia" (
        "%PY_EXE%" -m pip install --no-warn-script-location --upgrade torch torchvision torchaudio -c "%INSTALL_DIR%\constraints.txt" --index-url "%TORCH_WHL%/%NVIDIA_CUDA_TAG%"
    ) else (
        "%PY_EXE%" -m pip install --no-warn-script-location --upgrade torch torchvision torchaudio -c "%INSTALL_DIR%\constraints.txt" --index-url "%TORCH_WHL%/cpu"
        "%PY_EXE%" -m pip install --no-warn-script-location --upgrade onnxruntime -c "%INSTALL_DIR%\constraints.txt"
    )
)

:: Lock currently installed torch/torchvision/torchaudio versions into constraints.txt
:: so requirements.txt or custom nodes can NEVER replace ROCm/CUDA PyTorch with CPU PyTorch!
"%PY_EXE%" -c "import importlib.metadata as m; pkgs=['torch','torchvision','torchaudio']; lines=['numpy<=2.3.2,>=1.26.4']+[f'{p}=={m.version(p)}' for p in pkgs if p in {d.metadata['Name'].lower() for d in m.distributions()}]; open(r'%INSTALL_DIR%\constraints.txt','w').write('\n'.join(lines)+'\n'); print('Locked constraints:', ', '.join(lines))"

"%PY_EXE%" -m pip install --no-warn-script-location --upgrade -r requirements.txt -c "%INSTALL_DIR%\constraints.txt"
"%PY_EXE%" -m pip install --no-warn-script-location --upgrade -r manager_requirements.txt -c "%INSTALL_DIR%\constraints.txt"

echo ==============================================================================
echo  5. Checking llama-cpp-python (Skips build if already installed)
echo ==============================================================================
set "LLAMA_OK=0"
if "%REBUILD_LLAMA%"=="0" (
    "%PY_EXE%" -c "import llama_cpp" >nul 2>&1 && set "LLAMA_OK=1"
)

if "%LLAMA_OK%"=="1" (
    echo Skipping llama-cpp-python installation ^(already installed^). Pass --rebuild-llama to force rebuild.
    goto :step6_nodes
)

echo Installing llama-cpp-python for %GPU_VENDOR%...
set "CMAKE_BUILD_PARALLEL_LEVEL=%BUILD_JOBS%"
set "MAX_JOBS=%BUILD_JOBS%"

if /i "%GPU_VENDOR%"=="nvidia" (
    set "CUDA_WHEEL_INDEX=%GH_HOST%/JamePeng/llama-cpp-python/releases/expanded_assets/latest"
    "%PY_EXE%" -m pip install --no-warn-script-location --upgrade --force-reinstall --no-cache-dir llama-cpp-python -c "%INSTALL_DIR%\constraints.txt" --extra-index-url "!CUDA_WHEEL_INDEX!"
    if errorlevel 1 (
        set "CMAKE_ARGS=-DGGML_CUDA=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
        "%PY_EXE%" -m pip install --no-warn-script-location --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" -c "%INSTALL_DIR%\constraints.txt"
    )
    goto :step6_nodes
)

if /i "%GPU_VENDOR%"=="amd" (
    set "CMAKE_ARGS=-DGGML_VULKAN=on -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
    "%PY_EXE%" -m pip install --no-warn-script-location --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" -c "%INSTALL_DIR%\constraints.txt"
    goto :step6_nodes
)

set "CMAKE_ARGS=-DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
"%PY_EXE%" -m pip install --no-warn-script-location --upgrade --force-reinstall --no-cache-dir "llama-cpp-python @ git+%LLAMA_REPO%" -c "%INSTALL_DIR%\constraints.txt"

:step6_nodes
echo ==============================================================================
echo  6. Installing Missing ^& Updating Existing Custom Nodes (Unified Pass)
echo ==============================================================================
if not exist "%INSTALL_DIR%\custom_nodes" mkdir "%INSTALL_DIR%\custom_nodes"
cd /d "%INSTALL_DIR%\custom_nodes"

if /i "%GPU_VENDOR%"=="amd" (
    set "LLM_NODE=%GH_HOST%/abnajam/ComfyUI-llama-cpp_vlm-amd.git"
) else (
    set "LLM_NODE=%GH_HOST%/lihaoyun6/ComfyUI-llama-cpp_vlm.git"
)

set "NODES=%GH_HOST%/pixaroma/ComfyUI-Pixaroma.git %GH_HOST%/kijai/ComfyUI-KJNodes.git %GH_HOST%/cubiq/ComfyUI_essentials.git %GH_HOST%/rgthree/rgthree-comfy.git %GH_HOST%/pythongosssss/ComfyUI-Custom-Scripts.git %GH_HOST%/crystian/ComfyUI-Crystools.git %GH_HOST%/yolain/ComfyUI-Easy-Use.git %GH_HOST%/WASasquatch/was-node-suite-comfyui.git %LLM_NODE% %GH_HOST%/city96/ComfyUI-GGUF.git %GH_HOST%/ltdrdata/ComfyUI-Impact-Pack.git %GH_HOST%/ltdrdata/ComfyUI-Impact-Subpack.git %GH_HOST%/Fannovel16/comfyui_controlnet_aux.git %GH_HOST%/cubiq/ComfyUI_IPAdapter_plus.git %GH_HOST%/ssitu/ComfyUI_UltimateSDUpscale.git %GH_HOST%/Kosinkadink/ComfyUI-VideoHelperSuite.git %GH_HOST%/kijai/ComfyUI-WanVideoWrapper.git %GH_HOST%/Fannovel16/ComfyUI-Frame-Interpolation.git"

set "REQ_ARGS="
for %%R in (%NODES%) do (
    for %%F in ("%%~nR") do (
        if exist "%%~F\.git" (
            echo Updating %%~F...
            git -C "%%~F" pull --ff-only >nul 2>&1
        ) else if not exist "%%~F" (
            echo Cloning %%~F...
            git clone --depth 1 "%%R"
        )
        if exist "%%~F\requirements.txt" (
            if /i "%GPU_VENDOR%"=="cpu" (
                "%PY_EXE%" -c "p=r'%%~F\requirements.txt'; t=open(p,encoding='utf-8').read().replace('onnxruntime-gpu','onnxruntime'); open(p,'w',encoding='utf-8').write(t)"
            )
            set "REQ_ARGS=!REQ_ARGS! -r "%%~F\requirements.txt""
        )
    )
)

if defined REQ_ARGS (
    echo Installing all custom node dependencies in one unified pass...
    "%PY_EXE%" -m pip install --no-warn-script-location !REQ_ARGS! -c "%INSTALL_DIR%\constraints.txt"
)

for %%R in (%NODES%) do (
    for %%F in ("%%~nR") do (
        if exist "%%~F\install.py" "%PY_EXE%" "%%~F\install.py"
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
echo  7. Verifying Setup ^& Generating Portable run.bat + Desktop Shortcut
echo ==============================================================================
cd /d "%INSTALL_DIR%"
"%PY_EXE%" -c "import torch; print('PyTorch:', torch.__version__, '| CUDA/ROCm available:', torch.cuda.is_available(), '| Hardware: %GPU_NAME%')"

if not exist "%INSTALL_DIR%\run.bat" set "RETUNE_LAUNCH=1"
if not "%RETUNE_LAUNCH%"=="1" goto :skip_run_bat

> "%INSTALL_DIR%\run.bat" (
    echo @echo off
    echo title ComfyUI - !DETECTED_CPU! ^(%DETECTED_RAM_GB%GB RAM - %GPU_VENDOR%^)
    echo cd /d "%%~dp0"
    echo set "PATH=%%~dp0python_embeded;%%~dp0python_embeded\Scripts;%%PATH%%"
    if /i "%GPU_VENDOR%"=="cpu" (
        echo.
        echo :: 1. Pin CPU threads to physical cores ^(%PHYS_CORES% cores^)
        echo set OMP_NUM_THREADS=%PHYS_CORES%
        echo set MKL_NUM_THREADS=%PHYS_CORES%
        echo set OPENBLAS_NUM_THREADS=%PHYS_CORES%
        echo.
        echo :: 2. Block PyTorch from touching legacy/incompatible GPUs
        echo set "CUDA_VISIBLE_DEVICES="
        echo.
        echo :: 3. OpenVINO disk caching ^& space-safe temp paths
        echo set "OV_CACHE_DIR=%%~dp0ov_cache"
        echo set "OV_TMP_DIR=%%~dp0ov_tmp"
        echo if not exist "%%OV_CACHE_DIR%%" mkdir "%%OV_CACHE_DIR%%"
        echo if not exist "%%OV_TMP_DIR%%" mkdir "%%OV_TMP_DIR%%"
        echo set "TEMP=%%OV_TMP_DIR%%"
        echo set "TMP=%%OV_TMP_DIR%%"
        echo set "USERNAME=User"
        echo set TORCHDYNAMO_SUPPRESS_ERRORS=1
        echo.
        echo :: 4. Load MSVC C++ compiler if installed ^(for OpenVINO/Inductor^)
        echo for %%%%V in ^(2022 2019 18^) do ^(
        echo     for %%%%E in ^(BuildTools Community Professional Enterprise^) do ^(
        echo         if exist "C:\Program Files\Microsoft Visual Studio\%%%%V\%%%%E\VC\Auxiliary\Build\vcvars64.bat" ^(
        echo             call "C:\Program Files\Microsoft Visual Studio\%%%%V\%%%%E\VC\Auxiliary\Build\vcvars64.bat" ^>nul 2^>^&1
        echo         ^)
        echo     ^)
        echo ^)
        echo.
        echo echo Starting ComfyUI ^(CPU / OpenVINO Mode^)...
        echo .\python_embeded\python.exe -s main.py --enable-manager %EXTRA_COMFY_FLAGS% --auto-launch --listen 127.0.0.1 --port 8188 %%*
    ) else if /i "%GPU_VENDOR%"=="amd" (
        echo.
        echo :: AMD ROCm / MIOpen tuning for %GPU_NAME% ^(%AMD_GPU_ARCH%^)
        echo set MIOPEN_FIND_MODE=FAST
        echo set MIOPEN_LOG_LEVEL=3
        echo.
        echo echo Starting ComfyUI ^(!GPU_NAME! - %AMD_GPU_ARCH% / %VRAM_GB%GB VRAM^)...
        echo .\python_embeded\python.exe -s main.py --enable-manager %EXTRA_COMFY_FLAGS% --auto-launch --listen 127.0.0.1 --port 8188 %%*
    ) else (
        echo.
        echo echo Starting ComfyUI ^(!GPU_NAME! - %GPU_VENDOR% / %VRAM_GB%GB VRAM^)...
        echo .\python_embeded\python.exe -s main.py --enable-manager %EXTRA_COMFY_FLAGS% --auto-launch --listen 127.0.0.1 --port 8188 %%*
    )
    echo.
    echo pause
)
echo Generated hardware-tuned launch script: %INSTALL_DIR%\run.bat

:skip_run_bat
:: Generate update.bat inside ComfyUI
> "%INSTALL_DIR%\update.bat" (
    echo @echo off
    echo cd /d "%%~dp0.."
    echo call "%~nx0" %%*
)

:: Create Desktop shortcut pointing to ComfyUI\run.bat
set "VBS_LNK=%TEMP%\make_comfy_lnk.vbs"
> "%VBS_LNK%" (
    echo Set ws = CreateObject("WScript.Shell"^)
    echo desktop = ws.SpecialFolders("Desktop"^)
    echo Set s = ws.CreateShortcut(desktop ^& "\ComfyUI (!GPU_NAME!).lnk"^)
    echo s.TargetPath = "%INSTALL_DIR%\run.bat"
    echo s.WorkingDirectory = "%INSTALL_DIR%"
    echo s.IconLocation = "shell32.dll,13"
    echo s.Save
)
cscript //nologo "%VBS_LNK%"
del "%VBS_LNK%" >nul 2>&1

echo ==============================================================================
echo  Setup Complete for !GPU_NAME!!
echo    - Folder Layout : %INSTALL_DIR%  and  %PY_DIR%
echo    - Launch Script : %INSTALL_DIR%\run.bat
echo    - Update Script : %INSTALL_DIR%\update.bat
echo    - Desktop Icon  : Double-click 'ComfyUI (!GPU_NAME!)' on your Desktop
echo ==============================================================================
pause
