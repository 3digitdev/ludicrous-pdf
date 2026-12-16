"""Build the native x64 viewer and run headless and desktop checks."""
from pathlib import Path
import os
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
build = root / "tmp/windows"
python = root / "tmp/windows-venv/Scripts/python.exe"


def run(*args):
    subprocess.run(args, cwd=root, check=True)


if __name__ == "__main__":
    if sys.platform != "win32" or sys.maxsize <= 2**32:
        sys.exit("Run with 64-bit Python on Windows.")
    if not python.exists():
        run(sys.executable, "-m", "venv", python.parents[1])
    run(python, "-m", "pip", "install", "reportlab==4.4.9", "pypdf==7.4.0")
    # An x64 developer shell can also use the standalone MSVC toolchain.
    platform = [] if os.environ.get("CMAKE_GENERATOR") == "Ninja Multi-Config" else ["-A", "x64"]
    run("cmake", "-S", "windows", "-B", build, *platform,
        "-DCMAKE_TRY_COMPILE_CONFIGURATION=Release", f"-DPython3_EXECUTABLE={python}")
    run("cmake", "--build", build, "--config", "Release", "--parallel")
    run("ctest", "--test-dir", build, "-C", "Release", "--output-on-failure", "--no-tests=error")
