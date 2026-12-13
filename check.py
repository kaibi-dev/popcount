"""Check both simulation engines offline."""

from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
CHECKS = (
    ("zig", "fmt", "--check", "native"),
    ("zig", "test", "native/popcount.zig"),
    (sys.executable, "-m", "popcount", "build"),
    (sys.executable, "-m", "unittest", "discover", "-s", "tests"),
    (sys.executable, "-m", "popcount", "demo", "--engine", "zig"),
)


def main():
    for command in CHECKS:
        print("+", *command, flush=True)
        try:
            subprocess.run(command, cwd=ROOT, check=True)
        except FileNotFoundError:
            sys.exit(f"Missing executable {command[0]}. See CONTRIBUTING.md")
        except subprocess.CalledProcessError as error:
            sys.exit(error.returncode)


if __name__ == "__main__":
    main()
