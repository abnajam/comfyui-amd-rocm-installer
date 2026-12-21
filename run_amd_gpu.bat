@echo off
setlocal DisableDelayedExpansion
title ComfyUI AMD ROCm - Isolated HIP Launcher
cd /d "%~dp0"
set "COMFY_DIR=%CD%"
set "PY_EXE=%COMFY_DIR%\python_embeded\python.exe"

:: Isolate Python and HIP from an older global ROCm/ZLUDA installation.
:: All changes are local to this process and its children.
set "HIP_PATH="
set "ROCM_PATH="
set "HSA_OVERRIDE_GFX_VERSION="
set "PYTHONHOME="
set "PYTHONPATH="
set "PYTORCH_ALLOC_CONF="
set "PYTORCH_CUDA_ALLOC_CONF="
set "HSA_ENABLE_SDMA="
set "MIOPEN_FIND_MODE="
set "MIOPEN_LOG_LEVEL="
set "TORCH_ROCM_AOTRITON_ENABLE_EXPERIMENTAL="

:: Default: isolate PATH from older HIP/ZLUDA DLLs.
:: COMFY_KEEP_SYSTEM_PATH=1 restores non-isolated PATH for third-party tools.
if "%COMFY_KEEP_SYSTEM_PATH%"=="1" (
 set "PATH=%COMFY_DIR%\python_embeded;%COMFY_DIR%\python_embeded\Scripts;%PATH%"
) else (
 set "PATH=%COMFY_DIR%\python_embeded;%COMFY_DIR%\python_embeded\Scripts;%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\Wbem"
 if exist "%ProgramFiles%\Git\cmd\git.exe" set "PATH=%COMFY_DIR%\python_embeded;%COMFY_DIR%\python_embeded\Scripts;%SystemRoot%\System32;%SystemRoot%;%SystemRoot%\System32\Wbem;%ProgramFiles%\Git\cmd"
)

:: Optional RX 6700 stability profile. Enable only if default mode crashes:
:: set COMFY_RDNA2_SAFE=1 before starting this launcher.
set "STABILITY_ARGS="
if "%COMFY_RDNA2_SAFE%"=="1" (
 set "HSA_ENABLE_SDMA=0"
 set "MIOPEN_FIND_MODE=3"
 set "MIOPEN_LOG_LEVEL=3"
 set "STABILITY_ARGS=--use-quad-cross-attention --disable-async-offload --disable-pinned-memory --disable-cuda-malloc --disable-dynamic-vram"
)

:: Optional RAM-saving profile for 10 GB VRAM / 16 GB system RAM:
:: set COMFY_LOWMEM=1 before starting this launcher.
set "MEM_ARGS="
if "%COMFY_LOWMEM%"=="1" set "MEM_ARGS=--lowvram --cache-none"

if not exist "%PY_EXE%" goto NO_PY
if not exist "%COMFY_DIR%\main.py" goto NO_MAIN
if not exist "%COMFY_DIR%\gpu_helper.py" goto NO_HELPER

echo ==============================================================
echo ComfyUI AMD ROCm - isolated from global HIP/ZLUDA paths
echo ==============================================================
echo.
echo Detecting AMD GPU and verifying real HIP computation...
set "GPU_ARGS="
for /f "usebackq delims=" %%A in (`""%PY_EXE%" "%COMFY_DIR%\gpu_helper.py" launch"`) do set "GPU_ARGS=%%A"
if not defined GPU_ARGS (
 echo [ERROR] HIP could not execute on the AMD GPU.
 echo [TIP] Check torch version and run the installer to repair CPU-only torch.
 goto FAILED
)

:: The helper returns --cuda-device, --use-pytorch-cross-attention, and --enable-manager.
:: Quad attention is mutually exclusive with PyTorch attention, so replace the
:: default setting rather than appending both in stability mode.
if "%COMFY_RDNA2_SAFE%"=="1" (
 set "GPU_ARGS=%GPU_ARGS: --use-pytorch-cross-attention=%"
)

echo Selected GPU: %GPU_ARGS%
echo Stability mode: %COMFY_RDNA2_SAFE%
echo Low-memory mode: %COMFY_LOWMEM%
echo Local UI: http://127.0.0.1:8188
echo.
:: Keep core precision automatic and leave normal cache/VRAM behavior enabled.
:: --windows-standalone-build automatically opens the browser.
"%PY_EXE%" -s "%COMFY_DIR%\main.py" --windows-standalone-build --reserve-vram 1.0 --preview-method auto %GPU_ARGS% %STABILITY_ARGS% %MEM_ARGS% %COMFY_EXTRA_ARGS% %*
if errorlevel 1 goto FAILED
echo ComfyUI stopped normally.
pause
exit /b 0

:NO_PY
echo [ERROR] Embedded Python missing.
goto FAILED
:NO_MAIN
echo [ERROR] ComfyUI main.py missing.
goto FAILED
:NO_HELPER
echo [ERROR] gpu_helper.py missing.
goto FAILED
:FAILED
echo.
echo [ERROR] ComfyUI failed to start.
pause
exit /b 1
