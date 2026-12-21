"""AMD GPU detection and safe ComfyUI launch checks for Windows."""
import re
import subprocess
import sys


def target(name):
    n = re.sub(r"[^a-z0-9]+", " ", name.lower())
    patterns = [
        (r"\b(rx )?((6950|6900|6800)( xt| xtx)?)\b", "gfx1030"),
        (r"\b(rx )?((6750|6700)( xt)?)\b", "gfx1031"),
        (r"\b(rx )?((6650|6600)( xt)?)\b", "gfx1032"),
        (r"\b(rx )?(7600)( xt)?\b", "gfx1102"),
        (r"\b(rx )?(7700|7800)( xt)?\b", "gfx1101"),
        (r"\b(rx )?(7900)( gre| xt| xtx)?\b", "gfx1100"),
        (r"\b(rx )?(9070)( xt| gre)?\b", "gfx1201"),
        (r"\b(rx )?(9060)( xt)?\b", "gfx1200"),
    ]
    for regex, gfx in patterns:
        if re.search(regex, n):
            return gfx
    return None


def physical():
    cmd = ["powershell", "-NoProfile", "-Command",
           "Get-CimInstance Win32_VideoController | Select-Object -ExpandProperty Name"]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=20, check=True)
    except (OSError, subprocess.SubprocessError):
        return []
    return [s.strip() for s in proc.stdout.splitlines() if s.strip() and "AMD" in s.upper()]


def windows():
    for name in physical():
        gfx = target(name)
        if gfx:
            print(f"Detected: {name} / {gfx}", file=sys.stderr)
            print(gfx)
            return 0
    print("Could not map an AMD GPU automatically.", file=sys.stderr)
    return 1


def check(launch=False):
    try:
        import torch
        print(f"PyTorch: {torch.__version__} | HIP: {torch.version.hip}", file=sys.stderr)
        if not torch.version.hip:
            raise RuntimeError("CPU-only PyTorch detected; install AMD ROCm wheels first")
        if not torch.cuda.is_available():
            raise RuntimeError("PyTorch HIP backend cannot access any AMD GPU")
        count = torch.cuda.device_count()
        if not count:
            raise RuntimeError("No GPU exposed to PyTorch HIP")
        candidates = []
        for i in range(count):
            props = torch.cuda.get_device_properties(i)
            candidates.append((props.total_memory, i, props.name))
        # HIP only enumerates ROCm devices; prefer the card with the most VRAM.
        memory, chosen, gpu_name = max(candidates)
        gb = memory / (1024 ** 3)
        print(f"Selected HIP GPU #{chosen}: {gpu_name} ({gb:.1f} GiB VRAM)", file=sys.stderr)
        # Verify an actual GPU calculation instead of only checking device visibility.
        vec = torch.arange(4, dtype=torch.float32, device=f"cuda:{chosen}")
        value = vec.sum().item()
        torch.cuda.synchronize(chosen)
        del vec
        if abs(value - 6.0) > 0.001:
            raise RuntimeError("GPU execution produced an unexpected result")
        if launch:
            # No forced low/high VRAM or precision: leave those to ComfyUI.
            print(f"--cuda-device {chosen} --use-pytorch-cross-attention --enable-manager")
        return 0
    except Exception as e:
        print(f"[ERROR] ROCm check failed: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in ("windows", "check", "launch"):
        print("Usage: gpu_helper.py windows|check|launch", file=sys.stderr)
        sys.exit(2)
    sys.exit(windows() if sys.argv[1] == "windows" else check(sys.argv[1] == "launch"))
