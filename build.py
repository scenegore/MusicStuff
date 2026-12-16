"""Builds MusicStuff on macOS with Xcode's clang (no Theos needed).

    python3 build.py            # build packages/com.musicstuff.tweak_<ver>_iphoneos-arm64.deb
    python3 build.py --send     # ...and Taildrop it to the phone ("505")

Rootless (Dopamine / palera1n rootless) only: everything installs under /var/jb.
"""
import glob
import io
import os
import plistlib
import shutil
import subprocess
import sys
import tarfile
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
BUILD = os.path.join(ROOT, ".build")
OUT = os.path.join(ROOT, "packages")

PACKAGE = "com.musicstuff.tweak"
NAME = "MusicStuff"
VERSION = "2.6.0"
REPO_URL = "https://scenegore.github.io/repo/"   # the Sileo / Zebra repo (github.com/scenegore/repo)
MIN_IOS = "15.0"
# Testing-only tools (Feature Check → Take Screenshots). `python3 build.py --release` leaves them out.
DEV_TOOLS = "--release" not in sys.argv
ARCHS = ["arm64", "arm64e"]
TAILDROP_DEVICE = "505"
TAILSCALE = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

CFLAGS = [
    "-fobjc-arc", "-fblocks", "-fmodules", "-O2", "-g0",
    "-Wall", "-Werror=objc-method-access", "-Werror=implicit-function-declaration",
    "-Werror=incompatible-pointer-types", "-Werror=return-type",
    "-Wno-deprecated-declarations", "-Wno-unguarded-availability-new", "-Wno-unused-function",
    "-Wno-unused-variable", "-Wno-unused-but-set-variable",
    f"-DMS_BUILD_VERSION=@\"{VERSION}\"",
    f"-DMS_DEV_TOOLS={1 if DEV_TOOLS else 0}",
    "-I", os.path.join(ROOT, "Shared"), "-I", os.path.join(ROOT, "Import"), "-I", os.path.join(ROOT, "Music"),
]

def src(pattern):
    return sorted(os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, pattern)))


SHARED_CORE = ["Shared/MSPrefs.m", "Shared/MSMediaRemote.m", "Shared/MSGlass.m"]
SETTINGS_UI = ["Shared/MSSchema.m", "Shared/MSSettingsUI.m", "Shared/MSDiscordLogin.m", "Shared/MSSelfTest.m"]

TARGETS = {
    "MusicStuff": {
        "kind": "dylib",
        "sources": SHARED_CORE + SETTINGS_UI + ["Shared/MSTheme.m"] + src("Music/*.m") + src("Import/*.m"),
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore", "MediaPlayer", "AVFoundation",
                       "CoreMedia", "SafariServices", "UniformTypeIdentifiers", "CoreImage", "WebKit"],
        "filter": {"Filter": {"Bundles": ["com.apple.Music"]}},
    },
    "MusicStuffSB": {
        "kind": "dylib",
        "sources": SHARED_CORE + src("SpringBoard/*.m"),
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore", "CoreImage"],
        "filter": {"Filter": {"Bundles": ["com.apple.springboard"]}},
    },
    "MusicStuffMRUI": {
        "kind": "dylib",
        "sources": SHARED_CORE + src("MRUI/*.m"),
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore"],
        "filter": {"Filter": {"Bundles": ["com.apple.MediaRemoteUI"], "Executables": ["MediaRemoteUI"]}},
        "extra_files": {"/Library/libSandy/com.musicstuff.mrui.plist": "MRUI/libSandy-com.musicstuff.mrui.plist"},
    },
    "MusicStuffPrefs": {
        "kind": "bundle",
        "sources": SHARED_CORE + SETTINGS_UI + src("Prefs/*.m") + ["Music/MSLastFM.m", "Music/MSFeatureCheck.m"],
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore", "SafariServices", "WebKit"],
        "extra_link": [os.path.join(ROOT, "Stubs", "Preferences.tbd")],
    },
    # NextUp 3 by Yves (GPL-3.0, github.com/Yves000/NextUp3), built in: the "Up Next" row in the
    # lock screen / Control Center / Dynamic Island players. Logos (.x) files are preprocessed here.
    "MusicStuffNextUp": {
        "kind": "dylib",
        "sources": src("NextUp/hooks/*.x") + [s for s in src("NextUp/*.m")],
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore", "ImageIO"],
        "cflags": ["-I", os.path.join(ROOT, "NextUp"), "-I", os.path.join(ROOT, "NextUp", "vendor", "LightMessaging"),
                   "-DLIGHTMESSAGING_USE_ROCKETBOOTSTRAP=0", "-DLIGHTMESSAGING_TIMEOUT=250",
                   "-Wno-unused-function", "-Wno-unused-variable", "-Wno-unused-value", "-Wno-objc-method-access",
                   "-Wno-incompatible-pointer-types", "-Wno-unknown-pragmas", "-Wno-unused-but-set-variable"],
        "ptrauth_fix": True,
        "filter": {"Filter": {"Bundles": ["com.apple.MediaRemoteUI", "com.apple.Music", "com.apple.podcasts",
                                          "com.google.ios.youtubemusic", "com.google.ios.youtube", "com.spotify.client",
                                          "com.soundcloud.TouchApp", "com.apple.springboard"]}},
        "extra_files": {"/Library/libSandy/com.yves.nextup3.plist": "NextUp/libSandy-com.yves.nextup3.plist"},
    },
    "MusicStuffImporter": {
        "kind": "app",
        "sources": SHARED_CORE + src("Importer/*.m") + src("Import/*.m"),
        "frameworks": ["UIKit", "Foundation", "CoreGraphics", "QuartzCore", "AVFoundation", "CoreMedia",
                       "UniformTypeIdentifiers", "PhotosUI"],
    },
}


def run(cmd, quiet=False):
    r = subprocess.run(cmd, capture_output=True, text=True)
    out = (r.stdout + r.stderr).strip()
    if out and (r.returncode or not quiet):
        print(out)
    if r.returncode:
        sys.exit(f"command failed: {' '.join(os.path.basename(c) if i == 0 else c for i, c in enumerate(cmd[:3]))} ...")
    return r.stdout


def logos(src_rel, name):
    """Logos (.x) -> plain Objective-C, using the runtime-only generator (no Substrate link)."""
    out = os.path.join(BUILD, name, "gen", os.path.basename(src_rel)[:-2] + ".m")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    tool = os.path.join(ROOT, "tools", "logos")
    code = run(["perl", "-I", os.path.join(tool, "lib"), os.path.join(tool, "logos.pl"), "-c", "generator=internal",
                os.path.join(ROOT, src_rel)], quiet=True)
    if "%hookf" in open(os.path.join(ROOT, src_rel)).read():
        sys.exit(f"{src_rel}: %hookf isn't supported by the internal generator; hook the function by hand")
    with open(out, "w") as f:
        f.write(code)
    return out


_ptrauth = None
def ptrauth_flags(sdk):
    # arm64e + iOS < 17: clang 17 signs class_ro pointers that older libobjc can't read (dies in readClass).
    global _ptrauth
    if _ptrauth is None:
        r = subprocess.run(["xcrun", "clang", "-target", "arm64e-apple-ios15.0", "-isysroot", sdk, "-x", "objective-c",
                            "-fsyntax-only", "-fno-ptrauth-objc-class-ro", "/dev/null"], capture_output=True)
        _ptrauth = ["-fno-ptrauth-objc-class-ro"] if r.returncode == 0 else []
    return _ptrauth


def compile_target(name, t, sdk):
    slices = []
    paths = [logos(x, name) if x.endswith(".x") else os.path.join(ROOT, x) for x in t["sources"]]
    extra = t.get("cflags", []) + (ptrauth_flags(sdk) if t.get("ptrauth_fix") else [])
    for arch in ARCHS:
        objs = []
        for path in paths:
            obj = os.path.join(BUILD, name, f"{os.path.basename(path)}.{arch}.o")
            os.makedirs(os.path.dirname(obj), exist_ok=True)
            run(["xcrun", "clang", "-target", f"{arch}-apple-ios{MIN_IOS}", "-isysroot", sdk, *CFLAGS, *extra,
                 "-c", path, "-o", obj], quiet=True)
            objs.append(obj)
        out = os.path.join(BUILD, name, f"{name}.{arch}")
        args = ["xcrun", "clang", "-target", f"{arch}-apple-ios{MIN_IOS}", "-isysroot", sdk, "-fobjc-arc",
                "-Wl,-dead_strip", "-o", out, *objs, "-lobjc", *t.get("extra_link", [])]
        if t["kind"] == "dylib":
            args += ["-dynamiclib", "-install_name", f"@rpath/{name}.dylib"]
        elif t["kind"] == "bundle":
            args += ["-bundle"]
        for fw in t["frameworks"]:
            args += ["-framework", fw]
        run(args)
        slices.append(out)
    binary = os.path.join(BUILD, name, name)
    run(["lipo", "-create", *slices, "-output", binary])
    print(f"  built {name} ({t['kind']})")
    return binary


def sign(path, entitlements=None):
    cmd = ["codesign", "-f", "-s", "-"]
    if entitlements:
        cmd += ["--entitlements", entitlements]
    run(cmd + [path], quiet=True)


def tar_bytes(entries, compression):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode=f"w:{compression}", format=tarfile.GNU_FORMAT) as tf:
        now = int(time.time())
        for path, data, mode in entries:
            info = tarfile.TarInfo(path)
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            info.mtime = now
            info.mode = mode
            if data is None:
                info.type = tarfile.DIRTYPE
                tf.addfile(info)
            else:
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


def ar_member(name, data):
    header = f"{name:<16}{int(time.time()):<12}{0:<6}{0:<6}{'100644':<8}{len(data):<10}`\n".encode()
    assert len(header) == 60
    return header + data + (b"\n" if len(data) % 2 else b"")


def build_deb(files):
    prefix = "/var/jb"
    entries = [("./", None, 0o755)]
    dirs = set()
    for path in files:
        parts = (prefix + path).strip("/").split("/")[:-1]
        for i in range(1, len(parts) + 1):
            dirs.add("/".join(parts[:i]))
    for d in sorted(dirs):
        entries.append((f"./{d}/", None, 0o755))
    for path, (data, mode) in sorted(files.items()):
        entries.append(("./" + (prefix + path).strip("/"), data, mode))
    data_tar = tar_bytes(entries, "xz")

    installed = sum(len(d) for d, _ in files.values()) // 1024 + 1
    control = (
        f"Package: {PACKAGE}\n"
        f"Name: {NAME}\n"
        f"Version: {VERSION}\n"
        "Architecture: iphoneos-arm64\n"
        "Description: Apple Music, reimagined for iOS 16: glass tab bar and player, themes, synced lyrics on the "
        "lock screen, Up Next (NextUp 3), Discord status, a Reachability player, Last.fm, stats and MP3 import.\n"
        "Maintainer: scenegore\n"
        "Author: scenegore\n"
        "Section: Tweaks\n"
        f"Depiction: {REPO_URL}depictions/{PACKAGE}/\n"
        f"SileoDepiction: {REPO_URL}depictions/{PACKAGE}/depiction.json\n"
        f"Icon: {REPO_URL}depictions/{PACKAGE}/icon.png\n"
        "Homepage: https://github.com/scenegore/MusicStuff\n"
        "Depends: firmware (>= 15.0), mobilesubstrate | ellekit, preferenceloader, com.opa334.libsandy\n"
        # NextUp 3 is built in: installing MusicStuff removes the separate NextUp 3 package.
        "Conflicts: com.yves.nextup3\n"
        "Replaces: com.yves.nextup3\n"
        "Provides: com.yves.nextup3\n"
        f"Installed-Size: {installed}\n"
    ).encode()
    postinst = open(os.path.join(ROOT, "layout", "postinst"), "rb").read()
    control_tar = tar_bytes([("./", None, 0o755), ("./control", control, 0o644), ("./postinst", postinst, 0o755)], "gz")

    deb = b"!<arch>\n" + ar_member("debian-binary", b"2.0\n") + ar_member("control.tar.gz", control_tar) + ar_member("data.tar.xz", data_tar)
    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, f"{PACKAGE}_{VERSION}_iphoneos-arm64.deb")
    with open(path, "wb") as f:
        f.write(deb)
    print("  wrote", os.path.relpath(path, ROOT), f"({len(deb) // 1024} KB)")
    return path


def main():
    print(f"Building {NAME} {VERSION}")
    shutil.rmtree(BUILD, ignore_errors=True)
    os.makedirs(BUILD)
    sdk = run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], quiet=True).strip()
    read = lambda p: open(p, "rb").read()
    files = {}

    only = [a.split("=", 1)[1] for a in sys.argv if a.startswith("--only=")]
    for name, t in TARGETS.items():
        if only and name not in only:
            continue
        if not [x for x in t["sources"] if not x.startswith("Shared/")]:
            print(f"  skip {name} (no sources yet)")
            continue
        binary = compile_target(name, t, sdk)
        if t["kind"] == "dylib":
            sign(binary)
            files[f"/Library/MobileSubstrate/DynamicLibraries/{name}.dylib"] = (read(binary), 0o755)
            files[f"/Library/MobileSubstrate/DynamicLibraries/{name}.plist"] = (plistlib.dumps(t["filter"]), 0o644)
            for dest, rel in t.get("extra_files", {}).items():
                files[dest] = (read(os.path.join(ROOT, rel)), 0o644)
        elif t["kind"] == "bundle":
            sign(binary)
            base = f"/Library/PreferenceBundles/{name}.bundle"
            files[f"{base}/{name}"] = (read(binary), 0o755)
            info = {"CFBundleExecutable": name, "CFBundleIdentifier": "com.musicstuff.prefs", "CFBundleName": name,
                    "CFBundlePackageType": "BNDL", "CFBundleInfoDictionaryVersion": "6.0", "CFBundleVersion": VERSION,
                    "CFBundleShortVersionString": VERSION, "NSPrincipalClass": "MSPRootController", "MinimumOSVersion": MIN_IOS}
            files[f"{base}/Info.plist"] = (plistlib.dumps(info), 0o644)
            for png in glob.glob(os.path.join(ROOT, "Prefs", "Resources", "*.png")):
                files[f"{base}/{os.path.basename(png)}"] = (read(png), 0o644)
            entry = {"entry": {"bundle": name, "cell": "PSLinkCell", "detail": "MSPRootController", "icon": "icon.png",
                               "isController": True, "label": NAME}}
            files[f"/Library/PreferenceLoader/Preferences/{name}.plist"] = (plistlib.dumps(entry), 0o644)
        elif t["kind"] == "app":
            sign(binary, os.path.join(ROOT, "Importer", "entitlements.plist"))
            base = f"/Applications/{name}.app"
            files[f"{base}/{name}"] = (read(binary), 0o755)
            for res in glob.glob(os.path.join(ROOT, "Importer", "Resources", "*")):
                files[f"{base}/{os.path.basename(res)}"] = (read(res), 0o644)

    if only:
        print("  (--only: no package)")
        return
    deb = build_deb(files)
    if "--send" in sys.argv:
        print(f"  sending to {TAILDROP_DEVICE} over Taildrop...")
        run([TAILSCALE, "file", "cp", deb, f"{TAILDROP_DEVICE}:"])
        print("  sent")


if __name__ == "__main__":
    main()
