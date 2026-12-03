#!/usr/bin/env python3
"""
Test loader for Dark Agent Linux shared object (.so).

Loads the .so via ctypes (dlopen under the hood), which triggers:
  1. __attribute__((constructor)) in crystal_dylib_init.c → Crystal runtime bootstrap
  2. Explicit call to dark_agent_init() → spawns agent loop on a fiber

Usage:
    python3 test_so.py ./dark-agent.so
    python3 test_so.py ./dark-agent.so --info-only   # just inspect, don't call init
"""

import ctypes
import ctypes.util
import os
import struct
import sys
import time
import signal


def signal_handler(sig, frame):
    print("\n[*] Caught SIGINT, exiting...")
    sys.exit(0)


def inspect_elf(path):
    """Read minimal ELF header info to verify the .so before loading."""
    try:
        with open(path, "rb") as f:
            magic = f.read(4)
            if magic != b"\x7fELF":
                print(f"[!] Not an ELF file (magic: {magic.hex()})")
                return False

            ei_class = struct.unpack("B", f.read(1))[0]
            ei_data = struct.unpack("B", f.read(1))[0]
            f.read(10)  # skip rest of e_ident

            e_type = struct.unpack("<H" if ei_data == 1 else ">H", f.read(2))[0]
            e_machine = struct.unpack("<H" if ei_data == 1 else ">H", f.read(2))[0]

            arch_names = {0x3E: "x86_64", 0xB7: "aarch64", 0x03: "x86"}
            type_names = {1: "REL (relocatable)", 2: "EXEC (executable)",
                          3: "DYN (shared object)", 4: "CORE"}

            arch = arch_names.get(e_machine, f"unknown (0x{e_machine:x})")
            etype = type_names.get(e_type, f"unknown ({e_type})")
            bits = "64-bit" if ei_class == 2 else "32-bit"
            endian = "little-endian" if ei_data == 1 else "big-endian"

            print(f"[*] ELF info: {bits} {endian} {etype}, {arch}")

            if e_type != 3:
                print(f"[!] Warning: ELF type is {etype}, expected DYN (shared object)")

            # Check arch matches the running system
            import platform
            host_machine = platform.machine()
            arch_map = {"x86_64": "x86_64", "aarch64": "aarch64", "arm64": "aarch64"}
            host_arch = arch_map.get(host_machine, host_machine)

            if arch != host_arch:
                print(f"[!] Architecture mismatch: .so is {arch}, host is {host_arch}")
                print(f"[!] dlopen will fail — this .so must run on a {arch} system")
                return False

            return True
    except IOError as e:
        print(f"[!] Cannot read file: {e}")
        return False


def check_dependencies(path):
    """Use ldd-style check to list dynamic dependencies."""
    print(f"[*] Dynamic dependencies:")
    try:
        # Read the .dynamic section for NEEDED entries
        import subprocess
        result = subprocess.run(
            ["readelf", "-d", path],
            capture_output=True, text=True, timeout=5
        )
        if result.returncode == 0:
            needed = [line for line in result.stdout.splitlines() if "NEEDED" in line]
            for dep in needed:
                # Extract library name from: 0x... (NEEDED)  Shared library: [libfoo.so]
                lib = dep.split("[")[-1].rstrip("]") if "[" in dep else dep.strip()
                print(f"    {lib}")
            if not needed:
                print("    (none — fully static)")
        else:
            print("    (readelf not available, skipping dependency check)")
    except (FileNotFoundError, subprocess.TimeoutExpired):
        print("    (readelf not available, skipping dependency check)")


def check_symbol(path):
    """Verify dark_agent_init is in the dynamic symbol table."""
    try:
        import subprocess
        result = subprocess.run(
            ["nm", "-D", path],
            capture_output=True, text=True, timeout=5
        )
        if result.returncode == 0:
            for line in result.stdout.splitlines():
                if "dark_agent_init" in line:
                    parts = line.split()
                    sym_type = parts[1] if len(parts) >= 3 else "?"
                    print(f"[+] dark_agent_init found in dynamic symbols (type: {sym_type})")
                    return True
            print("[!] dark_agent_init NOT found in dynamic symbol table")
            return False
        else:
            print("[*] nm not available, will verify via dlsym at load time")
            return True
    except (FileNotFoundError, subprocess.TimeoutExpired):
        print("[*] nm not available, will verify via dlsym at load time")
        return True


def main():
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <path-to-so> [--info-only]")
        sys.exit(1)

    so_path = os.path.abspath(sys.argv[1])
    info_only = "--info-only" in sys.argv

    signal.signal(signal.SIGINT, signal_handler)

    print(f"[*] Target: {so_path}")
    print(f"[*] Size: {os.path.getsize(so_path) / (1024*1024):.1f} MB")
    print()

    # Pre-load inspection
    if not inspect_elf(so_path):
        sys.exit(1)

    check_dependencies(so_path)
    print()

    if not check_symbol(so_path):
        sys.exit(1)
    print()

    if info_only:
        print("[*] --info-only: skipping load and init")
        sys.exit(0)

    # Load the .so
    print(f"[*] Loading .so via dlopen (RTLD_NOW)...")
    print(f"[*] Constructor will bootstrap Crystal runtime...")

    # ctypes.RTLD_NOW is not defined on all Python builds. os.RTLD_NOW is the
    # portable constant on Linux; fall back to the numeric value (2) if neither
    # is available. NOTE: an older copy of this script (e.g. before the
    # os.RTLD_NOW fix) will crash here with AttributeError: module 'ctypes'
    # has no attribute 'RTLD_NOW' — update the script on the target.
    RTLD_NOW = getattr(os, "RTLD_NOW", None) or getattr(ctypes, "RTLD_NOW", None) or 2

    try:
        lib = ctypes.CDLL(so_path, mode=RTLD_NOW)
    except OSError as e:
        print(f"[!] dlopen failed: {e}")
        print()
        # Common failure hints
        err = str(e).lower()
        if "no such file" in err:
            print("[?] Check that the file path is correct")
        elif "wrong elf class" in err:
            print("[?] Architecture mismatch — the .so doesn't match this system")
        elif "undefined symbol" in err:
            print("[?] Missing symbol — a static library may not have linked correctly")
        elif "cannot open shared object" in err:
            print("[?] A dynamic dependency is missing on this system")
        sys.exit(1)

    print(f"[+] .so loaded — Crystal runtime initialized")
    print()

    # Resolve and call dark_agent_init
    try:
        init_func = lib.dark_agent_init
        init_func.restype = ctypes.c_int32
        init_func.argtypes = []
    except AttributeError:
        print("[!] dark_agent_init symbol not found after dlopen!")
        print("[!] The .so loaded but the symbol isn't accessible via dlsym")
        sys.exit(1)

    print(f"[*] Calling dark_agent_init()...")
    result = init_func()
    print(f"[+] dark_agent_init() returned: {result}")
    print()

    if result == 0:
        print(f"[+] Agent loop spawned on Crystal fiber")
        print(f"[*] Agent should be attempting C2 checkin...")
        print(f"[*] Keeping process alive — Ctrl+C to exit")
        print()

        # Keep alive so the spawned fiber can run
        try:
            while True:
                time.sleep(1)
        except KeyboardInterrupt:
            print("\n[*] Shutting down...")
    else:
        print(f"[!] dark_agent_init returned non-zero: {result}")
        sys.exit(1)


if __name__ == "__main__":
    main()
