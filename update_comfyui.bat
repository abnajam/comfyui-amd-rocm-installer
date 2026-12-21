@echo off
setlocal DisableDelayedExpansion
title ComfyUI AMD - Safe Core and Custom Node Updater
cd /d "%~dp0"
set "PY_EXE=%CD%\python_embeded\python.exe"
set "NODES_DIR=%CD%\custom_nodes"
set "FAILED=0"
set "PATH=%CD%\python_embeded;%CD%\python_embeded\Scripts;%PATH%"
if not exist "%PY_EXE%" goto PREREQ_ERROR
if not exist ".git" goto PREREQ_ERROR
where git >nul 2>&1
if errorlevel 1 goto PREREQ_ERROR

echo [1/5] Updating ComfyUI without overwriting local changes...
git pull --ff-only
if errorlevel 1 (
 echo [WARNING] Core git update blocked by conflicts, local edits or divergence.
 set "FAILED=1"
)

echo [2/5] Backing up package inventory and checking GPU...
if not exist "%CD%\gpu_helper.py" goto FAILED
"%PY_EXE%" "%CD%\gpu_helper.py" check
if errorlevel 1 (
 echo [ERROR] GPU verification failed before update. Check setup using installer.
 goto FAILED
)
"%PY_EXE%" -m pip freeze > "%CD%\pip_before_update.txt"
if errorlevel 1 goto FAILED

echo.
echo ROCm packages are preserved by default during ComfyUI updates.
choice /c NY /n /m "Upgrade AMD ROCm PyTorch packages too? [N/Y]: "
if errorlevel 2 call :UPGRADE_ROCM
if "%FAILED%"=="1" goto FAILED
"%PY_EXE%" "%CD%\gpu_helper.py" check
if errorlevel 1 goto FAILED
"%PY_EXE%" -c "import importlib.metadata as m,pathlib; p=pathlib.Path('rocm_constraints.txt'); names=('torch','torchvision','torchaudio'); rows=[i.metadata['Name']+'=='+i.version for i in m.distributions() if i.metadata.get('Name','').lower().replace('_','-') in names or i.metadata.get('Name','').lower().replace('_','-').startswith(('rocm-','amd-torch-','amd-torchvision-'))]; p.write_text('\n'.join(rows)+'\n'); print('Pinned ROCm stack:',len(rows))"
if errorlevel 1 goto FAILED

echo [3/5] Installing compatible core and Manager dependencies...
"%PY_EXE%" -m pip install -r requirements.txt -c rocm_constraints.txt --upgrade-strategy only-if-needed
if errorlevel 1 set "FAILED=1"
if exist "manager_requirements.txt" (
 "%PY_EXE%" -m pip install -r manager_requirements.txt -c rocm_constraints.txt --upgrade-strategy only-if-needed
 if errorlevel 1 set "FAILED=1"
)

echo [4/5] Updating custom node repositories and installing requirements...
if exist "%NODES_DIR%" for /d %%D in ("%NODES_DIR%\*") do call :UPDATE_NODE "%%~fD"

echo [5/5] Checking pip and GPU...
"%PY_EXE%" -m pip check
if errorlevel 1 set "FAILED=1"
"%PY_EXE%" "%CD%\gpu_helper.py" check
if errorlevel 1 set "FAILED=1"
if "%FAILED%"=="1" goto FAILED
echo [SUCCESS] Update complete. Run run_amd_gpu.bat.
pause
exit /b 0

:: AMD-only update is deliberately opt-in. No hardcoded versions.
:UPGRADE_ROCM
if not exist "%CD%\amd_gpu_target.txt" (
 echo [ERROR] AMD gfx target was not recorded. Rerun installer.
 set "FAILED=1"
 exit /b 1
)
set /p "GFX_ARCH=" < "%CD%\amd_gpu_target.txt"
if not defined GFX_ARCH (
 set "FAILED=1"
 exit /b 1
)
echo Updating ROCm PyTorch from AMD repository for %GFX_ARCH%...
"%PY_EXE%" -m pip install --upgrade --index-url "https://stable.repo.amd.com/rocm/whl-next/" "torch[device-%GFX_ARCH%]" "torchvision[device-%GFX_ARCH%]" torchaudio --upgrade-strategy only-if-needed --no-warn-script-location
if errorlevel 1 (
 set "FAILED=1"
 exit /b 1
)
"%PY_EXE%" -m rocm_sdk init
if errorlevel 1 echo [INFO] SDK init unavailable or not required.
"%PY_EXE%" "%CD%\gpu_helper.py" check
if errorlevel 1 set "FAILED=1"
exit /b 0

:UPDATE_NODE
if not exist "%~1\.git" goto NODE_DONE
echo Updating %~nx1
git -C "%~1" pull --ff-only
if errorlevel 1 (
 echo [WARNING] Skipping conflicting repository %~nx1
 set "FAILED=1"
 goto NODE_DONE
)
if exist "%~1\requirements.txt" (
 if /i "%~nx1"=="ComfyUI-llama-cpp_vlm-amd" (
  echo Preserving JamePeng Vulkan build. Skipping CUDA wheel requirements...
  "%PY_EXE%" -c "from pathlib import Path; p=Path(r'%~1\requirements.txt'); q=p.with_name('requirements_amd_filtered.txt'); q.write_text(''.join(x for x in p.read_text(encoding='utf-8-sig').splitlines(keepends=True) if 'llama-cpp-python' not in x.lower()),encoding='utf-8')"
  if errorlevel 1 set "FAILED=1"
  "%PY_EXE%" -m pip install -r "%~1\requirements_amd_filtered.txt" -c "%CD%\rocm_constraints.txt" --upgrade-strategy only-if-needed
 ) else (
  "%PY_EXE%" -m pip install -r "%~1\requirements.txt" -c "%CD%\rocm_constraints.txt" --upgrade-strategy only-if-needed
 )
 if errorlevel 1 set "FAILED=1"
)
:NODE_DONE
exit /b 0

:PREREQ_ERROR
echo [ERROR] Missing portable Python, Git, or ComfyUI repository.
:FAILED
echo [WARNING] Update incomplete. Review messages above and pip_before_update.txt.
pause
exit /b 1
