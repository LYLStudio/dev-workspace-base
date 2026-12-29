#!/usr/bin/env python3
"""hello.py — 驗證可攜式 Python 工具鏈（uv 管理、工作區 venv）。

執行方式（自工作區根目錄）:
    source toolchain/activate.sh
    cd sample/python && python hello.py
"""
import platform
import sys


def main() -> int:
    print(f"Hello from Python!  ({platform.platform()})")
    print(f"  interpreter : {sys.executable}")
    print(f"  version     : {sys.version.split()[0]}")
    print(f"  venv active : {sys.prefix != sys.base_prefix}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
