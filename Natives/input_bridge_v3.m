/*
 * V3 input bridge implementation.
 *
 * Status:
 * - Active development
 * - Works with some bugs:
 *  + Modded versions gives broken stuff..
 */

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "AppDelegate.h"
#import "SurfaceViewController.h"

#include <assert.h>
#include <dlfcn.h>
#include <libgen.h>
#include <mach/mach.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <os/proc.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

#include "jni.h"
#include "glfw_keycodes.h"
#include "ios_uikit_bridge.h"
#include "utils.h"
#import "LauncherPreferences.h"

#include "JavaLauncher.h"
#include "touchcontroller_jni_bridge.h"

jint (*orig_ProcessImpl_forkAndExec)(JNIEnv *env, jobject process, jint mode, jbyteArray helperpath, jbyteArray prog, jbyteArray argBlock, jint argc, jbyteArray envBlock, jint envc, jbyteArray dir, jintArray std_fds, jboolean redirectErrorStream);
jlong (*orig_ProcessHandleImpl_isAlive0)(JNIEnv *env, jclass clazz, jlong jpid);

NSString* processPath(NSString* path) {
    if ([path hasPrefix:@"file:"]) {
        path = [path substringFromIndex:5].stringByRemovingPercentEncoding;
    }
    path = path.stringByResolvingSymlinksInPath;

    NSString *prefix = @"file";
    if ([UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:@"shareddocuments://"]] &&
      ![path hasPrefix:@"/var/mobile/Documents"]) {
        // Prefer opening in Files if containerized
        prefix = @"shareddocuments";
    } else if ([UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:@"filza://"]]) {
        // Open in Filza if installed
        prefix = @"filza";
    } else if ([UIApplication.sharedApplication canOpenURL:[NSURL URLWithString:@"santander://"]]) {
        // Open in Santander if installed
        prefix = @"santander";
    }

    return [NSString stringWithFormat:@"%@://%@", prefix, path];
}

void openURLGlobal(NSString *path) {
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_enter(group);

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([path hasPrefix:@"http"]) {
            openLink(UIWindow.mainWindow.rootViewController, [NSURL URLWithString:path]);
            dispatch_group_leave(group);
            return;
        }
        NSString *realPath = processPath(path);
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:realPath] options:@{} completionHandler:^(BOOL success) {
            if (success) {
                NSLog(@"Opened \"%@\"", realPath);
            } else {
                NSLog(@"Failed to open \"%@\"", realPath);
            }
            dispatch_group_leave(group);
        }];
    });

    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
}

/**
 * Hooked version of java.lang.UNIXProcess.forkAndExec()
 * which is used to handle the "open" command.
 */
jint
hooked_ProcessImpl_forkAndExec(JNIEnv *env, jobject process, jint mode, jbyteArray helperpath, jbyteArray prog, jbyteArray argBlock, jint argc, jbyteArray envBlock, jint envc, jbyteArray dir, jintArray std_fds, jboolean redirectErrorStream) {
    char *pProg = (char *)((*env)->GetByteArrayElements(env, prog, NULL));

    // Here we only handle the "open" command
    if (strcmp(basename(pProg), "open")) {
        (*env)->ReleaseByteArrayElements(env, prog, (jbyte *)pProg, 0);
        return orig_ProcessImpl_forkAndExec(env, process, mode, helperpath, prog, argBlock, argc, envBlock, envc, dir, std_fds, redirectErrorStream);
    }

    char *path = (char *)((*env)->GetByteArrayElements(env, argBlock, NULL));
    openURLGlobal(@(path));

    (*env)->ReleaseByteArrayElements(env, prog, (jbyte *)pProg, 0);
    (*env)->ReleaseByteArrayElements(env, argBlock, (jbyte *)path, 0);
    return 0;
}

/**
 * Hooked version of java.lang.ProcessHandleImpl.isAlive0()
 * which is used to ignore "Operation not permitted"
 */
jlong hooked_ProcessHandleImpl_isAlive0(JNIEnv *env, jclass clazz, jlong jpid) {
    jlong result = orig_ProcessHandleImpl_isAlive0(env, clazz, jpid);
    if ((*env)->ExceptionOccurred(env)) {
        (*env)->ExceptionClear(env);
    }
    return result;
}

// Part of awt_bridge
void CTCClipboard_nQuerySystemClipboard(JNIEnv *env, jclass clazz) {
    if(method_SystemClipboardDataReceived == NULL) {
        class_CTCClipboard = (*env)->NewGlobalRef(env, clazz);
        method_SystemClipboardDataReceived = (*env)->GetStaticMethodID(env, clazz, "systemClipboardDataReceived", "(Ljava/lang/String;Ljava/lang/String;)V");
    }
    // From Java_net_kdt_pojavlaunch_AWTInputBridge_nativeClipboardReceived
    // Note: we cannot use main_queue here as it will cause deadlock
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        JNIEnv *env;
        // Daemon attach: GCD worker threads live forever, so a non-daemon
        // attach here would keep the JVM from exiting after the game stops.
        (*runtimeJavaVMPtr)->AttachCurrentThreadAsDaemon(runtimeJavaVMPtr, &env, NULL);
        const char* mimeChars = "text/plain";
        (*env)->CallStaticVoidMethod(env, class_CTCClipboard, method_SystemClipboardDataReceived,
            UIKit_accessClipboard(env, CLIPBOARD_PASTE, NULL),
            (*env)->NewStringUTF(env, mimeChars));
        (*runtimeJavaVMPtr)->DetachCurrentThread(runtimeJavaVMPtr);
    });
}

void CTCClipboard_nPutClipboardData(JNIEnv* env, jclass clazz, jstring clipboardData, jstring clipboardDataMime) {
    // TODO: handle non-text data(?)
    UIKit_accessClipboard(env, CLIPBOARD_COPY, clipboardData);
}

void CTCDesktopPeer_openGlobal(JNIEnv *env, jclass clazz, jstring path) {
    const char* stringChars = (*env)->GetStringUTFChars(env, path, NULL);
    openURLGlobal(@(stringChars));
    (*env)->ReleaseStringUTFChars(env, path, stringChars);
}

void hackFix18LWJGL(void *addr) {
    addr = (void *)((uintptr_t)addr & ~PAGE_MASK);
    if(DeviceHasJITFlags(JIT_FLAG_FORCE_MIRRORED)) return;
    // This hack exists for one page inside liblwjgl.dylib whose PROT_EXEC
    // got lost on iOS 18 (COW text -> r--). GLFW callbacks, however, are
    // libffi closure trampolines (vm_allocate/vm_remap'd, not file-backed):
    // running the MAP_FIXED remap below on those replaces the page with a
    // plain anonymous RW mapping whose max-prot has no execute, and the
    // final mprotect(RX) fails -> the trampoline page stays non-executable
    // and the game SIGBUSes on the first event poll (NeoForge early display
    // window crash). Restrict the hack to liblwjgl.dylib pages only.
    Dl_info info;
    if (dladdr(addr, &info) == 0 || info.dli_fname == NULL) return;
    NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
    if (![dylibPath hasSuffix:@"liblwjgl.dylib"]) return;
    if(!mprotect(addr, PAGE_SIZE, PROT_READ | PROT_EXEC)) return;
    // FIXME: For some reason the one page in liblwjgl.dylib is mapped as r-x/rwx (COW), and recent builds on iOS 18 switches it to r--/rw- causing codesign failure. Here we hack it to map anon page to get r-x back
    char tempPage[PAGE_SIZE];
    memcpy(tempPage, addr, PAGE_SIZE);
    void *result = mmap(addr, PAGE_SIZE, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
    if (result == MAP_FAILED) {
        NSLog(@"hackFix18LWJGL: mmap failed: %s", strerror(errno));
        return;
    }
    memcpy(addr, tempPage, PAGE_SIZE);
    if (mprotect(addr, PAGE_SIZE, PROT_READ | PROT_EXEC) != 0) {
        NSLog(@"hackFix18LWJGL: mprotect(RX) restore failed: %s", strerror(errno));
    }
}

void registerOpenHandler(JNIEnv *env) {
    jclass cls;

    // Hook forkAndExec
    orig_ProcessImpl_forkAndExec = dlsym(RTLD_DEFAULT, "Java_java_lang_UNIXProcess_forkAndExec");
    if (!orig_ProcessImpl_forkAndExec) {
        orig_ProcessImpl_forkAndExec = dlsym(RTLD_DEFAULT, "Java_java_lang_ProcessImpl_forkAndExec");
        cls = (*env)->FindClass(env, "java/lang/ProcessImpl");
    } else {
        cls = (*env)->FindClass(env, "java/lang/UNIXProcess");
    }
    JNINativeMethod forkAndExecMethod[] = {
        {"forkAndExec", "(I[B[B[BI[BI[B[IZ)I", (void *)&hooked_ProcessImpl_forkAndExec}
    };
    (*env)->RegisterNatives(env, cls, forkAndExecMethod, 1);

    // (Java 17 only) Hook isAlive0
    cls = (*env)->FindClass(env, "java/lang/ProcessHandleImpl");
    if ((*env)->ExceptionOccurred(env)) {
        // Java 8
        (*env)->ExceptionClear(env);
    } else {
        orig_ProcessHandleImpl_isAlive0 = dlsym(RTLD_DEFAULT, "Java_java_lang_ProcessHandleImpl_isAlive0");
        JNINativeMethod isAlive0Method[] = {
            {"isAlive0", "(J)J", (void *)&hooked_ProcessHandleImpl_isAlive0}
        };
        (*env)->RegisterNatives(env, cls, isAlive0Method, 1);
    }

    // Register CTCClipboard natives
    cls = (*env)->FindClass(env, "net/java/openjdk/cacio/ctc/CTCClipboard");
    if ((*env)->ExceptionOccurred(env)) {
        // Java 17
        (*env)->ExceptionClear(env);
        cls = (*env)->FindClass(env, "com/github/caciocavallosilano/cacio/ctc/CTCClipboard");
    }
    JNINativeMethod clipboardMethods[] = {
        {"nQuerySystemClipboard", "()V", (void *)&CTCClipboard_nQuerySystemClipboard},
        {"nPutClipboardData", "(Ljava/lang/String;Ljava/lang/String;)V", (void *)&CTCClipboard_nPutClipboardData}
    };
    (*env)->RegisterNatives(env, cls, clipboardMethods, 2);

    // Register CTCDesktopPeer natives
    cls = (*env)->FindClass(env, "net/java/openjdk/cacio/ctc/CTCDesktopPeer");
    if ((*env)->ExceptionOccurred(env)) {
        // Java 17, not available
        //(*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
        return;
    }
    JNINativeMethod peerOpenMethods[] = {
        {"openFile", "(Ljava/lang/String;)V", (void *)&CTCDesktopPeer_openGlobal},
        {"openUri", "(Ljava/lang/String;)V", (void *)&CTCDesktopPeer_openGlobal}
    };
    (*env)->RegisterNatives(env, cls, peerOpenMethods, 2);
}

// JNI_OnLoad
void JNI_OnLoadGLFW() {
    jclass glfwClass = (*runtimeJNIEnvPtr)->FindClass(runtimeJNIEnvPtr, "org/lwjgl/glfw/GLFW");
    if (glfwClass == NULL) {
        if ((*runtimeJNIEnvPtr)->ExceptionCheck(runtimeJNIEnvPtr)) {
            (*runtimeJNIEnvPtr)->ExceptionClear(runtimeJNIEnvPtr);
        }
        return;
    }
    vmGlfwClass = (*runtimeJNIEnvPtr)->NewGlobalRef(runtimeJNIEnvPtr, glfwClass);
    method_internalWindowSizeChanged = (*runtimeJNIEnvPtr)->GetStaticMethodID(runtimeJNIEnvPtr, vmGlfwClass, "internalWindowSizeChanged", "(JII)V");
    if (method_internalWindowSizeChanged == NULL) {
        if ((*runtimeJNIEnvPtr)->ExceptionCheck(runtimeJNIEnvPtr)) {
            (*runtimeJNIEnvPtr)->ExceptionClear(runtimeJNIEnvPtr);
        }
    }
    jfieldID field_keyDownBuffer = (*runtimeJNIEnvPtr)->GetStaticFieldID(runtimeJNIEnvPtr, vmGlfwClass, "keyDownBuffer", "Ljava/nio/ByteBuffer;");
    if (field_keyDownBuffer == NULL) {
        if ((*runtimeJNIEnvPtr)->ExceptionCheck(runtimeJNIEnvPtr)) {
            (*runtimeJNIEnvPtr)->ExceptionClear(runtimeJNIEnvPtr);
        }
        return;
    }
    jobject keyDownBufferJ = (*runtimeJNIEnvPtr)->GetStaticObjectField(runtimeJNIEnvPtr, vmGlfwClass, field_keyDownBuffer);
    keyDownBuffer = (*runtimeJNIEnvPtr)->GetDirectBufferAddress(runtimeJNIEnvPtr, keyDownBufferJ);
}

jint JNI_OnLoad(JavaVM* vm, void* reserved) {
    runtimeJavaVMPtr = vm;

    JNIEnv *env;
    (*runtimeJavaVMPtr)->GetEnv(runtimeJavaVMPtr, (void **)&env, JNI_VERSION_1_4);
    registerOpenHandler(env);
    if (!getenv("POJAV_SKIP_JNI_GLFW")) {
        runtimeJNIEnvPtr = env;
        JNI_OnLoadGLFW();
    }
    // Best-effort early init; refs are re-resolved lazily on first touch event
    // (see touchcontroller_jni_bridge.c), so this may safely fail if the
    // launcher classes are not loaded yet.
    touchcontroller_jni_init(vm);

    return JNI_VERSION_1_4;
}

// Should be?
void JNI_OnUnload(JavaVM* vm, void* reserved) {
    runtimeJNIEnvPtr = NULL;
}

#define ADD_CALLBACK_WWIN(NAME) \
JNIEXPORT jlong JNICALL Java_org_lwjgl_glfw_GLFW_nglfwSet##NAME##Callback(JNIEnv * env, jclass cls, jlong window, jlong callbackptr) { \
    void** oldCallback = (void**) &GLFW_invoke_##NAME; \
    GLFW_invoke_##NAME = (GLFW_invoke_##NAME##_func*) (uintptr_t) callbackptr; \
    if (showingWindow == 0 && window != 0) { \
        showingWindow = (long) window; \
    } \
    return (jlong) (uintptr_t) *oldCallback; \
}

ADD_CALLBACK_WWIN(Char)
ADD_CALLBACK_WWIN(CharMods)
ADD_CALLBACK_WWIN(CursorEnter)
ADD_CALLBACK_WWIN(CursorPos)
ADD_CALLBACK_WWIN(FramebufferSize)
ADD_CALLBACK_WWIN(Key)
ADD_CALLBACK_WWIN(MouseButton)
ADD_CALLBACK_WWIN(Scroll)
ADD_CALLBACK_WWIN(WindowFocus)
ADD_CALLBACK_WWIN(WindowIconify)
ADD_CALLBACK_WWIN(WindowPos)
ADD_CALLBACK_WWIN(WindowSize)

#undef ADD_CALLBACK_WWIN

// LWJGL GLFW callbacks are libffi/JNA closure trampolines living in anonymous
// exec regions. On iOS 18 those regions are vm_allocate'd with a max-prot that
// has no execute and the mprotect(RX) that should add execute silently fails
// (see hackFix18LWJGL), so the trampoline page stays non-executable and calling
// it SIGBUSes with BUS_ADRALN. Before invoking a closure, probe the vmmap
// protection of its page and, when it is not executable, repair it by raising
// max protection to include execute (vm_protect set_maximum=TRUE, allowed under
// a debugger/jailbroken kernel). Only if the repair fails do we skip the call;
// the pure-JNI internalWindowSizeChanged path still delivers the window size.
static bool closure_is_executable(void *func) {
    if (func == NULL) return false;
    mach_vm_address_t addr = (mach_vm_address_t)func;
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &infoCount, &objectName);
    if (kr != KERN_SUCCESS) return true; // unknown -> allow (default behavior)
    if (info.protection & VM_PROT_EXECUTE) return true;

    mach_vm_address_t page = (mach_vm_address_t)func & ~(mach_vm_address_t)(PAGE_SIZE - 1);
    kr = vm_protect(mach_task_self(), page, PAGE_SIZE, TRUE, VM_PROT_READ | VM_PROT_EXECUTE);
    if (kr == KERN_SUCCESS) {
        kr = vm_protect(mach_task_self(), page, PAGE_SIZE, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
        if (kr == KERN_SUCCESS) {
            NSLog(@"[input_bridge] repaired non-exec closure page %p (was prot=0x%x)", func, info.protection);
            return true;
        }
    }
    NSLog(@"[input_bridge] cannot repair non-exec closure page %p (prot=0x%x kr=0x%x)", func, info.protection, kr);
    return false;
}

#define GUARDED_INVOKE(NAME, WRAP_ARGS, CALL_ARGS) \
static void safeInvoke##NAME WRAP_ARGS { \
    if (!GLFW_invoke_##NAME) return; \
    if (!closure_is_executable((void *)GLFW_invoke_##NAME)) { \
        static BOOL logged##NAME = NO; \
        if (!logged##NAME) { \
            logged##NAME = YES; \
            NSLog(@"[input_bridge] skip non-exec closure " #NAME " (%p)", GLFW_invoke_##NAME); \
        } \
        return; \
    } \
    GLFW_invoke_##NAME CALL_ARGS; \
}

GUARDED_INVOKE(Char, (void *window, unsigned int codepoint), (window, codepoint))
GUARDED_INVOKE(CharMods, (void *window, unsigned int codepoint, int mods), (window, codepoint, mods))
GUARDED_INVOKE(CursorEnter, (void *window, int entered), (window, entered))
GUARDED_INVOKE(CursorPos, (void *window, double x, double y), (window, x, y))
GUARDED_INVOKE(FramebufferSize, (void *window, int w, int h), (window, w, h))
GUARDED_INVOKE(Key, (void *window, int key, int scancode, int action, int mods), (window, key, scancode, action, mods))
GUARDED_INVOKE(MouseButton, (void *window, int button, int action, int mods), (window, button, action, mods))
GUARDED_INVOKE(Scroll, (void *window, double xoff, double yoff), (window, xoff, yoff))
GUARDED_INVOKE(WindowFocus, (void *window, int focused), (window, focused))
GUARDED_INVOKE(WindowIconify, (void *window, int iconified), (window, iconified))
GUARDED_INVOKE(WindowPos, (void *window, int x, int y), (window, x, y))
GUARDED_INVOKE(WindowSize, (void *window, int w, int h), (window, w, h))

#undef GUARDED_INVOKE

void handleFramebufferSizeJava(void* window, int w, int h) {
    safeInvokeCursorEnter(window, 1);
    safeInvokeWindowPos(window, 0, 0);
    if (vmGlfwClass != NULL && method_internalWindowSizeChanged != NULL) {
        (*runtimeJNIEnvPtr)->CallStaticVoidMethod(runtimeJNIEnvPtr, vmGlfwClass, method_internalWindowSizeChanged, (long)window, w, h);
    }
}

/* cursorX/cursorY are physical device pixels only in grabbed (relative
 * mouse) mode, where SurfaceViewController.sendTouchPoint feeds the raw
 * screenScale deltas. In free-cursor mode sendTouchPoint already scales by
 * resolutionScale, so those values are already in the game's framebuffer
 * space (windowWidth x windowHeight) and must pass through untouched.
 * Converting unconditionally squared the resolution factor after a
 * video.resolution change and moved every menu cursor short of its target. */
static void aasdl_cursorToGame(CGFloat *x, CGFloat *y) {
    if (isGrabbing && physicalWidth > 0 && physicalHeight > 0 && windowWidth > 0 && windowHeight > 0) {
        *x = *x * (CGFloat)windowWidth / (CGFloat)physicalWidth;
        *y = *y * (CGFloat)windowHeight / (CGFloat)physicalHeight;
    }
}

static void aasdl_cursorFromGame(CGFloat *x, CGFloat *y) {
    if (isGrabbing && physicalWidth > 0 && physicalHeight > 0 && windowWidth > 0 && windowHeight > 0) {
        *x = *x * (CGFloat)physicalWidth / (CGFloat)windowWidth;
        *y = *y * (CGFloat)physicalHeight / (CGFloat)windowHeight;
    }
}

void pojavPumpEvents(void* window) {
    static BOOL setInputReady = NO;
    if (window && showingWindow == 0) {
        showingWindow = (long) window;
    }
    if(!setInputReady) {
        setInputReady = YES;
        CallbackBridge_nativeSetInputReady(YES);
    }
    //__android_log_print(ANDROID_LOG_INFO, "input_bridge_v3", "pojavPumpevents %d", eventCounter);
    size_t counter = atomic_load_explicit(&eventCounter, memory_order_acquire);
    if((cLastX != cursorX || cLastY != cursorY) && GLFW_invoke_CursorPos) {
        cLastX = cursorX;
        cLastY = cursorY;
        if (isUseStackQueueCall) {
            CGFloat gx = cursorX, gy = cursorY;
            aasdl_cursorToGame(&gx, &gy);
            safeInvokeCursorPos(window, gx, gy);
        }
    }
    for(size_t i = 0; i < counter; i++) {
        GLFWInputEvent event = events[i];
        switch(event.type) {
            case EVENT_TYPE_CHAR:
                safeInvokeChar(window, event.i1);
                break;
            case EVENT_TYPE_CHAR_MODS:
                if(GLFW_invoke_CharMods) {
                    safeInvokeCharMods(window, event.i1, event.i2);
                } else if (GLFW_invoke_Char) {
                    safeInvokeChar(window, event.i1);
                }
                break;
            case EVENT_TYPE_KEY:
                safeInvokeKey(window, event.i1, event.i2, event.i3, event.i4);
                break;
            case EVENT_TYPE_MOUSE_BUTTON:
                safeInvokeMouseButton(window, event.i1, event.i2, event.i3);
                break;
            case EVENT_TYPE_SCROLL:
                safeInvokeScroll(window, event.f1, event.f2);
                break;
            case EVENT_TYPE_FRAMEBUFFER_SIZE:
                handleFramebufferSizeJava(window, event.i1, event.i2);
                safeInvokeFramebufferSize(window, event.i1, event.i2);
                break;
            case EVENT_TYPE_WINDOW_SIZE:
                handleFramebufferSizeJava(window, event.i1, event.i2);
                safeInvokeWindowSize(window, event.i1, event.i2);
                break;
        }
    }
    atomic_store_explicit(&eventCounter, counter, memory_order_release);
}
void pojavRewindEvents() {
    atomic_store_explicit(&eventCounter, 0, memory_order_release);
}

JNIEXPORT void JNICALL
Java_org_lwjgl_glfw_GLFW_nglfwGetCursorPos(JNIEnv *env, jclass clazz, jlong window, jobject xpos,
                                          jobject ypos) {
    CGFloat gx = cursorX, gy = cursorY;
    aasdl_cursorToGame(&gx, &gy);
    *(double*)(*env)->GetDirectBufferAddress(env, xpos) = gx;
    *(double*)(*env)->GetDirectBufferAddress(env, ypos) = gy;
}

JNIEXPORT void JNICALL
Java_org_lwjgl_glfw_GLFW_nglfwGetCursorPosA(JNIEnv *env, jclass clazz, jlong window,
                                            jdoubleArray xpos, jdoubleArray ypos) {
    CGFloat gx = cursorX, gy = cursorY;
    aasdl_cursorToGame(&gx, &gy);
    (*env)->SetDoubleArrayRegion(env, xpos, 0,1, &gx);
    (*env)->SetDoubleArrayRegion(env, ypos, 0,1, &gy);
}

JNIEXPORT void JNICALL
Java_org_lwjgl_glfw_GLFW_glfwSetCursorPos(JNIEnv *env, jclass clazz, jlong window, jdouble xpos,
                                          jdouble ypos) {
    /* The game hands back framebuffer-space coordinates; store them as
     * physical pixels so grab-mode deltas and the flush comparison keep
     * working in one space. */
    CGFloat px = (CGFloat) xpos, py = (CGFloat) ypos;
    aasdl_cursorFromGame(&px, &py);
    cLastX = cursorX = px;
    cLastY = cursorY = py;
}

// Cursor type switching: called from Java when glfwSetCursor or glfwCreateStandardCursor is invoked.
// shape is the GLFW cursor shape constant (e.g. GLFW_ARROW_CURSOR = 0x36001).
JNIEXPORT void JNICALL
Java_org_lwjgl_glfw_GLFW_nativeSetCursorType(JNIEnv *env, jclass clazz, jint shape) {
    currentCursorShape = shape;
    int capturedShape = shape;
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"CursorTypeManager");
        if (cls) {
            // Use performSelector for class method with two int/BOOL args
            // objc_msgSend for class methods: ((id(*)(id, SEL, int, BOOL))objc_msgSend)(cls, sel, shape, NO)
            SEL sel = NSSelectorFromString(@"handleCursorShapeChange:isSDL3:");
            ((void(*)(id, SEL, int, BOOL))objc_msgSend)(cls, sel, capturedShape, NO);
        }
    });
}

// SDL3 cursor type switching: called from native SDL3 hook when SDL_SetCursor is invoked.
// sdlShape is the SDL3 system cursor constant (e.g. SDL_SYSTEM_CURSOR_DEFAULT = 0).
void nativeSetCursorTypeFromSDL3(int sdlShape) {
    currentCursorShape = sdlShape;
    int capturedShape = sdlShape;
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"CursorTypeManager");
        if (cls) {
            SEL sel = NSSelectorFromString(@"handleCursorShapeChange:isSDL3:");
            ((void(*)(id, SEL, int, BOOL))objc_msgSend)(cls, sel, capturedShape, YES);
        }
    });
}

void sendData(short type, int i1, int i2, short i3, short i4) {
    size_t counter = atomic_load_explicit(&eventCounter, memory_order_acquire);
    if (counter < 7999) {
        GLFWInputEvent *event = &events[counter++];
        event->type = type;
        event->i1 = i1;
        event->i2 = i2;
        event->i3 = i3;
        event->i4 = i4;
    }
    atomic_store_explicit(&eventCounter, counter, memory_order_release);
}

void sendDataFloat(short type, float i1, float i2, short i3, short i4) {
    size_t counter = atomic_load_explicit(&eventCounter, memory_order_acquire);
    if (counter < 7999) {
        GLFWInputEvent *event = &events[counter++];
        event->type = type;
        event->f1 = i1;
        event->f2 = i2;
        event->i3 = i3;
        event->i4 = i4;
    }
    atomic_store_explicit(&eventCounter, counter, memory_order_release);
}

void closeGLFWWindow() {
    NSLog(@"Closing GLFW window");

    /*
    jclass glfwClazz = (*runtimeJNIEnvPtr)->FindClass(runtimeJNIEnvPtr, "org/lwjgl/glfw/GLFW");
    assert(glfwClazz != NULL);
    jmethodID glfwMethod = (*runtimeJNIEnvPtr)->GetStaticMethodID(runtimeJNIEnvPtr, glfwMethod, "glfwSetWindowShouldClose", "(JZ)V");
    assert(glfwMethod != NULL);
    
    (*runtimeJNIEnvPtr)->CallStaticVoidMethod(
        runtimeJNIEnvPtr,
        glfwClazz, glfwMethod,
        (jlong) showingWindow, JNI_TRUE
    );
    */
    exit(-1);
}

const int hotbarKeys[9] = {
    GLFW_KEY_1, GLFW_KEY_2, GLFW_KEY_3,
    GLFW_KEY_4, GLFW_KEY_5, GLFW_KEY_6,
    GLFW_KEY_7, GLFW_KEY_8, GLFW_KEY_9
};
int guiScale = 1;

/* Defined below with the options reader; used by the JNI grab-time refresh. */
static int aasdl_calculateGuiScale(void);

/* The SDL window size in points (the game is full screen, so this is also
 * the size of the view the game is rendered into). Declared here because the
 * GUI helpers below need it. */
static int aasdl_winW = 0;
static int aasdl_winH = 0;

/* The size of the GUI space the game lays its HUD out in.
 *
 * MC 26.3's Window.setGuiScale: guiScaled = ceil(framebufferWidth /
 * guiScale). The FidelityFX agent reports the game's own values, so the
 * FidelityFX features never change the HUD's size and this formula stays
 * correct in every mode. */
static int aasdl_guiWidth(int framebufferWidth) {
    return (int)ceilf((CGFloat)framebufferWidth / (CGFloat)guiScale);
}

/* Hit test for the vanilla hotbar.
 *
 * x/y are the touch position in view points - the coordinate space the
 * touch gestures report (the game surface's bounds).
 *
 * The game lays the hotbar out in GUI units: 182x22 units at
 * (guiWidth / 2 - 91, guiHeight - 22) with nine 20 unit slots and a 1 unit
 * border (Gui.extractItemHotbar). One GUI unit is guiScale framebuffer
 * pixels and the framebuffer (windowWidth pixels) is stretched over the game
 * surface (aasdl_winW points), so a touch in points converts to GUI units
 * with
 *
 *     gui = points * framebuffer / (guiScale * surfacePoints)
 *
 * The old code mixed the two spaces: the bar was computed in points while
 * the callers passed device pixels (points * screenScale), so the hit test
 * matched a bar that was three times too small and shifted to the left.
 * Every hotbar tap therefore missed the bar, the touch fell through to the
 * look/primary gesture and the camera rotated instead of the slot changing.
 */
int callback_SurfaceViewController_touchHotbar(CGFloat x, CGFloat y) {
    /* Throttled diagnostics: a hotbar touch that misses is the failure this
     * hit test exists for, and without the inputs there is no way to tell a
     * wrong guiScale from a wrong window size. One line per second at most,
     * and only on misses, so normal play stays quiet. */
    static double lastMissLog = 0;

    /* The framebuffer the game renders (and lays its HUD out) into. */
    int framebufferWidth = windowWidth > 0 ? windowWidth : (int)lroundf(physicalWidth * resolutionScale);
    int framebufferHeight = windowHeight > 0 ? windowHeight : (int)lroundf(physicalHeight * resolutionScale);

    int slot = -1;
    int guiWidth = 0, guiHeight = 0, barX = 0, barY = 0;
    CGFloat guiX = 0, guiY = 0;
    const char *why = NULL;

    if (isGrabbing == JNI_FALSE) {
        why = "not-grabbing";
    } else if (guiScale <= 0) {
        why = "no-gui-scale";
    } else if (aasdl_winW <= 0 || aasdl_winH <= 0) {
        why = "no-window-size";
    } else if (framebufferWidth <= 0 || framebufferHeight <= 0) {
        why = "no-framebuffer";
    } else {
        /* Match MC 26.3's Window.setGuiScale: guiScaled = ceil(fb / scale).
         * Integer division truncates and shifts the whole bar left by up to
         * 1 gui pixel (5 fb px at scale 5) when fb/scale is fractional,
         * e.g. 2208/5 = 441.6. */
        guiWidth = aasdl_guiWidth(framebufferWidth);
        guiHeight = aasdl_guiWidth(framebufferHeight);

        /* Touch position -> GUI units. */
        guiX = x * ((CGFloat)framebufferWidth / ((CGFloat)guiScale * (CGFloat)aasdl_winW));
        guiY = y * ((CGFloat)framebufferHeight / ((CGFloat)guiScale * (CGFloat)aasdl_winH));

        /* Vanilla's integer GUI coordinates: the hotbar starts at
         * guiWidth / 2 - 91 and sits on the bottom edge. */
        barX = guiWidth / 2 - 91;
        barY = guiHeight - 22;
        if (guiY < barY) {
            why = "above";
        } else if (guiX < barX || guiX >= barX + 182) {
            why = "x-outside";
        } else {
            /* The vanilla hotbar is 182x22 logical pixels with nine 20px
             * slots and a 1px border. Mapping 182/9 shifts the right-hand
             * slots; use the real 20px pitch and clamp the border pixels. */
            int index = (int)floorf((guiX - barX - 1) / 20.0f);
            if (index < 0) index = 0;
            if (index > 8) index = 8;
            slot = hotbarKeys[index];
        }
    }

    if (why) {
        double now = CACurrentMediaTime();
        if (now - lastMissLog >= 1.0) {
            lastMissLog = now;
            NSLog(@"[Hotbar] miss(%s) x=%.1f y=%.1f win=%dx%d fb=%dx%d guiScale=%d gui=(%.1f,%.1f) bar=(%d,%d)+182x22 grabbing=%d",
                  why, x, y, aasdl_winW, aasdl_winH, framebufferWidth, framebufferHeight,
                  guiScale, guiX, guiY, barX, barY, isGrabbing);
        }
    }
    return slot;
}

JNIEXPORT void JNICALL Java_net_kdt_pojavlaunch_uikit_UIKit_updateMCGuiScale(JNIEnv* env, jclass clazz, jint scale) {
    /* The Java caller derives this from the launch-time glfw.windowSize
     * property and does not apply the forceUnicodeFont bump, so its value is
     * stale after a resolution change and wrong with the unicode font. The
     * native side has the live framebuffer size and reads options.txt, so
     * recompute there (on the main thread, where the hit test reads it). */
    (void) scale;
    dispatch_async(dispatch_get_main_queue(), ^{
        guiScale = aasdl_calculateGuiScale();
    });
}

JNIEXPORT jstring JNICALL Java_org_lwjgl_glfw_CallbackBridge_nativeClipboard(JNIEnv* env, jclass clazz, jint action, jstring copySrc) {
    NSDebugLog(@"Debug: Clipboard access is going on\n");
    return UIKit_accessClipboard(env, action, copySrc);
}

JNIEXPORT void JNICALL Java_org_lwjgl_glfw_CallbackBridge_nativeSetGrabbing(JNIEnv* env, jclass clazz, jboolean grabbing, jfloat xset, jfloat yset) {
    isGrabbing = grabbing;

    dispatch_async(dispatch_get_main_queue(), ^{
        SurfaceViewController *vc = ((SurfaceViewController *)UIWindow.mainWindow.rootViewController);
        [vc updateGrabState];
    });
}

JNIEXPORT jboolean JNICALL Java_org_lwjgl_glfw_CallbackBridge_nativeIsGrabbing(JNIEnv* env, jclass clazz) {
    return isGrabbing;
}

void CallbackBridge_nativeSetInputReady(BOOL inputReady) {
    isInputReady = inputReady;
    if (inputReady) {
        if (GLFW_invoke_FramebufferSize) {
            hackFix18LWJGL(GLFW_invoke_FramebufferSize);
            safeInvokeFramebufferSize((void*) showingWindow, windowWidth, windowHeight);
        }
        if (GLFW_invoke_WindowSize) {
            safeInvokeWindowSize((void*) showingWindow, windowWidth, windowHeight);
        }
    }
}

#pragma mark - SDL3 event injection (Minecraft 26.x / RenderPearl backend)

/*
 * Minecraft 26.x replaced GLFW with SDL3 windowing (RenderPearl) and polls SDL
 * events directly. The launcher's UIKit layers intercept all touches, so input
 * never reaches SDL. These helpers push synthetic events via SDL_PushEvent,
 * mirroring the event layout of the vendored SDL3 fork
 * (amethyst-prebuilt-libraries/SDL/SDL3, include/SDL3/SDL_events.h).
 * SDL_Event is a 128-byte union; a zero timestamp is auto-filled by
 * SDL_PushEvent. Activation is implicit: when a GLFW game runs it registers
 * GLFW callbacks (GLFW_invoke_* non-NULL) and this path stays dormant.
 */

typedef struct {
    uint32_t type;       /* SDL_EVENT_MOUSE_MOTION = 0x400 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint32_t state;      /* SDL_MouseButtonFlags */
    float x, y, xrel, yrel;
} AASDL_MouseMotionEvent;

typedef struct {
    uint32_t type;       /* SDL_EVENT_MOUSE_BUTTON_DOWN = 0x401, _UP = 0x402 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint8_t button;      /* SDL buttons are 1-based: 1=left, 2=middle, 3=right */
    uint8_t down;
    uint8_t clicks;
    uint8_t padding;
    float x, y;
} AASDL_MouseButtonEvent;

typedef struct {
    uint32_t type;       /* SDL_EVENT_MOUSE_WHEEL = 0x403 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    float x, y;
    int32_t direction;   /* 1 = SDL_MOUSEWHEEL_NORMAL */
    float mouse_x, mouse_y;
    int32_t integer_x, integer_y;
} AASDL_MouseWheelEvent;

typedef struct {
    uint32_t type;       /* SDL_EVENT_KEY_DOWN = 0x300, _UP = 0x301 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint32_t scancode;
    uint32_t key;
    uint32_t mod;        /* SDL_Keymod of the vendored fork */
    uint16_t raw;
    uint8_t down, repeat;
} AASDL_KeyboardEvent;

typedef struct {
    uint32_t type;       /* SDL_EVENT_TEXT_INPUT = 0x302 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    const char *text;    /* UTF-8 */
} AASDL_TextInputEvent;

/* SDL3 window event (SDL_events.h: struct SDL_WindowEvent). data1/data2 are
 * pushed as the framebuffer size - the space Minecraft's Window.getScreenWidth
 * lives in (see aasdl_coords), mirroring how nativeSendScreenSize passes the
 * framebuffer size to both GLFW callbacks. */
typedef struct {
    uint32_t type;       /* SDL_EVENT_WINDOW_RESIZED = 0x206,
                          * SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED = 0x207 */
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    int32_t data1;
    int32_t data2;
} AASDL_WindowEvent;

/* SDL3 touch finger events. TouchController 0.3.1-alpha13+ drives its iOS
 * input through SdlPlatform, which only consumes SDL_EVENT_FINGER_* events;
 * the launcher's UIKit layers intercept all touches, so we mirror them here
 * like the mouse/keyboard events above. Layout matches the vendored SDL3 fork
 * (include/SDL3/SDL_events.h: struct SDL_TouchFingerEvent). */
#define SDL_EVENT_FINGER_DOWN 0x700
#define SDL_EVENT_FINGER_UP 0x701
#define SDL_EVENT_FINGER_MOTION 0x702
#define SDL_EVENT_FINGER_CANCELED 0x703

typedef struct {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint64_t touchID;    /* SDL_TouchID */
    uint64_t fingerID;   /* SDL_FingerID */
    float x, y;          /* normalized 0..1 */
    float dx, dy;
    float pressure;      /* normalized 0..1 */
    uint32_t windowID;
} AASDL_TouchFingerEvent;  /* 56 bytes, fits the 128-byte SDL_Event union */

typedef union {
    uint8_t raw[128];    /* matches sizeof(SDL_Event) */
} AASDL_Event;

static int (*aasdl_PushEvent)(void *event);
static uint32_t aasdl_buttons;

/* Written only by the patched SDL3 UIKit backend (AASDL_NoteWindow), which runs
 * on the main thread; read by the input paths (also main thread / controller
 * thread tolerates torn reads). Avoids SDL_GetWindows()/SDL_GetWindowSize()
 * which walk the window list without locking and crash when the game thread
 * mutates it concurrently. */
static uint32_t aasdl_winID;

/* Options that decide the game's GUI scale. The launcher has to reproduce
 * Window.calculateScale() exactly: the hotbar hit test lays the bar out in
 * the same GUI units the game uses, so one step of difference shifts it by
 * half a screen. */
typedef struct {
    int requested;      /* guiScale option (0 = automatic) */
    BOOL forceUnicode;  /* forceUnicodeFont option (bumps odd scales) */
    BOOL valid;         /* options.txt was readable */
} AASDLOptionsGui;

static AASDLOptionsGui aasdl_readOptionsGui(void) {
    AASDLOptionsGui result = { 0, NO, NO };
    const char *gameDir = getenv("POJAV_GAME_DIR_PROFILE");
    if (!gameDir || !*gameDir) gameDir = getenv("POJAV_GAME_DIR");
    if (!gameDir || !*gameDir) return result;
    NSString *path = [@(gameDir) stringByAppendingPathComponent:@"options.txt"];
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!contents) return result;
    result.valid = YES;
    for (NSString *line in [contents componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line hasPrefix:@"guiScale:"]) {
            result.requested = [line substringFromIndex:9].intValue;
        } else if ([line hasPrefix:@"forceUnicodeFont:"]) {
            result.forceUnicode = [line substringFromIndex:17].boolValue;
        }
    }
    return result;
}

static int aasdl_guiScaleForOptions(AASDLOptionsGui options) {
    /* windowWidth/Height are the game framebuffer dimensions. aasdl_winW/H
     * are SDL window points (736x414 on an iPhone 8 Plus) and produce a bogus
     * scale of 1; use the physical surface size while the game is still
     * starting, and never overwrite a valid scale with 1. */
    int w = windowWidth > 0 ? windowWidth : (int)lroundf(physicalWidth * resolutionScale);
    int h = windowHeight > 0 ? windowHeight : (int)lroundf(physicalHeight * resolutionScale);
    if (w <= 0 || h <= 0) return guiScale > 0 ? guiScale : 1;
    int scale = 1;
    while (scale != options.requested && scale < w && scale < h &&
           w / (scale + 1) >= 320 && h / (scale + 1) >= 240) {
        scale++;
    }
    /* Vanilla Window.calculateScale(): an odd scale with the unicode font
     * forced is bumped to the next even one, and the option caps at 12. */
    if (options.forceUnicode && (scale % 2) != 0) scale++;
    if (scale < 1) scale = 1;
    if (scale > 12) scale = 12;
    return scale;
}

static int aasdl_calculateGuiScale(void) {
    return aasdl_guiScaleForOptions(aasdl_readOptionsGui());
}

// SDL3 cursor hook: track cursor shape from SDL_CreateSystemCursor
typedef void* (*SDL_CreateSystemCursor_func)(int);
typedef void* (*SDL_SetCursor_func)(void*);
typedef void (*SDL_DestroyCursor_func)(void*);

static SDL_CreateSystemCursor_func real_SDL_CreateSystemCursor;
static SDL_SetCursor_func real_SDL_SetCursor;
static SDL_DestroyCursor_func real_SDL_DestroyCursor;

// Map cursor pointer to SDL3 shape constant (simple cache for system cursors)
#define SDL_CURSOR_MAP_SIZE 64
static void* sdlCursorPtrs[SDL_CURSOR_MAP_SIZE];
static int sdlCursorShapes[SDL_CURSOR_MAP_SIZE];
static int sdlCursorCount = 0;

static void trackCursor(void* cursor, int shape) {
    if (!cursor) return;
    for (int i = 0; i < sdlCursorCount; i++) {
        if (sdlCursorPtrs[i] == cursor) {
            sdlCursorShapes[i] = shape;
            return;
        }
    }
    if (sdlCursorCount < SDL_CURSOR_MAP_SIZE) {
        sdlCursorPtrs[sdlCursorCount] = cursor;
        sdlCursorShapes[sdlCursorCount] = shape;
        sdlCursorCount++;
    }
}

static int lookupCursorShape(void* cursor) {
    if (!cursor) return -1;
    for (int i = 0; i < sdlCursorCount; i++) {
        if (sdlCursorPtrs[i] == cursor) {
            return sdlCursorShapes[i];
        }
    }
    return -1;
}

static void* hooked_SDL_CreateSystemCursor(int id) {
    void* cursor = real_SDL_CreateSystemCursor(id);
    trackCursor(cursor, id);
    return cursor;
}

static void* hooked_SDL_SetCursor(void* cursor) {
    int shape = lookupCursorShape(cursor);
    if (shape >= 0) {
        nativeSetCursorTypeFromSDL3(shape);
    }
    return real_SDL_SetCursor(cursor);
}

static BOOL aasdl_available(void) {
    if (!aasdl_PushEvent) {
        aasdl_PushEvent = (int (*)(void *)) dlsym(RTLD_DEFAULT, "SDL_PushEvent");
        if (!aasdl_PushEvent) {
            static int logged;
            if (!logged) {
                logged = 1;
                NSLog(@"[SDLInject] SDL_PushEvent not found yet, will retry");
            }
            return NO;
        }
        NSLog(@"[SDLInject] SDL event injection ready");
    }
    return YES;
}

/* Minecraft 26.x (SDL3 windowing / RenderPearl) refuses SDL_Init(SDL_INIT_VIDEO)
 * until SDL_SetMainReady() has been called. The launcher used to do this
 * through org.lwjgl.sdl.SDLMain, but that initialized LWJGL in the launcher's
 * classloader and preloaded liblwjgl.dylib — which then makes Fabric/Knot
 * (separate classloader with Mojang's LWJGL) fail with "Native Library
 * liblwjgl.dylib already loaded in another classloader". Set the flag
 * directly on the native SDL3 instead, so whichever classloader the game
 * uses finds it already set. */
void aasdl_setMainReady(NSString *nativesDir) {
    static BOOL done;
    if (done) return;
    done = YES;
    /* nativesDir should be the bare dir name (e.g. "lwjgl41_natives") matching
     * org.lwjgl.librarypath: dlopen'ing a *different* copy registers a second
     * SDL instance under its own install name, and SDL_SetMainReady on one
     * instance is invisible to the other. Fall back to the other dirs in case
     * the version resolution disagrees with the installed bundle layout. */
    NSArray<NSString *> *candidates = @[ @"lwjgl41_natives", @"lwjgl36_natives", @"lwjgl33_natives" ];
    if (nativesDir.length > 0 && [candidates indexOfObject:nativesDir] == NSNotFound) {
        candidates = [candidates arrayByAddingObject:nativesDir];
    }
    NSString *sdlPath = nil;
    for (NSString *candidate in candidates) {
        NSString *sdlDir = [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"libs"] stringByAppendingPathComponent:candidate];
        NSString *probe = [sdlDir stringByAppendingPathComponent:@"libSDL3.dylib"];
        if ([NSFileManager.defaultManager fileExistsAtPath:probe]) {
            sdlPath = probe;
            break;
        }
    }
    if (!sdlPath) {
        NSLog(@"[SDLInject] libSDL3.dylib not found in any natives dir, skipping SDL_SetMainReady");
        return;
    }
    NSLog(@"[SDLInject] using libSDL3.dylib from %@", sdlPath.stringByDeletingLastPathComponent);
    void *handle = dlopen(sdlPath.UTF8String, RTLD_LAZY | RTLD_GLOBAL);
    if (!handle) {
        NSLog(@"[SDLInject] dlopen libSDL3.dylib failed: %s", dlerror());
        return;
    }
    void (*setMainReady)(void) = (void (*)(void)) dlsym(handle, "SDL_SetMainReady");
    if (setMainReady) {
        setMainReady();
        NSLog(@"[SDLInject] SDL_SetMainReady called from C");
    } else {
        NSLog(@"[SDLInject] SDL_SetMainReady not found in libSDL3.dylib");
    }

    // Hook SDL3 cursor functions for cursor type switching
    real_SDL_CreateSystemCursor = (SDL_CreateSystemCursor_func) dlsym(handle, "SDL_CreateSystemCursor");
    real_SDL_SetCursor = (SDL_SetCursor_func) dlsym(handle, "SDL_SetCursor");
    real_SDL_DestroyCursor = (SDL_DestroyCursor_func) dlsym(handle, "SDL_DestroyCursor");
    if (real_SDL_CreateSystemCursor && real_SDL_SetCursor) {
        NSLog(@"[SDLInject] SDL3 cursor hooks installed");
    } else {
        NSLog(@"[SDLInject] SDL3 cursor hook functions not found, cursor type switching disabled");
    }
}

static uint32_t aasdl_windowID(void) {
    return aasdl_winID;
}

/* Shared dlsym'd SDL3 accessors for the diag logger and the pixel-density
 * fallback. All resolved lazily and cached; every entry is NULL-safe. */
typedef void *(*SDL_GetWindowFromID_func)(uint32_t);
typedef float (*SDL_GetWindowPixelDensity_func)(void *);
typedef uint32_t (*SDL_GetMouseState_func)(float *, float *);
typedef void (*SDL_GetWindowSize_func)(void *, int *, int *);

static SDL_GetWindowFromID_func aasdl_getWindowFromID;
static SDL_GetWindowPixelDensity_func aasdl_getWindowPixelDensity;
static SDL_GetMouseState_func aasdl_getMouseState;
static SDL_GetWindowSize_func aasdl_getWindowSize;
static bool aasdl_sdlSymbolsLookedUp;

static void aasdl_lookupSdlSymbols(void) {
    if (aasdl_sdlSymbolsLookedUp) return;
    aasdl_sdlSymbolsLookedUp = true;
    aasdl_getWindowFromID = (SDL_GetWindowFromID_func)dlsym(RTLD_DEFAULT, "SDL_GetWindowFromID");
    aasdl_getWindowPixelDensity = (SDL_GetWindowPixelDensity_func)dlsym(RTLD_DEFAULT, "SDL_GetWindowPixelDensity");
    aasdl_getMouseState = (SDL_GetMouseState_func)dlsym(RTLD_DEFAULT, "SDL_GetMouseState");
    aasdl_getWindowSize = (SDL_GetWindowSize_func)dlsym(RTLD_DEFAULT, "SDL_GetWindowSize");
}

/* The game's live SDL_Window*, or NULL. */
static void *aasdl_sdlWindow(void) {
    aasdl_lookupSdlSymbols();
    void *win = NULL;
    if (aasdl_getWindowFromID && aasdl_winID) {
        win = aasdl_getWindowFromID(aasdl_winID);
    }
    return win;
}

/* SDL window pixel density (framebuffer pixels / window points, e.g. 3.0 on
 * a 3x device). Used only as a fallback while windowWidth/Height are not yet
 * reported by the game. */
static float aasdl_windowPixelScale(void) {
    aasdl_lookupSdlSymbols();
    void *win = aasdl_sdlWindow();
    if (win && aasdl_getWindowPixelDensity) {
        float density = aasdl_getWindowPixelDensity(win);
        if (density > 0.0f) return density;
    }
    return 1.0f;
}

static void aasdl_log_input_state(const char *tag, uint32_t eventWindowID) {
    typedef void *(*SDL_GetMouseFocus_func)(void);
    typedef void *(*SDL_GetKeyboardFocus_func)(void);
    typedef bool (*SDL_GetRelativeMouseMode_func)(void);

    static SDL_GetMouseFocus_func getMouseFocus;
    static SDL_GetKeyboardFocus_func getKeyboardFocus;
    static SDL_GetRelativeMouseMode_func getRelativeMouseMode;
    static bool lookedUp;
    if (!lookedUp) {
        getMouseFocus = (SDL_GetMouseFocus_func)dlsym(RTLD_DEFAULT, "SDL_GetMouseFocus");
        getKeyboardFocus = (SDL_GetKeyboardFocus_func)dlsym(RTLD_DEFAULT, "SDL_GetKeyboardFocus");
        getRelativeMouseMode = (SDL_GetRelativeMouseMode_func)dlsym(RTLD_DEFAULT, "SDL_GetRelativeMouseMode");
        lookedUp = true;
    }
    aasdl_lookupSdlSymbols();

    void *mouseFocus = getMouseFocus ? getMouseFocus() : NULL;
    void *keyboardFocus = getKeyboardFocus ? getKeyboardFocus() : NULL;
    void *resolvedWindow = aasdl_sdlWindow();
    int relative = getRelativeMouseMode ? getRelativeMouseMode() : -1;
    /* SDL core probes: the absolute cursor position SDL itself holds (should
     * mirror what we pushed via SDL_PushEvent routing) and the window's
     * logical point size (pixelDensity = windowWidth/lw proves which space
     * Minecraft's getScreenWidth() is in). */
    float coreMouseX = -1.0f, coreMouseY = -1.0f;
    uint32_t coreButtons = 0;
    if (aasdl_getMouseState) {
        coreButtons = aasdl_getMouseState(&coreMouseX, &coreMouseY);
    }
    int lws[2] = { 0, 0 };
    if (resolvedWindow && aasdl_getWindowSize) {
        aasdl_getWindowSize(resolvedWindow, &lws[0], &lws[1]);
    }
    NSLog(@"[InputDiag] %s winID=%u eventWin=%u resolved=%p mouseFocus=%p keyboardFocus=%p relative=%d inputReady=%d grabbing=%d window=%dx%d sdl=%dx%d coreMouse=(%.1f,%.1f) buttons=%u density=%.2f",
          tag, aasdl_winID, eventWindowID, resolvedWindow, mouseFocus, keyboardFocus,
          relative, isInputReady, isGrabbing, windowWidth, windowHeight, aasdl_winW, aasdl_winH,
          coreMouseX, coreMouseY, coreButtons,
          resolvedWindow && lws[0] > 0 ? (float) windowWidth / (float) lws[0] : 0.0f);
}

/*
 * Called by the patched SDL3 UIKit backend (UIKit_ShowWindow /
 * viewDidLayoutSubviews / UIKit_DestroyWindow) on the main thread.
 * windowID == 0 means the SDL window is gone.
 */
@interface AASDLPerfProbe : NSObject
+ (void)maybeStart;
@end

static void aasdl_perfProbeMaybeStart(void) {
    if ([AASDLPerfProbe respondsToSelector:@selector(maybeStart)]) {
        [AASDLPerfProbe maybeStart];
    }
}

void AASDL_NoteWindow(uint32_t windowID, int w, int h) {
    /* A live window never has a zero-sized view; a 0x0 layout report is a
     * transient state (view not attached/laid out yet) and must not wipe the
     * metrics the hotbar hit test needs. windowID == 0 is the real "window
     * gone" signal and still clears below. */
    if (windowID != 0 && (w <= 0 || h <= 0)) return;
    uint32_t previousWindowID = aasdl_winID;
    BOOL wasUp = aasdl_winID != 0;
    BOOL isUp = windowID != 0;
    aasdl_winID = windowID;
    aasdl_winW = w;
    aasdl_winH = h;
    if (isUp && !wasUp) {
        NSLog(@"[SDLInject] SDL window up: id=%u %dx%d previous=%u", windowID, w, h, previousWindowID);
        /* Pure-SDL sessions (MC 26.x / RenderPearl, no GLFW callbacks) never
         * run glfwPollEvents(), the only caller of
         * CallbackBridge.nativeSetInputReady(true), and the GL-only
         * egl_bridge setter never runs under MoltenVK either - so
         * isInputReady stayed 0 for the whole session and hardware-keyboard
         * text (Telex gating) stayed disabled. The SDL game window being up
         * means the game expects input, so flip the flag here like
         * glfwPollEvents does for GLFW sessions. */
        if (!GLFW_invoke_Char && !GLFW_invoke_Key && !GLFW_invoke_CursorPos &&
            !isInputReady) {
            CallbackBridge_nativeSetInputReady(YES);
            NSLog(@"[SDLInject] SDL session input ready (no GLFW callbacks)");
        }
        aasdl_perfProbeMaybeStart();
        /* Register after SDL's own lifecycle observer (installed by
         * SDL_CreateWindow before the window is shown) so the resume repair
         * runs once SDL has restored focus and relative mouse mode. */
        static dispatch_once_t resumeRepairOnce;
        dispatch_once(&resumeRepairOnce, ^{
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                            object:nil
                                                             queue:nil
                                                        usingBlock:^(NSNotification *note) {
                (void)note;
                CallbackBridge_repairGameInputAfterForeground();
            }];
        });
    } else if (!isUp && wasUp) {
        NSLog(@"[SDLInject] SDL window gone: previous=%u", previousWindowID);
    } else if (isUp) {
        NSLog(@"[SDLInject] SDL window metrics update: id=%u %dx%d previous=%u", windowID, w, h, previousWindowID);
    }
    aasdl_log_input_state("note-window", windowID);
    guiScale = aasdl_calculateGuiScale();
    NSLog(@"[SDLInject] SDL window metrics: sdl=%dx%d physical=%dx%d window=%dx%d guiScale=%d res=%.2f",
          aasdl_winW, aasdl_winH, physicalWidth, physicalHeight, windowWidth, windowHeight,
          guiScale, resolutionScale);
}

/*
 * Called by the launcher (SurfaceViewController.updateSavedResolution) with the
 * game surface size in points, the coordinate space the touch gestures report.
 *
 * AASDL_NoteWindow only runs for SDL3 sessions (MC 26.x / RenderPearl). GLFW
 * sessions never create an SDL window, so aasdl_winW/H stayed 0 and
 * callback_SurfaceViewController_touchHotbar bailed out for every touch: the
 * hotbar could not be tapped or dragged, and the touch fell through to the
 * look gesture so dragging on the hotbar rotated the camera. Publishing the
 * surface size here makes the hit test work for both backends.
 */
void AASDL_NoteViewSize(int w, int h) {
    if (w <= 0 || h <= 0) return;
    int previousW = aasdl_winW, previousH = aasdl_winH;
    aasdl_winW = w;
    aasdl_winH = h;
    if (w != previousW || h != previousH) {
        NSLog(@"[Hotbar] view size=%dx%d previous=%dx%d", w, h, previousW, previousH);
    }
}

/*
 * Called by the patched SDL3 UIKit backend (UIKit_CreateWindow) on the main
 * thread: returns the launcher view the game must render into (the game
 * surface, matching the old GLKView architecture) so the game stays inside
 * the launcher's view hierarchy and follows its layout (controls, edge-swipe
 * menu shrinking the game, rotation). Returns NULL before the game screen
 * exists; SDL then falls back to creating its own window.
 */
UIView *AASDL_GetHostView(void) {
    return SurfaceViewController.surface;
}

static double aasdl_lastGrabSec;
static double aasdl_lastKeySec;

/* Called by the launcher whenever a physical (Bluetooth/hardware) key is
 * pressed, so SDL can decide whether the on-screen keyboard is needed.
 * Some Bluetooth keyboards are not exposed through GCKeyboard.coalescedKeyboard,
 * so the launcher's UIKey events are the only reliable signal. */
void AASDL_NoteKey(void) {
    aasdl_lastKeySec = CACurrentMediaTime();
}

/* Seconds elapsed since the last grab change (used to debounce taps that
 * would otherwise be mis-translated right after resume/pause). */
double AASDL_LastGrabChangeAge(void) {
    return CACurrentMediaTime() - aasdl_lastGrabSec;
}

/* True if a physical key was pressed within the given number of seconds. */
bool AASDL_HardwareKeySeenWithin(double seconds) {
    return aasdl_lastKeySec > 0 && (CACurrentMediaTime() - aasdl_lastKeySec) <= seconds;
}

/*
 * Called by SDL3 (via dlsym) when the game sets a system cursor.
 * shape is the SDL3 SystemCursor enum value (0=DEFAULT, 1=TEXT, etc.).
 * Dispatches to CursorTypeManager on the main thread.
 */
void AASDL_NoteCursorShape(int shape) {
    nativeSetCursorTypeFromSDL3(shape);
}

/*
 * Called by the patched SDL3 UIKit backend (SetGCMouseRelativeMode) when the
 * game enables/disables relative mouse mode (mouse grab). Mirrors
 * nativeSetGrabbing: switches the launcher's touch translation to relative
 * deltas and hides the virtual mouse.
 */
void AASDL_NoteGrab(bool grabbed) {
    aasdl_lastGrabSec = CACurrentMediaTime();
    isGrabbing = grabbed ? JNI_TRUE : JNI_FALSE;
    NSLog(@"[InputDiag] grab=%d winID=%u", grabbed, aasdl_winID);
    dispatch_async(dispatch_get_main_queue(), ^{
        /* Returning to gameplay is exactly when the user may have just
         * changed the GUI scale in the options: the launcher's copy is only
         * refreshed on a window resize, so re-read it here like the GLFW
         * path does when the cursor is disabled. Otherwise the hotbar hit
         * test keeps using the old scale and misses the real bar. Only
         * apply a successful read: a transient failure must not replace the
         * game's explicit scale with the automatic one. */
        if (grabbed) {
            AASDLOptionsGui options = aasdl_readOptionsGui();
            if (options.valid) guiScale = aasdl_guiScaleForOptions(options);
        }
        SurfaceViewController *vc = ((SurfaceViewController *)UIWindow.mainWindow.rootViewController);
        [vc updateGrabState];
    });
}

/* Map the launcher's cursor coordinates to the game's mouse space. The game
 * lives in the framebuffer (windowWidth x windowHeight): Minecraft's
 * Window.getScreenWidth() / SDL_GetWindowSizeInPixels report that size, and
 * every injected event carries coordinates in it.
 *
 * SurfaceViewController.sendTouchPoint already delivers framebuffer pixels
 * while the cursor is free (it multiplies the touch point by
 * screenScale * resolutionScale), so those pass through untouched. Only the
 * grabbed (relative mouse) path stays in physical device pixels; scale that
 * one down so the absolute x/y kept alongside the deltas cannot exceed the
 * framebuffer and clamp to the wrong edge. Scaling unconditionally would
 * square the resolution factor and land every menu click short whenever
 * video.resolution != 100%. */
static BOOL aasdl_coords(CGFloat x, CGFloat y, float *outX, float *outY) {
    if (windowWidth <= 0 || windowHeight <= 0 || aasdl_winW <= 0 || aasdl_winH <= 0) {
        return NO;
    }
    if (isGrabbing && physicalWidth > 0 && physicalHeight > 0) {
        x *= (CGFloat)windowWidth / (CGFloat)physicalWidth;
        y *= (CGFloat)windowHeight / (CGFloat)physicalHeight;
    }
    *outX = (float) x;
    *outY = (float) y;
    return YES;
}

static void aasdl_pushMouseMotion(float x, float y, float xrel, float yrel, uint32_t state) {
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_MouseMotionEvent *m = (AASDL_MouseMotionEvent *) ev.raw;
    m->type = 0x400;
    m->windowID = aasdl_windowID();
    m->state = state;
    /* Local fix: never expose out-of-bounds absolute positions to the game.
     * SDL keeps the absolute coordinate in mouse->last_x/last_y even while
     * in relative mode, so an off-window x/y would corrupt the cursor
     * position seen by SDL_GetMouseState when the menu opens. */
    /* Clamp span: absolute x/y travel in framebuffer-pixel space (see
     * aasdl_coords); SDL's ConstrainMousePosition compares against the pixel
     * size, so clamp to windowWidth/Height, not to the SDL point size. */
    const float spanW = windowWidth > 0 ? (float) windowWidth : (aasdl_winW > 0 ? (float) aasdl_winW * aasdl_windowPixelScale() : 736.0f);
    const float spanH = windowHeight > 0 ? (float) windowHeight : (aasdl_winH > 0 ? (float) aasdl_winH * aasdl_windowPixelScale() : 414.0f);
    m->x = fmaxf(0.0f, fminf(x, spanW - 1.0f));
    m->y = fmaxf(0.0f, fminf(y, spanH - 1.0f));
    /* Keep relative motion in physical pixels. Minecraft's MouseHandler adds
     * xrel/yrel directly to accumulatedDX/DY for camera rotation; converting
     * them to window points made Retina devices ~3x less sensitive (a full
     * screen drag only turned the camera a little). */
    m->xrel = xrel; m->yrel = yrel;
    aasdl_PushEvent(&ev);
}

static void aasdl_pushMouseButton(int button, bool down, float x, float y) {
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_MouseButtonEvent *b = (AASDL_MouseButtonEvent *) ev.raw;
    b->type = down ? 0x401 : 0x402;
    b->windowID = aasdl_windowID();
    b->button = (uint8_t) button;
    b->down = down;
    b->clicks = 1;
    b->x = x; b->y = y;
    aasdl_PushEvent(&ev);
    /* Tap-driven diagnostics: one line per press/release, no per-frame spam.
     * This is the only trace of the click path - motion already has the
     * note-window InputDiag lines, but menu-click failures were invisible in
     * user reports. */
    NSLog(@"[InputDiag] button push b=%d down=%d at=(%.1f,%.1f) span=%ux%u win=%u grabbing=%d",
          button, down, x, y, windowWidth, windowHeight, aasdl_windowID(), isGrabbing);
    if (down) {
        aasdl_buttons |= (1u << (button - 1));
    } else {
        aasdl_buttons &= ~(1u << (button - 1));
    }
}

static void aasdl_pushMouseWheel(float xoffset, float yoffset) {
    if (xoffset == 0.0f && yoffset == 0.0f) return;
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_MouseWheelEvent *w = (AASDL_MouseWheelEvent *) ev.raw;
    w->type = 0x403;
    w->windowID = aasdl_windowID();
    w->x = xoffset; w->y = yoffset;
    w->direction = 0;
    w->integer_x = (int32_t) xoffset;
    w->integer_y = (int32_t) yoffset;
    float mx, my;
    if (aasdl_coords(cursorX, cursorY, &mx, &my)) {
        w->mouse_x = mx; w->mouse_y = my;
    }
    aasdl_PushEvent(&ev);
}

static void aasdl_pushKey(uint32_t scancode, uint32_t keycode, bool down, uint32_t mods) {
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_KeyboardEvent *k = (AASDL_KeyboardEvent *) ev.raw;
    k->type = down ? 0x300 : 0x301;
    k->windowID = aasdl_windowID();
    k->scancode = scancode;
    k->key = keycode;
    k->mod = mods;
    k->down = down;
    aasdl_PushEvent(&ev);
}

/* SDL_PushEvent only queues the event; it does not touch the keyboard state
 * SDL_GetKeyboardState()/SDL_GetModState() return. Minecraft 26.x (SDL3)
 * polls those for GUI modifier state, so Shift-click in the inventory and
 * every other screen read a stale "Shift is up" and never engage, while
 * movement/sneak keep working through the event-driven KeyMapping path.
 * Mirror the state update SDL's own SDL_SendKeyboardKey() would perform. */
static const bool *(*aasdl_GetKeyboardState)(int *numkeys);
static uint32_t (*aasdl_GetModState)(void);
static void (*aasdl_SetModState)(uint32_t modstate);
static uint32_t aasdl_sdl_modstate;
static BOOL aasdl_sdl_modstate_ready;

static void aasdl_syncKeyboardState(uint32_t scancode, bool down) {
    if (!aasdl_GetKeyboardState) {
        aasdl_GetKeyboardState = (const bool *(*)(int *))dlsym(RTLD_DEFAULT, "SDL_GetKeyboardState");
        aasdl_GetModState = (uint32_t (*)(void))dlsym(RTLD_DEFAULT, "SDL_GetModState");
        aasdl_SetModState = (void (*)(uint32_t))dlsym(RTLD_DEFAULT, "SDL_SetModState");
    }
    if (aasdl_GetKeyboardState && scancode < 512) {
        const bool *state = aasdl_GetKeyboardState(NULL);
        if (state) ((bool *)state)[scancode] = down;
    }
    if (!aasdl_SetModState) return;
    if (!aasdl_sdl_modstate_ready) {
        aasdl_sdl_modstate = aasdl_GetModState ? aasdl_GetModState() : 0;
        aasdl_sdl_modstate_ready = YES;
    }
    uint32_t bit = 0;
    BOOL lock = NO;
    switch (scancode) {
        case 225: bit = 0x0001; break; /* LSHIFT */
        case 229: bit = 0x0002; break; /* RSHIFT */
        case 224: bit = 0x0040; break; /* LCTRL */
        case 228: bit = 0x0080; break; /* RCTRL */
        case 226: bit = 0x0100; break; /* LALT */
        case 230: bit = 0x0200; break; /* RALT */
        case 227: bit = 0x0400; break; /* LGUI */
        case 231: bit = 0x0800; break; /* RGUI */
        case 57:  bit = 0x2000; lock = YES; break; /* CAPS */
        case 83:  bit = 0x1000; lock = YES; break; /* NUM */
        case 71:  bit = 0x8000; lock = YES; break; /* SCROLL */
    }
    if (bit) {
        if (lock) {
            if (down) aasdl_sdl_modstate ^= bit;
        } else if (down) {
            aasdl_sdl_modstate |= bit;
        } else {
            aasdl_sdl_modstate &= ~bit;
        }
        aasdl_SetModState(aasdl_sdl_modstate);
    }
}

static void aasdl_pushTextInput(uint32_t codepoint) {
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_TextInputEvent *t = (AASDL_TextInputEvent *) ev.raw;
    char utf8[8];
    if (codepoint < 0x80) {
        utf8[0] = (char) codepoint; utf8[1] = 0;
    } else if (codepoint < 0x800) {
        utf8[0] = (char) (0xC0 | (codepoint >> 6));
        utf8[1] = (char) (0x80 | (codepoint & 0x3F));
        utf8[2] = 0;
    } else if (codepoint < 0x10000) {
        utf8[0] = (char) (0xE0 | (codepoint >> 12));
        utf8[1] = (char) (0x80 | ((codepoint >> 6) & 0x3F));
        utf8[2] = (char) (0x80 | (codepoint & 0x3F));
        utf8[3] = 0;
    } else {
        utf8[0] = (char) (0xF0 | (codepoint >> 18));
        utf8[1] = (char) (0x80 | ((codepoint >> 12) & 0x3F));
        utf8[2] = (char) (0x80 | ((codepoint >> 6) & 0x3F));
        utf8[3] = (char) (0x80 | (codepoint & 0x3F));
        utf8[4] = 0;
    }
    t->type = 0x303; /* SDL_EVENT_TEXT_INPUT (was 0x302 TEXT_EDITING: chat text never committed) */
    t->windowID = aasdl_windowID();
    /* SDL_PushEvent copies the event struct, not the pointed-to string. A
     * stack buffer here became dangling before the game read the event, which
     * produced random characters in chat. Keep a heap copy alive. */
    t->text = strdup(utf8);
    if (!t->text) return;
    int pushed = aasdl_PushEvent(&ev);
    if (pushed == 0) {
        // SDL did not take ownership on failure; do not strand the heap copy.
        free((void *)t->text);
    }
}

/* Mirrors a UIKit touch into an SDL touch finger event. The launcher tracks a
 * single primary touch, so touchID/fingerID are fixed; x/y are normalized to
 * the game surface like SDL's own touch pipeline. Consumed by TouchController
 * (SdlPlatform) and ignored by anything that only looks at mouse events. */
static void aasdl_pushFinger(uint32_t type, CGFloat x, CGFloat y) {
    AASDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    AASDL_TouchFingerEvent *f = (AASDL_TouchFingerEvent *) ev.raw;
    f->type = type;
    f->touchID = 1;
    f->fingerID = 1;
    /* x/y arrive in the same framebuffer-pixel space as the injected mouse
     * events (sendTouchPoint pre-scales by resolutionScale while the cursor
     * is free), so normalize by windowWidth/Height. Using the physical size
     * here shrank every touch by the resolution factor whenever
     * video.resolution != 100%. */
    if (windowWidth > 0) f->x = (float) (x / (CGFloat) windowWidth);
    if (windowHeight > 0) f->y = (float) (y / (CGFloat) windowHeight);
    f->pressure = 1.0f;
    f->windowID = aasdl_windowID();
    aasdl_PushEvent(&ev);
}

/* GLFW keycode -> SDL3 scancode + keycode (vendored fork enum values) */
typedef struct {
    int glfw;
    uint32_t scancode;
    uint32_t keycode;
} AASDL_KeyMap;

static const AASDL_KeyMap aasdl_keyMap[] = {
    { GLFW_KEY_SPACE, 44, 0x20 },
    { GLFW_KEY_APOSTROPHE, 52, 0x27 },
    { GLFW_KEY_COMMA, 54, 0x2C },
    { GLFW_KEY_MINUS, 45, 0x2D },
    { GLFW_KEY_PERIOD, 55, 0x2E },
    { GLFW_KEY_SLASH, 56, 0x2F },
    { GLFW_KEY_SEMICOLON, 51, 0x3B },
    { GLFW_KEY_EQUAL, 46, 0x3D },
    { GLFW_KEY_LEFT_BRACKET, 47, 0x5B },
    { GLFW_KEY_BACKSLASH, 49, 0x5C },
    { GLFW_KEY_RIGHT_BRACKET, 48, 0x5D },
    { GLFW_KEY_GRAVE_ACCENT, 53, 0x60 },
    { GLFW_KEY_ENTER, 40, 0x0D },
    { GLFW_KEY_TAB, 43, 0x09 },
    { GLFW_KEY_BACKSPACE, 42, 0x08 },
    { GLFW_KEY_INSERT, 73, 0x40000049u },
    { GLFW_KEY_DELETE, 76, 0x7F },
    { 262, 79, 0x4000004Fu },  /* GLFW_KEY_RIGHT */
    { 263, 80, 0x40000050u },  /* GLFW_KEY_LEFT */
    { 264, 81, 0x40000051u },  /* GLFW_KEY_DOWN */
    { 265, 82, 0x40000052u },  /* GLFW_KEY_UP */
    { GLFW_KEY_PAGE_UP, 75, 0x4000004Bu },
    { GLFW_KEY_PAGE_DOWN, 78, 0x4000004Eu },
    { GLFW_KEY_HOME, 74, 0x4000004Au },
    { GLFW_KEY_END, 77, 0x4000004Du },
    { GLFW_KEY_CAPS_LOCK, 57, 0x40000039u },
    { GLFW_KEY_SCROLL_LOCK, 71, 0x40000047u },
    { GLFW_KEY_NUM_LOCK, 83, 0x40000053u },
    { GLFW_KEY_ESCAPE, 41, 0x1B },
    { GLFW_KEY_LEFT_SHIFT, 225, 0x400000E1u },
    { GLFW_KEY_LEFT_CONTROL, 224, 0x400000E0u },
    { GLFW_KEY_LEFT_ALT, 226, 0x400000E2u },
    { GLFW_KEY_LEFT_SUPER, 227, 0x400000E3u },
    { GLFW_KEY_RIGHT_SHIFT, 229, 0x400000E5u },
    { GLFW_KEY_RIGHT_CONTROL, 228, 0x400000E4u },
    { GLFW_KEY_RIGHT_ALT, 230, 0x400000E6u },
    { GLFW_KEY_RIGHT_SUPER, 231, 0x400000E7u },
    { GLFW_KEY_MENU, 232, 0x400000E8u },
};

static BOOL aasdl_mapKey(int key, uint32_t *scancode, uint32_t *keycode) {
    if (key >= GLFW_KEY_A && key <= GLFW_KEY_Z) {
        *scancode = 4 + (key - GLFW_KEY_A);
        *keycode = (uint32_t) key + 32; /* SDL keycodes use lowercase */
        return YES;
    }
    if (key >= GLFW_KEY_0 && key <= GLFW_KEY_9) {
        /* SDL scancode digit row: 1..9 = 30..38 and 0 = 39 (verified against
         * Enter=40/Escape=41 entries below). The old `30 + (key - GLFW_KEY_0)`
         * shifted every digit one key to the right, so pressing "1" handed the
         * game the scancode of "2" — hotbar tap/press 1 selected slot 2, 2
         * selected 3, and slot 1 was unreachable. */
        int digit = key - GLFW_KEY_0; /* '1'=1 .. '9'=9, '0'=0 */
        *scancode = digit > 0 ? (29 + digit) : 39;
        *keycode = (uint32_t) key;
        return YES;
    }
    if (key >= GLFW_KEY_F1 && key <= GLFW_KEY_F24) {
        uint32_t s = 58 + (key - GLFW_KEY_F1);
        *scancode = s;
        *keycode = 0x40000000u | s;
        return YES;
    }
    for (size_t i = 0; i < sizeof(aasdl_keyMap) / sizeof(aasdl_keyMap[0]); i++) {
        if (aasdl_keyMap[i].glfw == key) {
            *scancode = aasdl_keyMap[i].scancode;
            *keycode = aasdl_keyMap[i].keycode;
            return YES;
        }
    }
    return NO;
}

/* GLFW mod bits -> SDL_Keymod of the vendored SDL3 fork */
static uint32_t aasdl_mapMods(int mods) {
    uint32_t m = 0;
    if (mods & 0x01) m |= 0x0003;  /* SHIFT -> LSHIFT|RSHIFT */
    if (mods & 0x02) m |= 0x00C0;  /* CONTROL -> LCTRL|RCTRL */
    if (mods & 0x04) m |= 0x0300;  /* ALT -> LALT|RALT */
    if (mods & 0x08) m |= 0x0C00;  /* SUPER -> LGUI|RGUI */
    if (mods & 0x10) m |= 0x2000;  /* CAPS_LOCK */
    if (mods & 0x20) m |= 0x1000;  /* NUM_LOCK */
    return m;
}

BOOL CallbackBridge_nativeSendChar(jchar codepoint /* jint codepoint */) {
    if (GLFW_invoke_Char && isInputReady) {
        if (isUseStackQueueCall) {
            sendData(EVENT_TYPE_CHAR, codepoint, 0, 0, 0);
        } else {
            safeInvokeChar((void*) showingWindow, (unsigned int) codepoint);
            // return lwjgl2_triggerCharEvent(codepoint);
        }
        return YES;
    } else if (aasdl_available()) {
        aasdl_pushTextInput((uint32_t) codepoint);
        return YES;
    }
    return NO;
}

BOOL CallbackBridge_nativeSendCharMods(jchar codepoint, int mods) {
    if ((GLFW_invoke_CharMods || GLFW_invoke_Char) && isInputReady) {
        if (isUseStackQueueCall) {
            sendData(EVENT_TYPE_CHAR_MODS, (unsigned int) codepoint, mods, 0, 0);
        } else {
            if (GLFW_invoke_CharMods) {
                safeInvokeCharMods((void*) showingWindow, codepoint, mods);
            } else {
                safeInvokeChar((void*) showingWindow, (unsigned int) codepoint);
            }
        }
        return YES;
    } else if (aasdl_available()) {
        aasdl_pushTextInput((uint32_t) codepoint);
        return YES;
    }
    return NO;
}
/*
JNIEXPORT void JNICALL Java_org_lwjgl_glfw_CallbackBridge_nativeSendCursorEnter(JNIEnv* env, jclass clazz, jint entered) {
    if (GLFW_invoke_CursorEnter && isInputReady) {
        safeInvokeCursorEnter(showingWindow, entered);
    }
}
*/
void CallbackBridge_nativeSendCursorPos(char event, CGFloat x, CGFloat y) {
    if (!isInputReady && GLFW_invoke_CursorPos) return;

    CGFloat relX = 0.0, relY = 0.0;
    switch (event) {
        case ACTION_DOWN:
        case ACTION_UP:
            if (!isGrabbing) {
                cursorX = x;
                cursorY = y;
            } else {
                cLastX = x;
                cLastY = y;
            }
            break;

        case ACTION_MOVE:
            if (isGrabbing) {
                relX = x - cLastX;
                relY = y - cLastY;
                cursorX += relX;
                cursorY += relY;
                cLastX = x;
                cLastY = y;
            } else {
                cursorX = x;
                cursorY = y;
            }
            break;

        case ACTION_MOVE_MOTION:
            cursorX += x;
            cursorY += y;
            relX = x;
            relY = y;
            break;
    }

    if (GLFW_invoke_CursorPos) {
        if (isInputReady && !isUseStackQueueCall) {
            CGFloat gx = cursorX, gy = cursorY;
            aasdl_cursorToGame(&gx, &gy);
            safeInvokeCursorPos((void*) showingWindow, (double) gx, (double) gy);
        }
    } else if (aasdl_available()) {
        float mx, my;
        if (aasdl_coords(cursorX, cursorY, &mx, &my)) {
            float xrel = 0.0f, yrel = 0.0f;
            if (event == ACTION_MOVE_MOTION || (event == ACTION_MOVE && isGrabbing)) {
                xrel = (float) relX;
                yrel = (float) relY;
            }
            aasdl_pushMouseMotion(mx, my, xrel, yrel, aasdl_buttons);
        }
    }

    /* TouchController (SdlPlatform) consumes SDL finger events; mirror the
     * launcher's primary touch alongside the mouse translation. Grab mode
     * (camera control) still gets both: the mod only reacts inside its UI. */
    if (aasdl_available()) {
        switch (event) {
            case ACTION_DOWN:
                aasdl_pushFinger(SDL_EVENT_FINGER_DOWN, cursorX, cursorY);
                break;
            case ACTION_MOVE:
                aasdl_pushFinger(SDL_EVENT_FINGER_MOTION, cursorX, cursorY);
                break;
            case ACTION_UP:
                aasdl_pushFinger(SDL_EVENT_FINGER_UP, cursorX, cursorY);
                break;
            case ACTION_CANCEL:
                aasdl_pushFinger(SDL_EVENT_FINGER_CANCELED, cursorX, cursorY);
                break;
            default:
                break;
        }
    }
}

char getKeyModifiers(int key, int action) {
    static char currMods;
    char mod = 0;
    switch (key) {
        case GLFW_KEY_LEFT_SHIFT:
        case GLFW_KEY_RIGHT_SHIFT:
            mod = GLFW_MOD_SHIFT;
            break;
        case GLFW_KEY_LEFT_CONTROL:
        case GLFW_KEY_RIGHT_CONTROL:
            mod = GLFW_MOD_CONTROL;
            break;
        case GLFW_KEY_LEFT_ALT:
        case GLFW_KEY_RIGHT_ALT:
            mod = GLFW_MOD_ALT;
            break;
        case GLFW_KEY_LEFT_SUPER:
        case GLFW_KEY_RIGHT_SUPER:
            mod = GLFW_MOD_SUPER;
            break;
        case GLFW_KEY_CAPS_LOCK:
            mod = GLFW_MOD_CAPS_LOCK;
            break;
        case GLFW_KEY_NUM_LOCK:
            mod = GLFW_MOD_NUM_LOCK;
            break;
        default:
            return currMods;
    }
    if (action) {
        currMods |= mod;
    } else {
        currMods &= ~mod;
    }
    return currMods;
}

void CallbackBridge_nativeSendKey(int key, int scancode, int action, int mods) {
    if (GLFW_invoke_Key) {
        if (isInputReady) {
            keyDownBuffer[MAX(0, key-31)]=(jbyte)action;
            /* Keep the tracked modifier state current even when UIKit already
             * supplied mods: hardware-keyboard key events carry
             * UIKey.modifierFlags, and the old `if (mods == 0)` guard meant
             * pressing Shift on a real keyboard never updated currMods.
             * Mouse events are injected with mods=0 and read currMods, and
             * Minecraft 1.21.9+ takes the modifiers from the click event
             * instead of polling glfwGetKey, so Shift-click broke on 1.21.11
             * while 1.21.4 and the SDL3 path (which syncs state separately)
             * kept working. */
            char trackedMods = getKeyModifiers(key, action);
            if (mods == 0) {
                mods = trackedMods;
            }

            if (isUseStackQueueCall) {
                sendData(EVENT_TYPE_KEY, key, scancode, action, mods);
            } else {
                safeInvokeKey((void*) showingWindow, key, scancode, action, mods);
            }
        }

        // On macOS, Minecraft expects the Command key
        if (key == GLFW_KEY_LEFT_CONTROL) {
            CallbackBridge_nativeSendKey(GLFW_KEY_LEFT_SUPER, 0, action, mods);
        } else if (key == GLFW_KEY_RIGHT_CONTROL) {
            CallbackBridge_nativeSendKey(GLFW_KEY_RIGHT_SUPER, 0, action, mods);
        }
    } else if (aasdl_available()) {
        uint32_t sdlScan, sdlKey;
        if (aasdl_mapKey(key, &sdlScan, &sdlKey)) {
            if (mods == 0) {
                mods = getKeyModifiers(key, action);
            }
            aasdl_pushKey(sdlScan, sdlKey, action != 0, aasdl_mapMods(mods));
            aasdl_syncKeyboardState(sdlScan, action != 0);
        }
    }
}

void CallbackBridge_nativeSendMouseButton(int button, int action, int mods) {
    if (GLFW_invoke_MouseButton) {
        if (isInputReady) {
            if (button == -1) {
            } else {
                if (mods == 0) {
                    mods = getKeyModifiers(0, action);
                }

                if (isUseStackQueueCall) {
                    sendData(EVENT_TYPE_MOUSE_BUTTON, button, action, mods, 0);
                } else {
                    safeInvokeMouseButton((void*) showingWindow, button, action, mods);
                }
            }
        }
    } else if (aasdl_available()) {
        if (button == -1) return;
        static const int glfwToSdl[3] = { 1, 3, 2 };
        int sdlButton = (button >= 0 && button < 3) ? glfwToSdl[button] : button + 1;
        if (sdlButton < 1 || sdlButton > 8) {
            NSLog(@"[InputDiag] button drop: glfw=%d -> out-of-range sdl=%d", button, sdlButton);
            return;
        }
        float mx, my;
        if (isGrabbing) {
            // In grab mode cursorX/cursorY accumulate relative deltas and can
            // go negative or beyond the window; clamp button coordinates to
            // the window center so the game never sees out-of-window clicks.
            // The center is expressed in framebuffer pixels (the space
            // Minecraft's getScreenWidth() expects — see aasdl_coords).
            mx = (windowWidth > 0 ? (float) windowWidth : (float) aasdl_winW * aasdl_windowPixelScale()) / 2.0f;
            my = (windowHeight > 0 ? (float) windowHeight : (float) aasdl_winH * aasdl_windowPixelScale()) / 2.0f;
            aasdl_pushMouseButton(sdlButton, action != 0, mx, my);
        } else if (aasdl_coords(cursorX, cursorY, &mx, &my)) {
            aasdl_pushMouseButton(sdlButton, action != 0, mx, my);
        } else {
            /* Click silently dropped because the framebuffer/window sizes are
             * not reported yet (or the window is gone). Without this line a
             * dead-click report had zero trace: taps fired but nothing was
             * ever pushed. Keep it tap-driven so it cannot spam. */
            NSLog(@"[InputDiag] button drop b=%d size=(%dx%d) sdl-win=%dx%d win=%u",
                  button, windowWidth, windowHeight, aasdl_winW, aasdl_winH, aasdl_windowID());
        }
    }
}

/* Local: expose the launcher's framebuffer size to SDL. The game's render
 * surface (CAMetalLayer contentsScale = UIScreen.scale x resolutionScale) and
 * its GUI hit-testing use this size, but SDL's UIKit_GetWindowSizeInPixels
 * derives a pixel size from UIScreen.nativeScale, which differs on devices
 * like iPhone 6/7/8 Plus (2.6087 vs 3.0) and would clamp/drop injected mouse
 * events to a fraction of the screen. SDL resolves this symbol via dlsym. */
__attribute__((used)) void AASDL_GetFramebufferSize(int *w, int *h) {
    if (w) *w = windowWidth;
    if (h) *h = windowHeight;
}

static int aasdl_lastSdlW = -1, aasdl_lastSdlH = -1;

static void aasdl_pushSdlWindowResize(int width, int height) {
    AASDL_Event ev;
    AASDL_WindowEvent *we;
    memset(&ev, 0, sizeof(ev));
    we = (AASDL_WindowEvent *) ev.raw;
    we->type = 0x206; /* SDL_EVENT_WINDOW_RESIZED */
    we->windowID = aasdl_winID;
    we->data1 = width;
    we->data2 = height;
    aasdl_PushEvent(&ev);
    memset(&ev, 0, sizeof(ev));
    we = (AASDL_WindowEvent *) ev.raw;
    we->type = 0x207; /* SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED */
    we->windowID = aasdl_winID;
    we->data1 = width;
    we->data2 = height;
    aasdl_PushEvent(&ev);
    NSLog(@"[Input] pushed SDL window resize %dx%d (win=%u)",
          width, height, aasdl_winID);
}

void CallbackBridge_nativeSendScreenSize(int width, int height) {
    windowWidth = width;
    windowHeight = height;
    guiScale = aasdl_calculateGuiScale();
    NSLog(@"[Input] screen size: physical=%dx%d window=%dx%d guiScale=%d res=%.2f",
          physicalWidth, physicalHeight, windowWidth, windowHeight, guiScale, resolutionScale);
    
    if (isInputReady) {
        if (GLFW_invoke_FramebufferSize) {
            if (isUseStackQueueCall) {
                sendData(EVENT_TYPE_FRAMEBUFFER_SIZE, width, height, 0, 0);
            } else {
                safeInvokeFramebufferSize((void*) showingWindow, width, height);
            }
        }
        if (GLFW_invoke_WindowSize) {
            if (isUseStackQueueCall) {
                sendData(EVENT_TYPE_WINDOW_SIZE, width, height, 0, 0);
            } else {
                safeInvokeWindowSize((void*) showingWindow, width, height);
            }
        }
    }

    /* SDL3 sessions (Minecraft 26.x) never register the GLFW callbacks above:
     * without a resize event the game keeps the launch-time screen size
     * (overrideWidth/Height) while the launcher already moved to the new
     * framebuffer - mouse scaling, GUI layout and the launcher's own hit
     * tests then disagree and clicks land at the wrong place after a
     * video.resolution change. Push the window events a real size change
     * would deliver. Guarded so a repeated updateSavedResolution with the
     * same size does not spam the queue. */
    if (aasdl_available() && aasdl_winID != 0 &&
        (width != aasdl_lastSdlW || height != aasdl_lastSdlH)) {
        aasdl_lastSdlW = width;
        aasdl_lastSdlH = height;
        aasdl_pushSdlWindowResize(width, height);
    }

    // return (isInputReady && (GLFW_invoke_FramebufferSize || GLFW_invoke_WindowSize));
}

void CallbackBridge_nativeSendScroll(CGFloat xoffset, CGFloat yoffset) {
    if (aasdl_available() && aasdl_windowID() != 0) {
        aasdl_pushMouseWheel((float) xoffset, (float) yoffset);
    } else if (GLFW_invoke_Scroll && isInputReady) {
        if (isUseStackQueueCall) {
            sendDataFloat(EVENT_TYPE_SCROLL, xoffset, yoffset, 0, 0);
        } else {
            safeInvokeScroll((void*) showingWindow, (double) xoffset, (double) yoffset);
        }
    }
}

JNIEXPORT void JNICALL Java_org_lwjgl_glfw_GLFW_nglfwSetShowingWindow(JNIEnv* env, jclass clazz, jlong window) {
    showingWindow = (long) window;
}

void CallbackBridge_pauseGameIfNeed() {
    if (isGrabbing) {
        CallbackBridge_nativeSendKey(GLFW_KEY_ESCAPE, 0, 1, 0);
        CallbackBridge_nativeSendKey(GLFW_KEY_ESCAPE, 0, 0, 0);
    }
}

// UIKit scene state is not automatically propagated to the stub GLFW window.
// On iOS 26/27, keep Minecraft from submitting GPU work while the scene is
// backgrounded by marking its GLFW window unfocused and iconified.
void CallbackBridge_nativeSetWindowFocused(BOOL focused, BOOL iconified) {
    if (!isInputReady || showingWindow == 0) return;
    void *window = (void *)showingWindow;
    safeInvokeWindowFocus(window, focused ? 1 : 0);
    safeInvokeWindowIconify(window, iconified ? 1 : 0);
}

/* Called on app activation, after SDL's own lifecycle handler restored
 * keyboard focus and relative mode. Two things are left behind by the
 * background transition in SDL3 sessions (MC 26.x / RenderPearl):
 *  - SDL's cursor stays at the framebuffer edge from relative-mode gameplay:
 *    the release warp that recentres it is skipped while the window is
 *    MINIMIZED, so Minecraft's resyncMousePosition() (SDL_GetMouseState) and
 *    the GUI cursor keep the clamped edge (bottom-right) and every click
 *    lands there.
 *  - The framebuffer size push is one-shot (aasdl_lastSdlW/H), so if the SDL
 *    window's logical size was left in points (layout RESIZED in point space
 *    or a restore path), Minecraft's Window.width/height stay point-sized
 *    while pointer coordinates arrive in framebuffer pixels, scaling every
 *    GUI coordinate off by the pixel density.
 * Recentre SDL's cursor, keep the launcher cursor in the same space, and
 * force our framebuffer size (RESIZED + PIXEL_SIZE_CHANGED) through. */
void CallbackBridge_repairGameInputAfterForeground(void) {
    if (!aasdl_available() || aasdl_winID == 0) return;
    if (windowWidth <= 0 || windowHeight <= 0) return;
    void *win = aasdl_sdlWindow();
    if (!win) return;

    static void (*warpMouseInWindow)(void *, float, float);
    if (!warpMouseInWindow) {
        warpMouseInWindow = (void (*)(void *, float, float)) dlsym(RTLD_DEFAULT, "SDL_WarpMouseInWindow");
    }
    const double centerX = windowWidth * 0.5;
    const double centerY = windowHeight * 0.5;
    if (warpMouseInWindow) {
        warpMouseInWindow(win, (float)centerX, (float)centerY);
    }
    if (isGrabbing && physicalWidth > 0 && physicalHeight > 0) {
        cursorX = physicalWidth * 0.5;
        cursorY = physicalHeight * 0.5;
        cLastX = cursorX;
        cLastY = cursorY;
    } else {
        cursorX = centerX;
        cursorY = centerY;
    }

    aasdl_lastSdlW = -1;
    aasdl_lastSdlH = -1;
    CallbackBridge_nativeSendScreenSize(windowWidth, windowHeight);
    NSLog(@"[InputDiag] resume repair win=%u window=%dx%d grabbing=%d cursor=(%.1f,%.1f)",
          aasdl_winID, windowWidth, windowHeight, isGrabbing, cursorX, cursorY);
}

/* WITCH_PERF=1 opt-in probe: every 10 s it prints one [PerfProbe] line with
 * the launcher main-thread frame rate (CADisplayLink ticks vs the display's
 * refresh), how late ticks fired on average (main-thread stalls), and the
 * process memory footprint. Off by default, zero cost when the env var is
 * unset, so normal play is unaffected. Used to measure in-game lag with
 * real numbers instead of guesses. */
@implementation AASDLPerfProbe {
    CADisplayLink *_link;
    int _ticks;
    double _bucketStart;
    double _skewSum;
    int _skewCount;
}

+ (void)maybeStart {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *on = getenv("WITCH_PERF");
        if (!on || !*on) return;
        AASDLPerfProbe *probe = [[AASDLPerfProbe alloc] init];
        probe->_link = [CADisplayLink displayLinkWithTarget:probe selector:@selector(tick:)];
        probe->_link.preferredFramesPerSecond = 0; // native refresh rate
        [probe->_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        NSLog(@"[PerfProbe] enabled (WITCH_PERF=%s) refreshHz=%ld", on,
              (long) probe->_link.preferredFramesPerSecond);
    });
}

- (void)tick:(CADisplayLink *)link {
    if (_ticks == 0) {
        _bucketStart = CACurrentMediaTime();
    }
    _ticks++;
    if (link.targetTimestamp > 0) {
        double skew = link.timestamp - link.targetTimestamp;
        if (skew > 0) {
            _skewSum += skew;
            _skewCount++;
        }
    }
    if (CACurrentMediaTime() - _bucketStart >= 10.0) {
        double span = CACurrentMediaTime() - _bucketStart;
        task_vm_info_data_t vm;
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t) &vm, &count);
        double resMB = (kr == KERN_SUCCESS) ? (double) vm.resident_size / 1048576.0 : -1.0;
        double availMB = (double) os_proc_available_memory() / 1048576.0;
        NSLog(@"[PerfProbe] fps=%.1f/%ld skew=%.1fms res=%.0fMB avail=%.0fMB",
              _ticks / span, (long) link.preferredFramesPerSecond,
              _skewCount > 0 ? _skewSum / _skewCount * 1000.0 : 0.0,
              resMB, availMB);
        _ticks = 0;
        _skewSum = 0.0;
        _skewCount = 0;
    }
}

@end
