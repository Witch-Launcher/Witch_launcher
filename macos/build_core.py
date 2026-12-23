#!/usr/bin/env python3
import argparse
import concurrent.futures
import os
import pathlib
import shutil
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
BUILD_ROOT = REPO / "build" / "macos-core"

UI_EXCLUDES = {
    "UI/Screens/Download/DependencyDownloadViewController.m",
    "UI/Screens/ProfileSettings/ProfileInstalledItemsViewController.m",
}

NATIVE_CORE = [
    "authenticator/BaseAuthenticator.m",
    "authenticator/LocalAuthenticator.m",
    "authenticator/MicrosoftAuthenticator.m",
    "authenticator/ElyAuthenticator.m",
    "debug/DebugServer.m",
    "installer/FabricUtils.m",
    "installer/modpack/ModpackUtils.m",
    "installer/modpack/ModpackAPI.m",
    "LauncherPreferences.m",
    "LauncherPrefContCfgViewController.m",
    "LauncherPrefGameDirViewController.m",
    "LauncherPrefManageJREViewController.m",
    "MinecraftResourceDownloadTask.m",
    "MinecraftResourceUtils.m",
    "PLLogOutputView.m",
    "PLPreferences.m",
    "PLProfiles.m",
    "PLPickerView.m",
    "PickTextField.m",
    "WitchBranchDefaults.m",
    "WitchCrypto.m",
    "AccountListViewController.m",
    "DownloadProgressViewController.m",
    "FileListViewController.m",
    "GameLaunchChecks.m",
    "TrackedTextField.m",
]

NATIVE_EXTERNAL = [
    "external/AFNetworking/AFNetworking/AFSecurityPolicy.m",
    "external/AFNetworking/AFNetworking/AFHTTPSessionManager.m",
    "external/AFNetworking/AFNetworking/AFURLRequestSerialization.m",
    "external/AFNetworking/AFNetworking/AFURLSessionManager.m",
    "external/AFNetworking/AFNetworking/AFNetworkReachabilityManager.m",
    "external/AFNetworking/AFNetworking/AFURLResponseSerialization.m",
    "external/AFNetworking/UIKit+AFNetworking/AFNetworkActivityIndicatorManager.m",
    "external/AFNetworking/UIKit+AFNetworking/AFAutoPurgingImageCache.m",
    "external/AFNetworking/UIKit+AFNetworking/AFImageDownloader.m",
    "external/AFNetworking/UIKit+AFNetworking/UIButton+AFNetworking.m",
    "external/AFNetworking/UIKit+AFNetworking/UIImageView+AFNetworking.m",
    "external/DBNumberedSlider/Classes/DBNumberedSlider.m",
    "external/NRFileManager/NSFileManager+NRFileManager.m",
]

FRAMEWORKS = [
    "UIKit", "Foundation", "QuartzCore", "CoreGraphics", "CoreText", "CoreImage",
    "CoreVideo", "CoreMedia", "CoreAudio", "AudioToolbox", "AVFoundation", "AVKit",
    "WebKit", "PhotosUI", "UniformTypeIdentifiers", "Security", "Metal", "MetalKit",
    "Accelerate", "LocalAuthentication", "UserNotifications", "BackgroundTasks",
    "StoreKit", "SafariServices", "AuthenticationServices", "Network",
    "SystemConfiguration", "MobileCoreServices", "CoreLocation", "MapKit",
    "MediaPlayer", "CoreHaptics", "CoreTelephony", "GameController", "MessageUI",
    "Contacts", "EventKit", "EventKitUI", "Intents", "IntentsUI", "WidgetKit",
    "LinkPresentation", "Vision", "NaturalLanguage", "Speech", "SwiftUI", "Combine",
    "CoreServices", "CFNetwork", "QuickLook", "UniformTypeIdentifiers",
]

INCLUDE_DIRS = [
    ".",
    "Natives",
    "UI",
    "UI/Common",
    "UI/Common/MMMarkdown",
    "UI/Root",
    "UI/App",
    "UI/Managers",
    "UI/Screens",
    "Natives/authenticator",
    "Natives/debug",
    "Natives/LogEngine",
    "Natives/LogUpload",
    "Natives/PluginKit",
    "Natives/RamDonor",
    "Natives/installer/modpack",
    "Natives/external/AFNetworking/AFNetworking",
    "Natives/external/AFNetworking/UIKit+AFNetworking",
    "Natives/external/DBNumberedSlider/Classes",
    "Natives/external/NRFileManager",
    "Natives/external/UnzipKit/Source",
    "Natives/external/lzma",
    "Natives/external/Apple",
    "Natives/external/fishhook",
]


def run(cmd, cwd=None, capture=False):
    if capture:
        result = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    else:
        result = subprocess.run(cmd, cwd=cwd)
    if result.returncode != 0:
        if capture:
            print(result.stdout + result.stderr)
        raise SystemExit(result.returncode)
    return result


def sdk_path():
    return subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()


def build_liquid_glass(arch, build_dir, sdk):
    fw = build_dir / "LiquidGlassKit.framework"
    if fw.exists():
        shutil.rmtree(fw)
    (fw / "Headers").mkdir(parents=True)
    (fw / "Modules").mkdir(parents=True)
    sources = sorted((REPO / "Natives/external/LiquidGlassKit/Sources/LiquidGlassKit").glob("*.swift"))
    cmd = [
        "xcrun", "--sdk", "macosx", "swiftc",
        "-target", f"{arch}-apple-ios14.0-macabi",
        "-sdk", sdk,
        "-F", f"{sdk}/System/iOSSupport/System/Library/Frameworks",
        "-Xcc", f"-F{sdk}/System/iOSSupport/System/Library/Frameworks",
        "-swift-version", "5",
        "-parse-as-library",
        "-emit-library",
        "-module-name", "LiquidGlassKit",
        "-emit-module",
        "-emit-module-path", str(fw / "Modules/LiquidGlassKit.swiftmodule"),
        "-emit-objc-header",
        "-emit-objc-header-path", str(fw / "Headers/LiquidGlassKit-Swift.h"),
        "-Xlinker", "-install_name",
        "-Xlinker", "@rpath/LiquidGlassKit.framework/LiquidGlassKit",
        "-o", str(fw / "LiquidGlassKit"),
    ] + [str(s) for s in sources]
    print(f"[LGK] compiling {len(sources)} Swift files ({arch})")
    run(cmd)
    shutil.copy2(REPO / "macos/LiquidGlassKit-Info.plist", fw / "Info.plist")
    metal_dir = REPO / "Natives/external/LiquidGlassKit/Sources/LiquidGlassKit"
    air_dir = build_dir / "obj"
    air_dir.mkdir(parents=True, exist_ok=True)
    metal_target = "air64-apple-ios14.0-macabi"
    airs = []
    for name in ("LiquidGlassFragment", "LiquidGlassVertex"):
        air = air_dir / f"{name}.air"
        run(["xcrun", "--sdk", "macosx", "metal", "-target", metal_target,
             "-c", str(metal_dir / f"{name}.metal"), "-o", str(air)])
        airs.append(str(air))
    print(f"[LGK] compiling Metal shaders ({arch})")
    run(["xcrun", "--sdk", "macosx", "metallib", *airs, "-o", str(fw / "default.metallib")])
    return fw


def compile_jobs(jobs, build_dir, sdk, arch):
    obj_dir = build_dir / "obj"
    obj_dir.mkdir(parents=True, exist_ok=True)
    cmd_base = [
        "xcrun", "--sdk", "macosx", "clang",
        "-target", f"{arch}-apple-ios14.0-macabi",
        "-isysroot", sdk,
        "-fobjc-arc",
        "-fmodules",
        f"-fmodules-cache-path={build_dir}/module-cache",
        "-Wno-deprecated-declarations",
        "-Wno-nullability-completeness",
        "-Wno-objc-root-class",
        "-Wno-arc-retain-cycles",
        "-F", f"{sdk}/System/iOSSupport/System/Library/Frameworks",
        "-I", f"{sdk}/System/iOSSupport/usr/include",
        "-F", str(build_dir),
    ]
    for rel in INCLUDE_DIRS:
        cmd_base += ["-I", str(REPO / rel)]
    for d in sorted((REPO / "UI").rglob("*")):
        if d.is_dir():
            cmd_base += ["-I", str(d)]

    def compile_one(job):
        source = REPO / job
        obj = obj_dir / (job.replace("/", "_") + ".o")
        log = obj_dir / (job.replace("/", "_") + ".log")
        cmd = cmd_base + ["-c", str(source), "-o", str(obj)]
        result = subprocess.run(cmd, capture_output=True, text=True)
        log.write_text(result.stdout + result.stderr)
        return job, result.returncode, result.stdout + result.stderr, obj

    failures = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(2, os.cpu_count() or 4)) as pool:
        for job, rc, output, obj in pool.map(compile_one, jobs):
            if rc != 0:
                failures.append((job, output))
            else:
                print(f"[cc] ok {job}")
    if failures:
        for job, output in failures:
            print(f"[cc] FAILED {job}")
            for line in output.splitlines():
                if "error:" in line or "fatal error:" in line:
                    print("    " + line)
        raise SystemExit(1)
    return [obj_dir / (j.replace("/", "_") + ".o") for j in jobs]


def copy_resources(app, build_dir, fw):
    res = app / "Contents/Resources"
    res.mkdir(parents=True, exist_ok=True)
    src = REPO / "Natives/resources"
    shutil.copy2(src / "Assets.car", res / "Assets.car")
    for path in src.glob("*.lproj"):
        shutil.copytree(path, res / path.name, dirs_exist_ok=True)
    for name in ("logo-dark.png", "logo-light.png", "logo-dev.png", "logo-minimal.png",
                 "logo-main-dark.png", "logo-main-light.png", "brand-mark.png", "brand-wordmark.png",
                 "news.md"):
        p = src / name
        if p.exists():
            shutil.copy2(p, res / name)
    legal = src / "legal"
    if legal.is_dir():
        shutil.copytree(legal, res / "legal", dirs_exist_ok=True)
    fw_dst = app / "Contents/Frameworks/LiquidGlassKit.framework"
    if fw_dst.exists():
        shutil.rmtree(fw_dst)
    shutil.copytree(fw, fw_dst)
    if (fw / "default.metallib").exists():
        shutil.copy2(fw / "default.metallib", res / "default.metallib")


def link_app(app, objs, build_dir, sdk, arch):
    exe = app / "Contents/MacOS/Witch"
    exe.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcrun", "--sdk", "macosx", "clang",
        "-target", f"{arch}-apple-ios14.0-macabi",
        "-isysroot", sdk,
        "-F", f"{sdk}/System/iOSSupport/System/Library/Frameworks",
        "-I", f"{sdk}/System/iOSSupport/usr/include",
        "-F", str(build_dir),
        "-L", str(build_dir),
        "-Wl,-undefined,dynamic_lookup",
        "-Wl,-rpath,@executable_path/../Frameworks",
        "-o", str(exe),
    ]
    cmd += [str(o) for o in objs]
    cmd += ["-framework", "LiquidGlassKit"]
    for fw in FRAMEWORKS:
        cmd += ["-framework", fw]
    cmd += ["-lobjc", "-lz", "-liconv", "-lsqlite3", "-lxml2", "-lbz2", "-lc++"]
    print(f"[link] {len(objs)} objects")
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print((result.stdout + result.stderr)[-4000:])
        raise SystemExit(result.returncode)


def build_arch(arch, clean=False, keep_objects=False):
    build_dir = BUILD_ROOT / arch
    app = build_dir / "Witch.app"
    if clean and build_dir.exists():
        shutil.rmtree(build_dir)
    build_dir.mkdir(parents=True, exist_ok=True)
    sdk = sdk_path()

    fw = build_liquid_glass(arch, build_dir, sdk)

    ui_sources = sorted(
        str(p.relative_to(REPO)) for p in (REPO / "UI").rglob("*.m")
        if str(p.relative_to(REPO)) not in UI_EXCLUDES
    )
    jobs = ui_sources + ["Natives/" + j for j in NATIVE_CORE] + ["Natives/" + j for j in NATIVE_EXTERNAL]
    jobs += ["macos/CoreMain.m", "macos/CoreStubs.m"]
    print(f"[build] {len(jobs)} sources for {arch}")
    objs = compile_jobs(jobs, build_dir, sdk, arch)

    if app.exists():
        shutil.rmtree(app)
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copy2(REPO / "macos/Info.plist", app / "Contents/Info.plist")
    copy_resources(app, build_dir, fw)
    link_app(app, objs, build_dir, sdk, arch)

    print(f"[done] {app}")
    run(["codesign", "--force", "--deep", "--sign", "-", str(app)])
    print(f"[sign] ad-hoc signed")
    if not keep_objects:
        obj_dir = build_dir / "obj"
        if obj_dir.exists():
            shutil.rmtree(obj_dir)
    return app


def build_universal():
    x86_app = build_arch("x86_64")
    arm_app = build_arch("arm64")
    universal_dir = BUILD_ROOT / "universal"
    universal_app = universal_dir / "Witch.app"
    if universal_dir.exists():
        shutil.rmtree(universal_dir)
    universal_dir.mkdir(parents=True, exist_ok=True)
    shutil.copytree(x86_app, universal_app)

    pairs = [
        ("Contents/MacOS/Witch", "Contents/MacOS/Witch"),
        ("Contents/Frameworks/LiquidGlassKit.framework/LiquidGlassKit",
         "Contents/Frameworks/LiquidGlassKit.framework/LiquidGlassKit"),
    ]
    for rel_x86, rel_out in pairs:
        a = x86_app / rel_x86
        b = arm_app / rel_x86
        out = universal_app / rel_out
        if out.exists():
            out.unlink()
        run(["lipo", "-create", str(a), str(b), "-output", str(out)])
        print(f"[lipo] {rel_out}: {subprocess.check_output(['lipo', '-archs', str(out)], text=True).strip()}")

    run(["codesign", "--force", "--deep", "--sign", "-", str(universal_app)])
    print(f"[sign] universal ad-hoc signed")
    print(f"[done] {universal_app}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", choices=["x86_64", "arm64", "universal"], default=None)
    parser.add_argument("--clean", action="store_true")
    parser.add_argument("--keep-objects", action="store_true")
    args = parser.parse_args()
    if args.arch == "universal":
        build_universal()
        return
    arch = args.arch or ("arm64" if os.uname().machine == "arm64" else "x86_64")
    build_arch(arch, clean=args.clean, keep_objects=args.keep_objects)


if __name__ == "__main__":
    main()
