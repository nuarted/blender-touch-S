#!/usr/bin/env python3
# -=S=-: turn a built iPad app into an App Store Connect (TestFlight) archive.
#
# Usage:
#   package_testflight.py <Blender.app> <out.xcarchive> --bundle-id ID --build N [--sign IDENTITY]
#
# App Store Connect refuses an app that holds loose libraries or executables ("ITMS-90171: the
# binary file ... is not permitted"). Blender keeps its shared libraries in Assets/lib and Python's
# extension modules as loose .so files, so this script, on a copy of the app:
#   - moves every linked dylib into Frameworks/<name>.framework and points all references there;
#   - moves every Python extension module into Frameworks/<module.name>.framework and leaves a
#     .fwork file in its place (CPython 3.13's AppleFrameworkLoader, PEP 730);
#   - removes what iOS can never load: the macOS python3.13 binary (a text placeholder keeps
#     sys.executable's folder, which the .fwork paths are relative to), OSL's query module (it
#     needs libclang, which is not in the bundle) and dylibs nothing links;
#   - makes the app iPad-only and declares exempt encryption (export compliance);
#   - signs everything (frameworks first) and writes an .xcarchive for
#     `xcodebuild -exportArchive`, which re-signs it for distribution and uploads it.
import argparse
import datetime
import os
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

MIN_OS = "16.0"


def run(*args, check=True):
    return subprocess.run(args, check=check, capture_output=True, text=True)


def is_macho(p: Path) -> bool:
    if p.is_symlink() or not p.is_file():
        return False
    with open(p, "rb") as f:
        magic = f.read(4)
    return magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xce\xfa\xed\xfe")


def deps(p: Path):
    out = run("otool", "-L", str(p)).stdout.splitlines()[1:]
    return [l.split()[0] for l in out if l.strip()]


def bundle_to_dylib(path: Path, install_name: str):
    """Turn an MH_BUNDLE (how numpy and OpenTimelineIO link their modules) into an MH_DYLIB with
    an LC_ID_DYLIB, in place: App Store Connect accepts only dylibs as framework binaries. The new
    load command goes into the free space between the load commands and the first section."""
    import struct
    data = bytearray(path.read_bytes())
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from("<8I", data, 0)
    assert magic == 0xFEEDFACF, path
    if filetype != 8:  # MH_BUNDLE
        return False
    # The first section's file offset bounds the room for load commands.
    off, first = 32, len(data)
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<2I", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            for i in range(nsects):
                soff = struct.unpack_from("<I", data, off + 72 + i * 80 + 48)[0]
                if soff:
                    first = min(first, soff)
        off += size
    name = install_name.encode() + b"\0"
    cmdsize = (24 + len(name) + 7) & ~7
    end = 32 + sizeofcmds
    if end + cmdsize > first or any(data[end:end + cmdsize]):
        sys.exit(f"no room for LC_ID_DYLIB in {path}")
    cmd = struct.pack("<6I", 0xD, cmdsize, 24, 2, 0x10000, 0x10000) + name
    data[end:end + cmdsize] = cmd.ljust(cmdsize, b"\0")
    struct.pack_into("<8I", data, 0, magic, cputype, cpusub, 6, ncmds + 1, sizeofcmds + cmdsize,
                     flags, reserved)
    path.write_bytes(bytes(data))
    return True


def fw_info_plist(name, bundle_id):
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": name,
        "CFBundleIdentifier": bundle_id,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": name[:15],
        "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": "1.0",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundleVersion": "1",
        "MinimumOSVersion": MIN_OS,
    }


def bundle_id_part(name):
    # Bundle IDs allow letters, digits, '-' and '.'.
    return re.sub(r"[^A-Za-z0-9.-]", "-", name).strip(".-") or "x"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("app")
    ap.add_argument("out")
    ap.add_argument("--bundle-id", required=True)
    ap.add_argument("--build", required=True)
    ap.add_argument("--sign", default="Apple Development")
    ap.add_argument("--team", default="")
    a = ap.parse_args()

    src = Path(a.app).resolve()
    out = Path(a.out).resolve()
    if out.exists():
        shutil.rmtree(out)
    app = out / "Products" / "Applications" / src.name
    app.parent.mkdir(parents=True)
    run("ditto", str(src), str(app))
    fw_dir = app / "Frameworks"
    fw_dir.mkdir(exist_ok=True)
    assets = app / "Assets"
    libdir = assets / "lib"
    pyroot = next((assets).glob("*/python"))
    pybin = pyroot / "bin"

    # Nothing of the builder's signature or profile carries over.
    (app / "embedded.mobileprovision").unlink(missing_ok=True)
    for d in list(app.rglob("_CodeSignature")):
        shutil.rmtree(d)

    # What iOS can never load.
    for p in pyroot.glob("lib/python*/site-packages/oslquery"):
        shutil.rmtree(p)
    # Python's build-time folder (python.o, libpython.a): only for compiling against Python.
    for p in pyroot.glob("lib/python*/config-*"):
        shutil.rmtree(p)
    for p in pybin.iterdir():
        p.unlink()
    exe_name = "python%d.%d" % tuple(
        int(x) for x in re.search(r"python(\d+)\.(\d+)", str(next(pyroot.glob("lib/python*")))).groups())
    # Blender sets sys.executable to this path when it exists; the .fwork paths are relative to
    # its folder (AppleFrameworkLoader joins them to dirname(sys.executable)).
    (pybin / exe_name).write_text("-=S=-: placeholder; iOS cannot run a separate Python.\n")

    # Python extension modules.
    so_files = sorted(p for p in assets.rglob("*.so") if is_macho(p))
    # Linked dylibs: the closure of what the app and the modules load through @rpath.
    lib_by_name = {p.name: p for p in libdir.glob("*.dylib")}
    needed, stack = set(), [app / "Blender"] + so_files
    # Libraries nothing links but Python loads by name (ctypes): the glTF add-on's Draco and
    # meshopt bridges (io_scene_gltf2/io/com/library.py looks for them in Frameworks on iOS).
    # They seed the closure, so libdraco and libmeshoptimizer come with them.
    for n in ("libbf_intern_draco_bridge.dylib", "libbf_intern_meshopt_bridge.dylib"):
        if n in lib_by_name:
            needed.add(n)
            stack.append(lib_by_name[n])
    while stack:
        for d in deps(stack.pop()):
            if d.startswith("@rpath/") and d.endswith(".dylib"):
                n = d[len("@rpath/"):]
                if n not in lib_by_name:
                    sys.exit(f"missing dylib {n}")
                if n not in needed:
                    needed.add(n)
                    stack.append(lib_by_name[n])

    rename = {}  # old @rpath name -> new @rpath path
    made = []    # framework binaries to sign

    for n in sorted(needed):
        real = lib_by_name[n].resolve()
        # Keeps the "lib" prefix, so it cannot clash with a Python module's framework (OpenEXR).
        fw = re.sub(r"(\.\d+)*\.dylib$", "", n)
        fdir = fw_dir / f"{fw}.framework"
        fdir.mkdir()
        dst = fdir / fw
        shutil.copy2(real, dst)
        with open(fdir / "Info.plist", "wb") as f:
            plistlib.dump(fw_info_plist(fw, f"{a.bundle_id}.lib.{bundle_id_part(fw)}"), f)
        rename[n] = f"@rpath/{fw}.framework/{fw}"
        made.append(dst)

    bundle_path = pybin  # dirname(sys.executable)
    suffix_re = re.compile(r"(\.cpython-[^.]+|\.abi\d+)?\.so$")
    for so in so_files:
        rel = so.relative_to(pyroot / "lib")
        parts = list(rel.parts)
        # lib/python3.13/(site-packages/|lib-dynload/)?a/b/mod.SUFFIX.so -> a.b.mod
        parts = parts[1:]
        if parts and parts[0] in ("site-packages", "lib-dynload"):
            parts = parts[1:]
        mod = ".".join(parts[:-1] + [suffix_re.sub("", parts[-1])])
        fdir = fw_dir / f"{mod}.framework"
        fdir.mkdir()
        dst = fdir / mod
        shutil.copy2(so, dst)
        subprocess.run(["codesign", "--remove-signature", str(dst)], capture_output=True)
        bundle_to_dylib(dst, f"@rpath/{mod}.framework/{mod}")
        with open(fdir / "Info.plist", "wb") as f:
            plistlib.dump(fw_info_plist(mod, f"{a.bundle_id}.py.{bundle_id_part(mod)}"), f)
        fwork = so.with_name(so.name[:-3] + ".fwork")
        fwork.write_text(os.path.relpath(dst, bundle_path) + "\n")
        (fdir / f"{mod}.origin").write_text(os.path.relpath(fwork, bundle_path) + "\n")
        so.unlink()
        rename[so.name] = f"@rpath/{mod}.framework/{mod}"
        made.append(dst)

    # Everything else in Assets/lib that is a library goes (nothing links it).
    dropped = []
    for p in sorted(libdir.glob("*.dylib")):
        if p.name not in needed and not p.is_symlink():
            dropped.append(p.name)
        p.unlink()

    # Point every reference at the frameworks.
    for b in made + [app / "Blender"]:
        cmd = ["install_name_tool"]
        if b != app / "Blender":
            cmd += ["-id", f"@rpath/{b.parent.name}/{b.name}"]
        for d in deps(b):
            if d.startswith("@rpath/"):
                n = d[len("@rpath/"):]
                if n in rename and rename[n] != d:
                    cmd += ["-change", d, rename[n]]
        rp = run("otool", "-l", str(b)).stdout
        if "@executable_path/Frameworks" not in rp:
            cmd += ["-add_rpath", "@executable_path/Frameworks"]
        cmd.append(str(b))
        if len(cmd) > 2:
            subprocess.run(cmd, check=True, capture_output=True)

    # No Mach-O may be left outside a framework, other than the app's own executable.
    stray = [p for p in app.rglob("*") if is_macho(p)
             and p != app / "Blender" and p.parent.suffix != ".framework"]
    if stray:
        sys.exit("loose binaries left:\n  " + "\n  ".join(str(p.relative_to(app)) for p in stray))

    # Info.plist.
    ip = app / "Info.plist"
    with open(ip, "rb") as f:
        info = plistlib.load(f)
    info["CFBundleIdentifier"] = a.bundle_id
    info["CFBundleVersion"] = a.build
    info["UIDeviceFamily"] = [2]
    # The build is tuned for apple-m1: iPads without an M1-class chip crash at once. Apple's
    # "performance gaming tier" limits installs to M1-or-newer iPads (and the A17 Pro iPad mini).
    info["UIRequiredDeviceCapabilities"] = ["arm64", "iphone-performance-gaming-tier"]
    info["MinimumOSVersion"] = "17.0"  # Apple requires 17.0+ with that capability.
    info["ITSAppUsesNonExemptEncryption"] = False
    info.pop("com.apple.developer.kernel.increased-memory-limit", None)
    for dt in info.get("CFBundleDocumentTypes", []):
        dt.setdefault("LSHandlerRank", "Owner")
    info.pop("UISupportedInterfaceOrientations", None)
    info["UISupportedInterfaceOrientations~ipad"] = [
        "UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown",
        "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]
    with open(ip, "wb") as f:
        plistlib.dump(info, f)

    # Sign: frameworks first, then the app with its entitlements.
    ent = out.parent / (out.stem + ".entitlements.plist")
    team = a.team
    with open(ent, "wb") as f:
        e = {"com.apple.developer.kernel.increased-memory-limit": True}
        if team:
            e["application-identifier"] = f"{team}.{a.bundle_id}"
            e["com.apple.developer.team-identifier"] = team
        plistlib.dump(e, f)
    for b in made:
        run("codesign", "-f", "-s", a.sign, "--timestamp=none", str(b.parent))
    run("codesign", "-f", "-s", a.sign, "--timestamp=none", "--entitlements", str(ent),
        "--generate-entitlement-der", str(app))
    v = run("codesign", "--verify", "--deep", "--strict", str(app), check=False)
    if v.returncode:
        sys.exit("codesign verify failed:\n" + v.stderr)

    # The archive.
    with open(out / "Info.plist", "wb") as f:
        plistlib.dump({
            "ApplicationProperties": {
                "ApplicationPath": f"Applications/{app.name}",
                "Architectures": ["arm64"],
                "CFBundleIdentifier": a.bundle_id,
                "CFBundleShortVersionString": info["CFBundleShortVersionString"],
                "CFBundleVersion": a.build,
                "SigningIdentity": a.sign,
                **({"Team": team} if team else {}),
            },
            "ArchiveVersion": 2,
            "CreationDate": datetime.datetime.now(datetime.timezone.utc),
            "Name": "S",
            "SchemeName": "S",
        }, f)

    print(f"archive: {out}")
    print(f"frameworks: {len(needed)} libraries, {len(so_files)} Python modules")
    print(f"dropped (nothing links them): {', '.join(dropped) or 'none'}")


if __name__ == "__main__":
    main()
