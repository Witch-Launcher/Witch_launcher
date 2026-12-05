package net.kdt.patchjna;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.lang.instrument.ClassFileTransformer;
import java.security.ProtectionDomain;

/**
 * Restores the LWJGLX SharedDrawable.makeCurrent() body, which is stubbed out
 * in Pojav's LWJGL2 compatibility layer. Forge 1.12 starts its splash screen by
 * making a shared drawable current on the client thread while the splash thread
 * renders with the main context. With the stub the client thread has no GL
 * context while mods load, so ANGLE's glCheckFramebufferStatus returns 0 and
 * mods that create framebuffers during init crash.
 *
 * The bridge gives the shared context its own pbuffer surface (see
 * Natives/ctxbridges/gl_bridge.m), because ANGLE only allows a surface to be
 * current on one thread and the splash thread owns the window surface.
 */
final class SharedDrawableTransformer implements ClassFileTransformer {

    private static final String CLASS_NAME = "org/lwjgl/opengl/SharedDrawable";
    private static final String PATCH_PATH = "/patched/org/lwjgl/opengl/SharedDrawable.class";
    private static final byte[] PATCH = read(PATCH_PATH);

    public byte[] transform(ClassLoader loader, String className, Class<?> classBeingRedefined,
                            ProtectionDomain protectionDomain, byte[] classfileBuffer) {
        if (!CLASS_NAME.equals(className)) {
            return null;
        }
        if (PATCH == null) {
            System.out.println("[SharedDrawable] missing patch resource, keeping stub makeCurrent()");
            return null;
        }
        System.out.println("[SharedDrawable] restored makeCurrent() for shared GL context");
        return PATCH;
    }

    private static byte[] read(String path) {
        InputStream in = null;
        try {
            in = SharedDrawableTransformer.class.getResourceAsStream(path);
            if (in == null) {
                return null;
            }
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            int count;
            while ((count = in.read(buffer)) != -1) {
                out.write(buffer, 0, count);
            }
            return out.toByteArray();
        } catch (Throwable t) {
            System.out.println("[SharedDrawable] failed to read " + path + ": " + t);
            return null;
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }
}
