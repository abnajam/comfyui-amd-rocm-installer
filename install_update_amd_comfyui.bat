@echo off
setlocal DisableDelayedExpansion
title ComfyUI AMD ROCm + Vulkan Installer
set "ROOT=%~dp0"
set "COMFY=%ROOT%ComfyUI"
set "PY_DIR=%COMFY%\python_embeded"
set "PY=%PY_DIR%\python.exe"
set "NODES=%COMFY%\custom_nodes"
set "AMD_INDEX=https://stable.repo.amd.com/rocm/whl-next/"
set "FAILED=0"
set "PATH=%PY_DIR%;%PY_DIR%\Scripts;%PATH%"

echo ==============================================================
echo ComfyUI AMD ROCm + JamePeng Vulkan installer / repair
echo ==============================================================
where git >nul 2>&1
if errorlevel 1 goto NO_GIT
where curl >nul 2>&1
if errorlevel 1 goto NO_CURL
if not exist "%ROOT%gpu_helper.py" goto NO_FILES
if not exist "%ROOT%run_amd_gpu.bat" goto NO_FILES
if not exist "%ROOT%update_comfyui.bat" goto NO_FILES

set "GFX="
for /f "delims=" %%G in ('py -3 "%ROOT%gpu_helper.py" windows 2^>nul') do set "GFX=%%G"
if not defined GFX (
 for /f "delims=" %%G in ('python "%ROOT%gpu_helper.py" windows 2^>nul') do set "GFX=%%G"
)
if defined GFX goto GPU_READY
echo GPU was not detected. Select your exact GPU architecture:
echo [1] RX 6800 / 6900 / 6950        gfx1030
echo [2] RX 6700 / 6700 XT / 6750 XT gfx1031
echo [3] RX 6600 / 6600 XT / 6650 XT gfx1032
echo [4] RX 7600 / 7600 XT          gfx1102
echo [5] RX 7700 XT / 7800 XT       gfx1101
echo [6] RX 7900 GRE / XT / XTX      gfx1100
echo [7] RX 9070 / 9070 XT          gfx1201
echo [8] RX 9060 / 9060 XT          gfx1200
set /p "CHOICE=Select (1-8): "
call :MANUAL_GPU
if not defined GFX goto BAD_GPU
:GPU_READY
echo Selected AMD target: %GFX%

if exist "%COMFY%\.git" (
 echo [1/7] ComfyUI already exists. Updating safely...
 git -C "%COMFY%" pull --ff-only
 if errorlevel 1 echo [WARNING] Keeping local ComfyUI checkout due to git conflict/divergence.
) else (
 if exist "%COMFY%" goto BAD_FOLDER
 echo [1/7] Cloning ComfyUI...
 git clone https://github.com/Comfy-Org/ComfyUI.git "%COMFY%"
 if errorlevel 1 goto FAILED
)

if exist "%PY%" goto REUSE_PY
echo [2/7] Select embedded Python version:
echo [1] 3.12.10 [default]
echo [2] 3.13.12
echo [3] 3.11.9
set "PYVER=3.12.10"
set /p "PY_CHOICE=Choice (1-3, Enter=1): "
call :PY_MENU
if not defined PYVER goto FAILED
mkdir "%PY_DIR%" 2>nul
echo Downloading Python %PYVER%...
curl -fL --retry 2 -o "%COMFY%\python_embed.zip" "https://www.python.org/ftp/python/%PYVER%/python-%PYVER%-embed-amd64.zip"
if errorlevel 1 goto FAILED
tar -xf "%COMFY%\python_embed.zip" -C "%PY_DIR%"
if errorlevel 1 goto FAILED
del "%COMFY%\python_embed.zip"
goto PY_READY
:REUSE_PY
echo [2/7] Reusing embedded Python:
"%PY%" --version
if errorlevel 1 goto FAILED
:PY_READY

:: Enable user site and ComfyUI parent imports in embedded Python path.
for %%F in ("%PY_DIR%\python*._pth") do if exist "%%~fF" powershell -NoProfile -Command "$p='%%~fF'; $t=Get-Content -LiteralPath $p; $t=$t -replace '^#import site$','import site'; if($t -notcontains '..'){$t+= '..'}; Set-Content -LiteralPath $p -Value $t -Encoding ASCII"
"%PY%" -m pip --version >nul 2>&1
if errorlevel 1 (
 echo Installing pip...
 curl -fL --retry 2 -o "%PY_DIR%\get-pip.py" https://bootstrap.pypa.io/get-pip.py
 if errorlevel 1 goto FAILED
 "%PY%" "%PY_DIR%\get-pip.py" --no-warn-script-location
 if errorlevel 1 goto FAILED
 del "%PY_DIR%\get-pip.py"
)

copy /y "%ROOT%gpu_helper.py" "%COMFY%\gpu_helper.py" >nul
copy /y "%ROOT%run_amd_gpu.bat" "%COMFY%\run_amd_gpu.bat" >nul
copy /y "%ROOT%update_comfyui.bat" "%COMFY%\update_comfyui.bat" >nul

:: Preserve any existing working ROCm installation, regardless of version.
echo [3/7] Checking existing GPU acceleration...
"%PY%" "%COMFY%\gpu_helper.py" check >nul 2>&1
if not errorlevel 1 goto ROCM_READY
echo No functional ROCm torch detected. Repairing AMD wheel stack.
"%PY%" -m pip freeze > "%COMFY%\pip_before_rocm_repair.txt"
echo %GFX%>"%COMFY%\amd_gpu_target.txt"
"%PY%" -m pip install --upgrade pip wheel setuptools scikit-build-core cmake ninja cython --no-warn-script-location
if errorlevel 1 goto FAILED
:: pip --upgrade will NOT replace 2.16 CPU by 2.15 ROCm automatically.
:: Remove incompatible top-level wheels first. No Python or model files are removed.
"%PY%" -m pip uninstall -y torch torchvision torchaudio
if errorlevel 1 goto FAILED
"%PY%" -m pip install --index-url "%AMD_INDEX%" "torch[device-%GFX%]" "torchvision[device-%GFX%]" torchaudio --upgrade-strategy only-if-needed --no-warn-script-location
if errorlevel 1 goto FAILED
:: rocm_sdk init needs optional rocm-sdk-devel; the device wheel can work without it.
:ROCM_READY
"%PY%" "%COMFY%\gpu_helper.py" check
if errorlevel 1 goto FAILED
echo %GFX%>"%COMFY%\amd_gpu_target.txt"

:: Preserve ROCm packages when pip installs ComfyUI and node requirements.
pushd "%COMFY%"
"%PY%" -c "import importlib.metadata as m,pathlib; names=('torch','torchvision','torchaudio'); rows=[i.metadata['Name']+'=='+i.version for i in m.distributions() if i.metadata.get('Name','').lower().replace('_','-') in names or i.metadata.get('Name','').lower().replace('_','-').startswith(('rocm-','amd-torch-','amd-torchvision-'))]; pathlib.Path('rocm_constraints.txt').write_text('\n'.join(rows)+'\n'); print('Pinned ROCm stack:',len(rows))"
if errorlevel 1 goto FAILED_POP

echo [4/7] Installing ComfyUI and current Manager requirements...
"%PY%" -m pip install -r requirements.txt -c rocm_constraints.txt --upgrade-strategy only-if-needed
if errorlevel 1 goto FAILED_POP
if exist "manager_requirements.txt" (
 "%PY%" -m pip install -r manager_requirements.txt -c rocm_constraints.txt --upgrade-strategy only-if-needed
 if errorlevel 1 goto FAILED_POP
)

:: JamePeng Vulkan build: skip download/compile if installed and importable.
:: Override for a deliberate rebuild: set COMFY_REBUILD_LLAMA=1
echo [5/7] Checking installed llama-cpp-python before building...
if "%COMFY_REBUILD_LLAMA%"=="1" goto LLAMA_BUILD
"%PY%" -c "import importlib.metadata as m; import llama_cpp; print('llama-cpp-python installed:',m.version('llama-cpp-python'))"
if not errorlevel 1 goto LLAMA_READY
echo Installed llama-cpp-python was not found or could not import.
:LLAMA_BUILD
echo Building JamePeng llama-cpp-python Vulkan backend...
"%PY%" -m pip install --upgrade cmake ninja scikit-build-core cython -c rocm_constraints.txt
if errorlevel 1 echo [WARNING] Build tools update failed. Trying build anyway.
set "CMAKE_ARGS=-DGGML_VULKAN=ON -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=OFF"
"%PY%" -m pip install --no-cache-dir --no-deps --force-reinstall "llama-cpp-python @ git+https://github.com/JamePeng/llama-cpp-python.git"
if errorlevel 1 (
 echo [WARNING] Vulkan build failed. Check Vulkan SDK and MSVC Build Tools.
) else (
 echo [OK] JamePeng llama-cpp-python installed.
)
set "CMAKE_ARGS="
goto LLAMA_DONE
:LLAMA_READY
echo [INFO] Installed llama-cpp-python imports successfully. Skipping build.
:LLAMA_DONE

echo [6/7] Installing or updating essential custom nodes...
if not exist "%NODES%" mkdir "%NODES%"
call :NODE "city96/ComfyUI-GGUF" "ComfyUI-GGUF"
call :NODE "kijai/ComfyUI-KJNodes" "ComfyUI-KJNodes"
call :NODE "rgthree/rgthree-comfy" "rgthree-comfy"
call :NODE "crystian/ComfyUI-Crystools" "ComfyUI-Crystools"
call :NODE "ltdrdata/ComfyUI-Impact-Pack" "ComfyUI-Impact-Pack"
call :NODE "Fannovel16/comfyui_controlnet_aux" "comfyui_controlnet_aux"
call :NODE "ssitu/ComfyUI_UltimateSDUpscale" "ComfyUI_UltimateSDUpscale"
call :NODE "Kosinkadink/ComfyUI-VideoHelperSuite" "ComfyUI-VideoHelperSuite"
call :NODE "yolain/ComfyUI-Easy-Use" "ComfyUI-Easy-Use"
call :NODE "abnajam/ComfyUI-llama-cpp_vlm-amd" "ComfyUI-llama-cpp_vlm-amd"

echo [7/7] Checking ROCm GPU and dependencies...
"%PY%" -m pip check
if errorlevel 1 set "FAILED=1"
"%PY%" "%COMFY%\gpu_helper.py" check
if errorlevel 1 set "FAILED=1"
popd
if "%FAILED%"=="1" goto FAILED
echo.
echo [SUCCESS] Installed and GPU verified.
echo Start: %COMFY%\run_amd_gpu.bat
echo Update: %COMFY%\update_comfyui.bat
pause
exit /b 0

:NODE
if exist "%NODES%\%~2\.git" (
 git -C "%NODES%\%~2" pull --ff-only
 if errorlevel 1 (
  echo [WARNING] Cannot update %~2 - local changes or diverged branch.
  set "FAILED=1"
  exit /b 0
 )
) else (
 if exist "%NODES%\%~2" (
  echo [WARNING] %~2 exists without Git. Skipping.
  set "FAILED=1"
  exit /b 0
 )
 git clone "https://github.com/%~1.git" "%NODES%\%~2"
 if errorlevel 1 (
  set "FAILED=1"
  exit /b 0
 )
)
if exist "%NODES%\%~2\requirements.txt" (
 if /i "%~2"=="ComfyUI-llama-cpp_vlm-amd" (
  echo Keeping the existing JamePeng Vulkan build instead of CUDA wheels...
  "%PY%" -c "from pathlib import Path; p=Path(r'%NODES%\%~2\requirements.txt'); q=p.with_name('requirements_amd_filtered.txt'); q.write_text(''.join(x for x in p.read_text(encoding='utf-8-sig').splitlines(keepends=True) if 'llama-cpp-python' not in x.lower()),encoding='utf-8')"
  if errorlevel 1 set "FAILED=1"
  "%PY%" -m pip install -r "%NODES%\%~2\requirements_amd_filtered.txt" -c "%COMFY%\rocm_constraints.txt" --upgrade-strategy only-if-needed
 ) else (
  "%PY%" -m pip install -r "%NODES%\%~2\requirements.txt" -c "%COMFY%\rocm_constraints.txt" --upgrade-strategy only-if-needed
 )
 if errorlevel 1 set "FAILED=1"
)
exit /b 0

:MANUAL_GPU
if "%CHOICE%"=="1" set "GFX=gfx1030"
if "%CHOICE%"=="2" set "GFX=gfx1031"
if "%CHOICE%"=="3" set "GFX=gfx1032"
if "%CHOICE%"=="4" set "GFX=gfx1102"
if "%CHOICE%"=="5" set "GFX=gfx1101"
if "%CHOICE%"=="6" set "GFX=gfx1100"
if "%CHOICE%"=="7" set "GFX=gfx1201"
if "%CHOICE%"=="8" set "GFX=gfx1200"
exit /b 0
:PY_MENU
if "%PY_CHOICE%"=="2" set "PYVER=3.13.12"
if "%PY_CHOICE%"=="3" set "PYVER=3.11.9"
if not "%PY_CHOICE%"=="" if not "%PY_CHOICE%"=="1" if not "%PY_CHOICE%"=="2" if not "%PY_CHOICE%"=="3" set "PYVER="
exit /b 0
:FAILED_POP
popd
:FAILED
echo [ERROR] Setup or verification incomplete. See messages above.
pause
exit /b 1
:NO_GIT
echo [ERROR] Git for Windows not found.
goto FAILED
:NO_CURL
echo [ERROR] curl.exe not found.
goto FAILED
:NO_FILES
echo [ERROR] Keep all four supplied files together next to this installer.
goto FAILED
:BAD_FOLDER
echo [ERROR] ComfyUI path exists but is not a Git repository.
goto FAILED
:BAD_GPU
echo [ERROR] Invalid GPU selection.
goto FAILED
