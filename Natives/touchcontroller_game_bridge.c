/*
 * TouchController iOS Game JNI Bridge
 *
 * JNI stubs for the game-side transport
 * (top.fifthlight.touchcontroller.common.platform.ios.Transport).
 *
 * These MUST stay inside the main executable (AngelAuraAmethyst): the game
 * runs in the Knot classloader, which is the only classloader that
 * System.load()s the executable (from LWJGL's Library.<clinit>). The
 * launcher-side JNI lives in libTouchControllerBridge.dylib instead, so the
 * two native libraries are registered with the two classloaders respectively
 * and never collide with "already loaded in another classloader".
 */

#include <jni.h>
#include <stdio.h>
#include <string.h>

#include "touchcontroller_launcher.h"

// Diagnostic logging (disabled): used to write to process stderr, which the
// launcher captures into the JVM log file alongside Java output.
#define TCG_LOG(...) do {} while (0)

#define GAME_MAX_MESSAGE_SIZE 255

static void game_throw_exception(JNIEnv* env, const char* msg) {
    (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/Exception"), msg);
}

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(JNIEnv* env, jclass clazz, jbyteArray buffer);

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII(JNIEnv* env, jclass clazz, jbyteArray buffer, jint off, jint len);

JNIEXPORT jlong JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_new__Ljava_lang_String_2J(JNIEnv* env, jclass clazz, jstring name);

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_init(JNIEnv* env, jclass clazz);

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__J_3BI(JNIEnv* env, jclass clazz, jlong handle, jbyteArray buffer);

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__J_3BII(JNIEnv* env, jclass clazz, jlong handle, jbyteArray buffer, jint off, jint len);

// Spec-correct JNI mangling aliases. The JVM derives the looked-up symbol
// from the method's argument types only ("__" + mangled args, no return
// type), and non-overloaded methods get no suffix at all, e.g.:
//   new(String)J       -> Transport_new
//   receive(J,[B)I     -> Transport_receive__J_3B
//   receive([B)I       -> Transport_receive__3B
//   send(J,[B,I,I)V    -> Transport_send__J_3BII
//   send([B,I,I)V      -> Transport_send__3BII
//   init()V            -> Transport_init
// Export both spellings so whichever name the JVM looks up resolves.

JNIEXPORT jlong JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_new(JNIEnv* env, jclass clazz, jstring name) {
    return Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_new__Ljava_lang_String_2J(env, clazz, name);
}

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__J_3B(JNIEnv* env, jclass clazz, jlong handle, jbyteArray buffer) {
    return Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(env, clazz, buffer);
}

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3B(JNIEnv* env, jclass clazz, jbyteArray buffer) {
    return Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(env, clazz, buffer);
}

// Short (unmangled) spellings, used when the class declares a single
// receive/send overload (the JVM drops the signature suffix in that case).
JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive(JNIEnv* env, jclass clazz, jbyteArray buffer) {
    return Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(env, clazz, buffer);
}

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send(JNIEnv* env, jclass clazz, jbyteArray buffer, jint off, jint len) {
    Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII(env, clazz, buffer, off, len);
}

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_init(JNIEnv* env, jclass clazz) {
    if (touchcontroller_queue_ensure() != 0) {
        game_throw_exception(env, "Failed to initialize queue");
    }
}

// Newer mod versions (0.3.1-alpha13+) use handle-based JNI:
//   Transport.new(String):long
//   Transport.receive(long, byte[]):int
//   Transport.send(long, byte[], int, int)
// The handle is opaque; the queue itself is process-global, so we just
// return a non-zero sentinel once the queue is ready.

JNIEXPORT jlong JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_new__Ljava_lang_String_2J(JNIEnv* env, jclass clazz, jstring name) {
    return touchcontroller_queue_ensure() == 0 ? (jlong)1 : 0;
}

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__J_3BI(JNIEnv* env, jclass clazz, jlong handle, jbyteArray buffer) {
    return Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(env, clazz, buffer);
}

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__J_3BII(JNIEnv* env, jclass clazz, jlong handle, jbyteArray buffer, jint off, jint len) {
    Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII(env, clazz, buffer, off, len);
}

JNIEXPORT jint JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI(JNIEnv* env, jclass clazz, jbyteArray buffer) {
    if (buffer == NULL) {
        game_throw_exception(env, "Buffer is null");
        return 0;
    }

    jsize arrayLen = (*env)->GetArrayLength(env, buffer);
    jbyte* data = (*env)->GetByteArrayElements(env, buffer, NULL);
    if (data == NULL) return -1;

    int result = touchcontroller_ios_receive(data, (size_t)arrayLen);
    if (result < 0) {
        (*env)->ReleaseByteArrayElements(env, buffer, data, 0);
        game_throw_exception(env, "Queue not initialized");
        return 0;
    }
    (*env)->ReleaseByteArrayElements(env, buffer, data, 0);
    return result;
}

JNIEXPORT void JNICALL
Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII(JNIEnv* env, jclass clazz, jbyteArray buffer, jint off, jint len) {
    if (buffer == NULL) {
        game_throw_exception(env, "Buffer is null");
        return;
    }
    if (len <= 0 || len > GAME_MAX_MESSAGE_SIZE) {
        game_throw_exception(env, "Bad message size");
        return;
    }

    jbyte* data = (*env)->GetByteArrayElements(env, buffer, NULL);
    if (data == NULL) return;

int result = touchcontroller_ios_send(data + off, len);
    (*env)->ReleaseByteArrayElements(env, buffer, data, JNI_ABORT);
    if (result != 0) {
        game_throw_exception(env, "Queue not initialized");
    }
}

// Bind Transport's natives explicitly at library load. Relying on the JVM's
// implicit dlsym lookup proved unreliable here: the image maps successfully
// from the mod's <clinit> (System.load), yet the first send() still threw
// UnsatisfiedLinkError. RegisterNatives pins each Method to a function
// pointer in this image, independent of classloader symbol lookups.

#define TRANSPORT_CLASS "top/fifthlight/touchcontroller/common/platform/ios/Transport"

static const JNINativeMethod kTransportMethodsAll[] = {
    {"new",     "(Ljava/lang/String;)J", (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_new__Ljava_lang_String_2J},
    {"receive", "(J[B)I",                (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__J_3BI},
    {"send",    "(J[BII)V",              (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__J_3BII},
    {"init",    "()V",                   (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_init},
    {"receive", "([B)I",                 (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI},
    {"send",    "([BII)V",               (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII},
};

// Unpatched upstream Transport only declares init/receive/send.
static const JNINativeMethod kTransportMethodsLegacy[] = {
    {"init",    "()V",                   (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_init},
    {"receive", "([B)I",                 (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_receive__3BI},
    {"send",    "([BII)V",               (void*)Java_top_fifthlight_touchcontroller_common_platform_ios_Transport_send__3BII},
};

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* reserved) {
    JNIEnv* env = NULL;
    if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_8) != JNI_OK) return JNI_ERR;

    jclass cls = (*env)->FindClass(env, TRANSPORT_CLASS);
    if (cls == NULL) {
        (*env)->ExceptionClear(env);
        return JNI_VERSION_1_8;
    }
    jint rc = (*env)->RegisterNatives(env, cls, kTransportMethodsAll,
        (jint)(sizeof(kTransportMethodsAll) / sizeof(kTransportMethodsAll[0])));
    if (rc != JNI_OK) {
        (*env)->ExceptionClear(env);
        rc = (*env)->RegisterNatives(env, cls, kTransportMethodsLegacy,
            (jint)(sizeof(kTransportMethodsLegacy) / sizeof(kTransportMethodsLegacy[0])));
        if (rc != JNI_OK) (*env)->ExceptionClear(env);
    }
    (*env)->DeleteLocalRef(env, cls);
    fprintf(stderr, "[TCG] JNI_OnLoad registered Transport natives rc=%d\n", (int)rc);
    return JNI_VERSION_1_8;
}
