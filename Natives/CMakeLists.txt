cmake_minimum_required(VERSION 3.6)
project(Witch)

configure_file(${CMAKE_CURRENT_LIST_DIR}/config.h.in ${CMAKE_CURRENT_LIST_DIR}/config.h)

set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -target arm64-apple-ios -mcpu=apple-a9 -fcommon -fobjc-arc -ObjC -Wno-error=implicit-function-declaration -F'${CMAKE_OSX_SYSROOT}/System/Cryptexes/OS/System/Library/Frameworks' -mios-version-min=14.0")
set(CMAKE_C_FLAGS_DEBUG "-funwind-tables -g")

if("${CMAKE_HOST_SYSTEM_NAME}" MATCHES "Linux|^GNU$|Android")
set(GLOBAL_LDFLAGS "-isysroot ${CMAKE_OSX_SYSROOT} -Wl,-syslibroot,${CMAKE_OSX_SYSROOT} -fuse-ld=lld")
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} ${GLOBAL_LDFLAGS}")
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} ${GLOBAL_LDFLAGS}")
endif()

include_directories(
  "."
  "RamDonor"
  "LogEngine"
  "LogUpload"
  "debug"
  "external/AFNetworking/AFNetworking"
  "external/AFNetworking/UIKit+AFNetworking"
  "external/DBNumberedSlider/Classes"
  "external/NRFileManager"
  "external/UnzipKit/Source"
  "external/fishhook"
  "external/lzma"
  "external/mesa"
  "external/AltKit"
  "external/Apple"
  "external/ballpa1n"
  "external/ballpa1n/wrapped"
  "external/mach"
  "PluginKit"
  "../UI"
  "../UI/Common"
  "../UI/Common/MMMarkdown"
  "../UI/Root"
  "../UI/App"
  "../UI/Managers"
  "../UI/Screens/MainMenu"
  "../UI/Screens/CrashLog"
  "../UI/Screens/Game"
  "../UI/Screens/Mod"
  "../UI/Screens/Modpack"
  "../UI/Screens/Shader"
  "../UI/Screens/Server"
   "../UI/Screens/Settings"
   "../UI/Screens/Plugins"
   "../UI/Screens/Account"
   "../UI/Screens/Download"
   "../UI/Screens/FileBrowser"
  "../UI/Screens/Backup"
   "../UI/Screens/Perf"
   "../UI/Screens/JITMemory"
   "../UI/Screens/ProfileSettings"
   "../UI/Screens/AI"
   "../UI/Screens/Legal"
   "../UI/Screens/Changelog"
   "../UI/Screens/Intro"
   "../UI/Screens/Guide"
  "installer/modpack"
)

# For cacio support library
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -rpath @loader_path -rpath @executable_path/java_runtimes/java-8-openjdk/lib -rpath /usr/lib/jvm/java-8-openjdk/lib")

# EXT: stub library, delete after compile awt_xawt
add_library(awt_headless SHARED
  awt_xawt/empty.m
)
target_link_libraries(awt_headless)

# EXT: cacio support library
add_library(awt_xawt SHARED
  awt_xawt/xawt_fake.m
)
target_link_libraries(awt_xawt
  "-L'${CMAKE_CURRENT_LIST_DIR}/build'"
  awt_headless
)

set(CMAKE_FRAMEWORK_PATH "${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks")

# Flat namespace so LTW's eglGetProcAddress/gl* wrappers shadow ANGLE's
# (LTW is dlopen'd after ANGLE, so flat ns gives LTW priority).
# This mirrors Android's symbol resolution and is required for LTW's
# wrapper layer to intercept GL function lookups from LWJGL.
set(CMAKE_EXE_LINKER_FLAGS "${CMAKE_EXE_LINKER_FLAGS} -rpath @executable_path/Frameworks -rpath @loader_path/Frameworks -Wl,-flat_namespace -Wl,-undefined,dynamic_lookup")
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -rpath @executable_path/Frameworks -rpath @loader_path/Frameworks")

# ANGLE wrapper for 1.17+
add_library(tinygl4angle SHARED
  external/gl4es/string_utils.c
  external/gl4es/tinygl4angle.c
)
target_link_libraries(tinygl4angle
  "${GLOBAL_LDFLAGS}"
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework libEGL"
  "-framework libGLESv2"
)

# LTW (Large Thin Wrapper) - OpenGL core-to-ES wrapper
set(LTW_DIR "${CMAKE_CURRENT_LIST_DIR}/external/LTW/ltw/src/main/tinywrapper")
set(LTW_INCLUDES
  "${LTW_DIR}"
  "${LTW_DIR}/GL"
  "${CMAKE_CURRENT_LIST_DIR}/cmake/ltw_compat"
  "${LTW_DIR}/glsl_optimizer/include"
  "${LTW_DIR}/glsl_optimizer/src"
  "${LTW_DIR}/vgpu_shaderconv"
  "${LTW_DIR}/unordered_map"
)

include(cmake/ltw_sources.cmake)

file(GLOB_RECURSE GLSL_OPTIMIZER_SRC
  "${LTW_DIR}/glsl_optimizer/src/*.c"
  "${LTW_DIR}/glsl_optimizer/src/*.cpp"
)
list(FILTER GLSL_OPTIMIZER_SRC EXCLUDE REGEX ".*u_debug_stack_android\\.cpp$")

add_library(glsl_optimizer STATIC ${GLSL_OPTIMIZER_SRC})
target_include_directories(glsl_optimizer PRIVATE ${LTW_INCLUDES})
# Vulkan headers for nir_print.c / nir_vulkan.h. Prefer the MoltenVK
# submodule copy when checked out (local dev), else fall back to the
# minimal vendored copy (CI only inits the GL4ES deps, not MoltenVK).
if(EXISTS "${CMAKE_CURRENT_LIST_DIR}/external/MoltenVK/External/Vulkan-Headers/include/vulkan/vulkan_core.h")
  set(VULKAN_HEADERS_INCLUDE "${CMAKE_CURRENT_LIST_DIR}/external/MoltenVK/External/Vulkan-Headers/include")
else()
  set(VULKAN_HEADERS_INCLUDE "${CMAKE_CURRENT_LIST_DIR}/external/vulkan-headers-compat/include")
endif()
target_include_directories(glsl_optimizer PRIVATE "${VULKAN_HEADERS_INCLUDE}")
set_target_properties(glsl_optimizer PROPERTIES
  POSITION_INDEPENDENT_CODE ON
  CXX_STANDARD 17
  C_STANDARD 11
)
target_compile_definitions(glsl_optimizer PRIVATE
  _LIB NOMINMAX _USE_MATH_DEFINES __STDC_NO_THREADS__
  __STDC_LIMIT_MACROS __STDC_FORMAT_MACROS __STDC_CONSTANT_MACROS
  UTL_ARCH_LITTLE_ENDIAN UNIX
  HAVE_OPENGL HAVE_OPENGL_ES_1 HAVE_OPENGL_ES_2
  HAVE_TIMESPEC_GET HAVE_STRUCT_TIMESPEC
)

add_library(ltw SHARED ${LTW_CORE_SRC})
target_include_directories(ltw PRIVATE ${LTW_INCLUDES})
target_include_directories(ltw PRIVATE "${CMAKE_CURRENT_LIST_DIR}/external/MobileGlues/src/main/cpp/include")
target_link_libraries(ltw
  "${GLOBAL_LDFLAGS}"
  -Wl,-force_load,$<TARGET_FILE:glsl_optimizer>
  glsl_optimizer
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework libEGL"
  "-framework libGLESv2"
)
set_target_properties(ltw PROPERTIES
  C_STANDARD 11
  C_STANDARD_REQUIRED ON
)
target_compile_definitions(ltw PRIVATE
  _LIB NOMINMAX _USE_MATH_DEFINES __STDC_NO_THREADS__
  __STDC_LIMIT_MACROS __STDC_FORMAT_MACROS __STDC_CONSTANT_MACROS
  UTL_ARCH_LITTLE_ENDIAN UNIX
  HAVE_OPENGL HAVE_OPENGL_ES_1 HAVE_OPENGL_ES_2
)

# AFNetworking
add_library(AFNetworking SHARED
  external/AFNetworking/AFNetworking/AFSecurityPolicy.m
  external/AFNetworking/AFNetworking/AFHTTPSessionManager.m
  external/AFNetworking/AFNetworking/AFURLRequestSerialization.m
  external/AFNetworking/AFNetworking/AFURLSessionManager.m
  external/AFNetworking/AFNetworking/AFNetworkReachabilityManager.m
  external/AFNetworking/AFNetworking/AFURLResponseSerialization.m
  external/AFNetworking/UIKit+AFNetworking/AFNetworkActivityIndicatorManager.m
  external/AFNetworking/UIKit+AFNetworking/AFAutoPurgingImageCache.m
  external/AFNetworking/UIKit+AFNetworking/AFImageDownloader.m
  external/AFNetworking/UIKit+AFNetworking/UIButton+AFNetworking.m
  external/AFNetworking/UIKit+AFNetworking/UIImageView+AFNetworking.m
)
target_link_libraries(AFNetworking
  "-framework CoreGraphics"
  "-framework CoreServices"
  "-framework Security"
  "-framework SystemConfiguration"
  "-framework UIKit"
)

# MinecraftAccount JNI
add_library(AmethystAccountJNI SHARED
  authenticator/MinecraftAccountJNI.m
)
target_link_libraries(AmethystAccountJNI)

# Audio capture JNI bridge
add_library(audio_capture SHARED
  audio_capture_bridge.m
)
target_link_libraries(audio_capture
  "-framework AVFoundation"
)

# TouchController bridge: launcher-side JNI (IosSocketTransport/vibration/
# keyboard) lives in its OWN dylib so the launcher can System.load() it
# without registering the main executable with the launcher classloader.
# The game's Knot classloader must be the one that System.load()s
# Witch (via LWJGL's Library.<clinit>) so the game-side JNI
# stubs (top.fifthlight.touchcontroller...) resolve; loading the executable
# from the launcher first makes Knot's second System.load() fail with
# "already loaded in another classloader" and the game then crashes with
# UnsatisfiedLinkError on the first GLFW native call.
add_library(TouchControllerBridge SHARED
  touchcontroller_launcher.c
  touchcontroller_jni_bridge.c
  touchcontroller_vibration.m
  touchcontroller_keyboard.m
)
target_link_libraries(TouchControllerBridge
  "${GLOBAL_LDFLAGS}"
  "-framework UIKit"
  "-framework Foundation"
  "-framework QuartzCore"
)
set_target_properties(TouchControllerBridge PROPERTIES
  MACOSX_RPATH TRUE
  INSTALL_NAME_DIR "@rpath"
)

# TouchController game-side JNI bridge: stubs for
# top.fifthlight.touchcontroller.common.platform.ios.Transport, loaded by the
# game's Knot classloader (via LWJGL's Library.<clinit>). It MUST be a dylib:
# the launcher loads the main executable first (UIKit static init), so a Knot
# System.load of the executable fails with "already loaded in another
# classloader" and the game can never resolve JNI symbols that live in the
# executable (as seen with Transport.new -> UnsatisfiedLinkError).
add_library(TouchControllerGameBridge SHARED
  touchcontroller_game_bridge.c
)
target_link_libraries(TouchControllerGameBridge
  "${GLOBAL_LDFLAGS}"
  "-Wl,-undefined,dynamic_lookup"
)
set_target_properties(TouchControllerGameBridge PROPERTIES
  MACOSX_RPATH TRUE
  INSTALL_NAME_DIR "@rpath"
)

# Witch
add_executable(Witch
  dyld_bypass_validation.m
  dyld_patch_platform.m
  jit_vm_remap_hook.m
  main.m
  main_hook.m
  JavaLauncher.m
  RamDonor/WitchRamBudget.m
  RamDonor/WitchRamDonor.m
  RamDonor/WitchRamDonorJVMBridge.m
  external/fishhook/fishhook.c
  UIKit+hook.m
  MemSampler.m
  WitchMemoryPressure.m
  WitchRamAlert.m
  PerfRecorder.m

  authenticator/BaseAuthenticator.m
  authenticator/LocalAuthenticator.m
  authenticator/MicrosoftAuthenticator.m
  authenticator/ElyAuthenticator.m

  ctxbridges/gl_bridge.m
  ctxbridges/gl_sync_shim.m
  ctxbridges/osm_bridge.m
  ctxbridges/vk_bridge.m
  ctxbridges/mesa_egl_bridge.m
  ctxbridges/tglmt_bridge.m
  ctxbridges/gl4metal_bridge.m

  debug/DebugServer.m
 
  customcontrols/ControlButton.m
  customcontrols/ControlDrawer.m
  customcontrols/ControlJoystick.m
  customcontrols/ControlLayout.m
  customcontrols/ControlSubButton.m
  customcontrols/CustomControlsUtils.m
  customcontrols/ControlLayoutConverter.m
  customcontrols/NSPredicateUtilitiesExternal.m

  external/DBNumberedSlider/Classes/DBNumberedSlider.m
  external/NRFileManager/NSFileManager+NRFileManager.m
  external/ballpa1n/HostManager.c
  external/ballpa1n/wrapped/HostManagerBridge.m
  external/mach/mach_excServer.c

  installer/FabricUtils.m
  installer/modpack/ModpackUtils.m
  installer/modpack/ModpackAPI.m

  input/ControllerInput.m
  input/GyroInput.m
  input/KeyboardInput.m
  input/TelexComposer.m
  input/TelexInput.m
  input/RomajiConverter.m

  AccountListViewController.m
  AppDelegate.m
  CustomControlsViewController.m
  CustomControlsViewController+UndoManager.m
  DownloadProgressViewController.m
  FileListViewController.m
  GameSurfaceView.m
  JavaGUIViewController.m
  LauncherPreferences.m
  LauncherPrefContCfgViewController.m
  LauncherPrefGameDirViewController.m
  LauncherPrefManageJREViewController.m
  MinecraftResourceDownloadTask.m
  MinecraftResourceUtils.m
  PickTextField.m
  PLLogOutputView.m
  PLPickerView.m
  PLPreferences.m
  PLProfiles.m
  SceneDelegate.m
  SceneExternalDelegate.m
  SurfaceViewController.m
  TapIndicatorView.m
  SurfaceViewController+HangDetect.m
  SurfaceViewController+LaunchSplash.m
  LaunchSplashView.m
  WitchLogOverlay.m
  WitchScrollingLogView.m
  GameLaunchChecks.m
  SurfaceViewController+ExternalDisplay.m
  SurfaceViewController+LogView.m
  SurfaceViewController+Navigation.m
  SurfaceViewController+Widget.m
  TrackedTextField.m
  system_monitor.m
  frame_timing.c
egl_bridge.m
    ZinkConfig.m
    MobileGLConfig.m
    SimpleFPEConfig.m
    TGLMTConfig.m
    GL4MetalConfig.m
    input_bridge_v3.m
    ios_uikit_bridge.m
    utils.m
    WitchBranchDefaults.m
    PluginKit/WitchPlugin.m
    PluginKit/WitchPluginManager.m
    PluginKit/WitchPluginRuntime.m
    PluginKit/WitchPluginRisk.m
    PluginKit/WitchPluginSandbox.m
    PluginKit/WitchPluginTheme.m
    PluginKit/WitchPluginUpdateService.m
    PluginKit/WitchPluginVersion.m

   # UI
   ../UI/Common/ThemeManager.m
   ../UI/Common/FontManager.m
   ../UI/Common/MarkdownRenderer.m
   ../UI/Common/MMMarkdown/MMDocument.m
   ../UI/Common/MMMarkdown/MMElement.m
   ../UI/Common/MMMarkdown/MMGenerator.m
   ../UI/Common/MMMarkdown/MMHTMLParser.m
   ../UI/Common/MMMarkdown/MMMarkdown.m
   ../UI/Common/MMMarkdown/MMParser.m
   ../UI/Common/MMMarkdown/MMScanner.m
   ../UI/Common/MMMarkdown/MMSpanParser.m
   ../UI/Common/HapticManager.m
   ../UI/Common/LauncherLogoManager.m
   ../UI/Common/ElySkinHead.m
   ../UI/Common/CustomButton.m
   ../UI/Common/CustomSlider.m
   ../UI/Common/BlurContainerView.m
   ../UI/Common/TransitionAnimator.m
   ../UI/Common/UIView+AmethystExtensions.m
   ../UI/Common/DownloadProgressOverlay.m
   ../UI/Common/InstallerProgressViewController.m
    ../UI/Common/AmethystProjectCell.m
    ../UI/Common/UIView+LiquidGlass.m
    ../UI/Common/AmethystGlassControl.m
    ../UI/Common/UIButton+AmethystGlass.m
    ../UI/Common/AmethystBlurView.m
    ../UI/Common/UILabel+AmethystMarquee.m
    ../UI/Common/LinearProgressView.m
   ../UI/Common/BlurredDialog.m
   ../UI/Common/AppErrorDialog.m
   ../UI/Common/ErrorPresenter.m
   ../UI/Common/AppSheet.m
    ../UI/Common/AmethystNoticePanel.m
    ../UI/Common/AmethystFloatingKeyboard.m
    ../UI/Root/AmethystRootViewController.m
   ../UI/Root/TopBarView.m
   ../UI/Root/SidebarViewController.m
   ../UI/Root/RightPanelViewController.m
   ../UI/App/MainCoordinator.m
   ../UI/Managers/VersionDirectoryManager.m
   ../UI/Managers/DownloadManager.m
    ../UI/Managers/CursorManager.m
    ../UI/Managers/CursorShapeRenderer.m
    ../UI/Managers/CursorTypeManager.m
    ../UI/Managers/WindowsCursorParser.m
    ../UI/Managers/InstalledModsManager.m
   ../UI/Managers/ModpackExporter.m
   ../UI/Managers/DependencyResolver.m
   ../UI/Managers/ProfileAvatarManager.m
   ../UI/Managers/ModIconReader.m
   ../UI/Managers/ModMetadataReader.m
   ../UI/Managers/ModUpdateChecker.m
   ../UI/Managers/WitchUpdateService.m
   ../UI/Managers/WitchRuntimeService.m
   ../UI/Managers/WitchJREPatcher.c
   ../UI/Managers/WitchJITHelperClient.m
   ../UI/Managers/WitchJITCoordinator.m
   ../UI/Managers/WitchVPNHelper.m
   ../UI/Screens/JITMemory/WitchJITSettingsViewController.m
   ../UI/Screens/Legal/WitchLegalService.m
   ../UI/Screens/Legal/WitchLegalViewController.m
   ../UI/Screens/Changelog/WitchChangelogService.m
   ../UI/Screens/Intro/WitchIntroViewController.m
   ../UI/Screens/Intro/WitchLaunchGateViewController.m
   ../UI/Screens/Guide/WitchGuideViewController.m
    ../UI/Screens/MainMenu/MainMenuViewController.m
     WitchAIService.m
     WitchLogReporter.m
     LogEngine/WitchLogIndex.m
     LogEngine/WitchLogSnapshot.m
     LogUpload/WitchLogUpload.m
     WitchAppAttest.m
     WitchCrypto.m
   ../UI/Screens/CrashLog/CrashLogAnalyzer.m
   ../UI/Screens/CrashLog/CrashScreenViewController.m
   ../UI/Screens/AI/WitchAIChatViewController.m
   ../UI/Screens/Game/GameListViewController.m
   ../UI/Screens/Mod/ModListViewController.m
   ../UI/Screens/Mod/ModDetailViewController.m
   ../UI/Screens/Mod/MrpackInstaller.m
   ../UI/Screens/Mod/ModrinthService.m
   ../UI/Screens/Mod/CurseForgeService.m
   ../UI/Screens/Mod/ModSourceService.m
   ../UI/Screens/Modpack/ModpackListViewController.m
   ../UI/Screens/Shader/ShaderListViewController.m
   ../UI/Screens/Server/ServerListViewController.m
   ../UI/Screens/Settings/SettingsViewController.m
   ../UI/Screens/Settings/StorageManagerViewController.m
   ../UI/Screens/Settings/CreditsService.m
    ../UI/Screens/Settings/CursorSettingsViewController.m
    ../UI/Screens/Settings/CursorTypeDetailViewController.m
    ../UI/Screens/Settings/CursorHitboxEditorViewController.m
   ../UI/Screens/Settings/LauncherUpdateViewController.m
   ../UI/Screens/Settings/RuntimeDownloadViewController.m
   ../UI/Screens/Settings/F3SettingsViewController.m
   ../UI/Screens/Plugins/PluginsViewController.m
   ../UI/Screens/Plugins/PluginDetailViewController.m
   ../UI/Screens/Plugins/PluginSettingsViewController.m
   ../UI/Screens/Plugins/PluginInstallFlow.m
   ../UI/Screens/Plugins/PluginRiskBadgeView.m
   ../UI/Screens/Account/AccountViewController.m
   ../UI/Screens/Account/Skin3DView.m
   ../UI/Screens/Account/SkinTextureManager.m
   ../UI/Screens/Perf/PerfSettingsViewController.m
   ../UI/Screens/Perf/PerfHistoryViewController.m
   ../UI/Screens/Perf/PerfChartViewController.m
   ../UI/Screens/Perf/PerfChartRenderer.m
   ../UI/Screens/Perf/PerfSessionStore.m
   ../UI/Screens/ProfileSettings/ProfileSettingsViewController.m
   ../UI/Screens/ProfileSettings/ProfileTabbedPageViewController.m
   ../UI/Screens/ProfileSettings/ProfileOverviewVC.m
   ../UI/Screens/ProfileSettings/ProfileContentListVC.m
   ../UI/Screens/ProfileSettings/ProfileWorldsVC.m
   ../UI/Screens/ProfileSettings/ProfileItemCell.m
   ../UI/Screens/Download/DownloadHubViewController.m
   ../UI/Screens/Download/DownloadTasksViewController.m
   ../UI/Screens/Download/VersionBrowserViewController.m
    ../UI/Screens/Download/MapListViewController.m
    ../UI/Screens/Download/ResourcePackListViewController.m
    ../UI/Screens/FileBrowser/FileBrowserViewController.m
   ../UI/Screens/Backup/BackupConfig.m
   ../UI/Screens/Backup/BackupRecord.m
   ../UI/Screens/Backup/BackupStore.m
   ../UI/Screens/Backup/BackupKeychain.m
   ../UI/Screens/Backup/BackupOAuth.m
   ../UI/Screens/Backup/BackupHTTP.m
   ../UI/Screens/Backup/BackupDestinations.m
   ../UI/Screens/Backup/BackupManager.m
   ../UI/Screens/Backup/BackupScheduler.m
   ../UI/Screens/Backup/BackupSettingsViewController.m
   ../UI/Screens/Backup/BackupHistoryViewController.m
   ../UI/Screens/Backup/BackupScopeViewController.m
)

if("${CMAKE_HOST_SYSTEM_NAME}" MATCHES "Linux|^GNU$|Android")
target_sources(Witch PUBLIC non_darwin_utils.m)
endif()

# FidelityFX SDK (FSR1 / FSR2 / FSR3Upscaler / FrameInterpolation), Vulkan backend.
# Bridge code lives in Natives/upscaler/ and talks to the SDK through the public host API.
# Prefer the MoltenVK copy of Vulkan-Headers, fall back to the vendored
# compat copy so CI does not need the (large) MoltenVK submodule checked out.
if(EXISTS "${CMAKE_CURRENT_LIST_DIR}/external/MoltenVK/External/Vulkan-Headers/include/vulkan/vulkan.h")
  set(FFX_VULKAN_HEADERS_INCLUDE "${CMAKE_CURRENT_LIST_DIR}/external/MoltenVK/External/Vulkan-Headers/include")
else()
  set(FFX_VULKAN_HEADERS_INCLUDE "${CMAKE_CURRENT_LIST_DIR}/external/vulkan-headers-compat/include")
endif()
add_subdirectory(${CMAKE_CURRENT_LIST_DIR}/external/FidelityFX-SDK/ios ffx_fsr3)
target_sources(Witch PRIVATE upscaler/ffx_bridge.cpp)
target_include_directories(Witch PRIVATE
  ${CMAKE_CURRENT_LIST_DIR}/upscaler
  ${CMAKE_CURRENT_LIST_DIR}/external/FidelityFX-SDK/sdk/include
  ${CMAKE_CURRENT_LIST_DIR}/external/FidelityFX-SDK/sdk/src/components/fsr3upscaler
  ${CMAKE_CURRENT_LIST_DIR}/external/FidelityFX-SDK/sdk/src/components/opticalflow
  ${FFX_VULKAN_HEADERS_INCLUDE}
)

target_link_libraries(Witch
  PUBLIC AFNetworking
  ffx_fsr3_vk
  "-liconv"
  "-lc++"
  TouchControllerBridge
  lzma
  z
  "-F'${CMAKE_CURRENT_LIST_DIR}/build'"
  "-F'${CMAKE_CURRENT_LIST_DIR}/resources/Frameworks'"
  "-framework AltKit"
  "-framework AuthenticationServices"
  "-framework AVFoundation"
  "-framework BackgroundTasks"
  "-framework CAltKit"
  "-framework CoreFoundation"
  "-framework CoreGraphics"
  "-framework CoreImage"
  "-framework CoreMotion"
  "-framework GameController"
  "-framework IOSurface"
  "-framework IOKit"
  "-framework JavaScriptCore"
  "-framework PhotosUI"
  "-framework QuartzCore"
  "-framework SceneKit"
  "-framework Security"
  "-framework Metal"
  "-framework MetalKit"
  "-framework UIKit"
  "-framework UniformTypeIdentifiers"
  "-framework UnzipKit"
  "-framework WebKit"
  "-framework DeviceCheck"
  "-weak_framework SafariServices"
)
set_target_properties(Witch PROPERTIES
  MACOSX_BUNDLE TRUE
  MACOSX_FRAMEWORK_IDENTIFIER org.cmake.ExecutableTarget
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_LIST_DIR}/Info.plist"
  CXX_STANDARD 23
  CXX_STANDARD_REQUIRED ON
  OBJCXX_STANDARD 23
  OBJCXX_STANDARD_REQUIRED ON
)

# LiquidGlassKit: Swift + Metal fallback for Liquid Glass on iOS 14-18.
# Built as a dynamic framework so the Swift runtime pieces resolve from the
# OS framework cache and both ObjC and Swift callers can share one renderer.
set(LGK_SOURCE_DIR "${CMAKE_CURRENT_LIST_DIR}/external/LiquidGlassKit")
set(LGK_SWIFT_DIR "${LGK_SOURCE_DIR}/Sources/LiquidGlassKit")
set(LGK_FRAMEWORK_DIR "${CMAKE_BINARY_DIR}/LiquidGlassKit.framework")
set(LGK_FRAMEWORK_BIN "${LGK_FRAMEWORK_DIR}/LiquidGlassKit")
set(LGK_STAMP "${CMAKE_BINARY_DIR}/LiquidGlassKit.framework.stamp")
set(LGK_SWIFT_SOURCES
  "${LGK_SWIFT_DIR}/LiquidGlassEffectView.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassSlider.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassSwitch.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassView.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassCPUView.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassRenderView.swift"
  "${LGK_SWIFT_DIR}/LiquidLensView.swift"
  "${LGK_SWIFT_DIR}/ZeroCopyBridge.swift"
  "${LGK_SWIFT_DIR}/LiquidGlassKitBridge.swift"
)
add_custom_command(
  OUTPUT "${LGK_STAMP}" "${LGK_FRAMEWORK_BIN}" "${LGK_FRAMEWORK_DIR}/default.metallib"
  COMMAND "${CMAKE_COMMAND}" -E rm -rf "${LGK_FRAMEWORK_DIR}"
  COMMAND "${CMAKE_COMMAND}" -E make_directory
    "${LGK_FRAMEWORK_DIR}/Headers" "${LGK_FRAMEWORK_DIR}/Modules"
  COMMAND xcrun --sdk iphoneos swiftc -parse-as-library -emit-library -emit-module
    -emit-module-path "${LGK_FRAMEWORK_DIR}/Modules/LiquidGlassKit.swiftmodule"
    -module-name LiquidGlassKit -target arm64-apple-ios14.0 -sdk "${CMAKE_OSX_SYSROOT}"
    -O -whole-module-optimization
    -Xlinker -install_name -Xlinker @rpath/LiquidGlassKit.framework/LiquidGlassKit
    -o "${LGK_FRAMEWORK_BIN}" ${LGK_SWIFT_SOURCES}
  COMMAND xcrun --sdk iphoneos swiftc -parse-as-library -emit-module
    -emit-module-path "${CMAKE_BINARY_DIR}/LiquidGlassKit-header.swiftmodule"
    -emit-objc-header -emit-objc-header-path "${LGK_FRAMEWORK_DIR}/Headers/LiquidGlassKit-Swift.h"
    -module-name LiquidGlassKit -target arm64-apple-ios14.0 -sdk "${CMAKE_OSX_SYSROOT}"
    -O ${LGK_SWIFT_SOURCES}
  COMMAND xcrun --sdk iphoneos metal -target air64-apple-ios14.0 -c
    "${LGK_SWIFT_DIR}/LiquidGlassFragment.metal" -o "${CMAKE_BINARY_DIR}/LiquidGlassFragment.air"
  COMMAND xcrun --sdk iphoneos metal -target air64-apple-ios14.0 -c
    "${LGK_SWIFT_DIR}/LiquidGlassVertex.metal" -o "${CMAKE_BINARY_DIR}/LiquidGlassVertex.air"
  COMMAND xcrun --sdk iphoneos metallib
    "${CMAKE_BINARY_DIR}/LiquidGlassFragment.air" "${CMAKE_BINARY_DIR}/LiquidGlassVertex.air"
    -o "${LGK_FRAMEWORK_DIR}/default.metallib"
  COMMAND "${CMAKE_COMMAND}" -E copy
    "${LGK_SOURCE_DIR}/LiquidGlassKit-Info.plist" "${LGK_FRAMEWORK_DIR}/Info.plist"
  COMMAND "${CMAKE_COMMAND}" -E copy
    "${LGK_SOURCE_DIR}/module.modulemap" "${LGK_FRAMEWORK_DIR}/Modules/module.modulemap"
  COMMAND "${CMAKE_COMMAND}" -E touch "${LGK_STAMP}"
  DEPENDS ${LGK_SWIFT_SOURCES}
    "${LGK_SWIFT_DIR}/LiquidGlassFragment.metal"
    "${LGK_SWIFT_DIR}/LiquidGlassVertex.metal"
    "${LGK_SOURCE_DIR}/LiquidGlassKit-Info.plist"
    "${LGK_SOURCE_DIR}/module.modulemap"
  VERBATIM
)
add_custom_target(LiquidGlassKitFramework DEPENDS "${LGK_STAMP}")
add_dependencies(Witch LiquidGlassKitFramework)
set_property(TARGET Witch APPEND PROPERTY LINK_DEPENDS
  "${LGK_FRAMEWORK_BIN};${LGK_STAMP}"
)
target_compile_options(Witch PRIVATE "-F${CMAKE_BINARY_DIR}")
target_link_libraries(Witch PRIVATE
  "-F${CMAKE_BINARY_DIR}"
  "-framework LiquidGlassKit"
)
add_custom_command(TARGET Witch POST_BUILD
  COMMAND "${CMAKE_COMMAND}" -E make_directory "$<TARGET_BUNDLE_DIR:Witch>/Frameworks"
  COMMAND "${CMAKE_COMMAND}" -E rm -rf "$<TARGET_BUNDLE_DIR:Witch>/Frameworks/LiquidGlassKit.framework"
  COMMAND "${CMAKE_COMMAND}" -E copy_directory
    "${LGK_FRAMEWORK_DIR}" "$<TARGET_BUNDLE_DIR:Witch>/Frameworks/LiquidGlassKit.framework"
  VERBATIM
)
