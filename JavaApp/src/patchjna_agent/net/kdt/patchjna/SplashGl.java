package net.kdt.patchjna;

import java.lang.reflect.Method;

/**
 * Saves and restores the client thread's OpenGL state around a synchronous
 * Forge splash frame.
 *
 * The 1.12 splash normally renders on its own thread with its own context, so
 * its raw GL calls never touch the state that the client thread (and
 * GlStateManager's cache) is using while mods load. We render the splash on
 * the client thread instead, so every frame must put back the state the mod
 * loader had before the frame.
 *
 * The critical pieces that glPushAttrib(GL_ALL_ATTRIB_BITS) does not cover are
 * handled explicitly: the matrix stacks, the current program, the active
 * texture unit and its 2D binding, and the framebuffer binding (GL4ES keeps
 * its own FBO names, so GL_DRAW_FRAMEBUFFER_BINDING / GL_FRAMEBUFFER_BINDING is
 * queried through GL4ES, which returns the name the game knows).
 */
final class SplashGl {

    private static final int GL_TEXTURE_2D = 0x0DE1;
    private static final int GL_FRAMEBUFFER = 0x8D40;
    private static final int GL_FRAMEBUFFER_BINDING = 0x8CA6;
    private static final int GL_CURRENT_PROGRAM = 0x8B8D;
    private static final int GL_ACTIVE_TEXTURE = 0x84E0;
    private static final int GL_TEXTURE0 = 0x84C0;
    private static final int GL_TEXTURE_BINDING_2D = 0x8069;
    private static final int GL_MATRIX_MODE = 0x0BA0;
    private static final int GL_PROJECTION = 0x1701;
    private static final int GL_MODELVIEW = 0x1700;
    private static final int GL_TEXTURE = 0x1702;
    private static final int GL_ALL_ATTRIB_BITS = -1;

    private static Method pushAttrib;
    private static Method popAttrib;
    private static Method matrixMode;
    private static Method pushMatrix;
    private static Method popMatrix;
    private static Method getInteger;
    private static Method bindTexture;
    private static Method activeTexture;
    private static Method useProgram;
    private static Method bindFramebuffer;
    private static volatile boolean available;

    private SplashGl() {
    }

    static void init(ClassLoader cl) {
        try {
            Class<?> gl11 = Class.forName("org.lwjgl.opengl.GL11", true, cl);
            Class<?> gl13 = Class.forName("org.lwjgl.opengl.GL13", true, cl);
            Class<?> gl20 = Class.forName("org.lwjgl.opengl.GL20", true, cl);
            Class<?> gl30 = Class.forName("org.lwjgl.opengl.GL30", true, cl);
            pushAttrib = gl11.getMethod("glPushAttrib", int.class);
            popAttrib = gl11.getMethod("glPopAttrib");
            matrixMode = gl11.getMethod("glMatrixMode", int.class);
            pushMatrix = gl11.getMethod("glPushMatrix");
            popMatrix = gl11.getMethod("glPopMatrix");
            getInteger = gl11.getMethod("glGetInteger", int.class);
            bindTexture = gl11.getMethod("glBindTexture", int.class, int.class);
            activeTexture = gl13.getMethod("glActiveTexture", int.class);
            useProgram = gl20.getMethod("glUseProgram", int.class);
            bindFramebuffer = gl30.getMethod("glBindFramebuffer", int.class, int.class);
            available = true;
            System.out.println("[SplashSync] GL state snapshot ready for multi-frame splash");
        } catch (Throwable t) {
            available = false;
            System.out.println("[SplashSync] GL state snapshot unavailable: " + t);
        }
    }

    static boolean available() {
        return available;
    }

    /** Bind the window framebuffer before the very first frame. */
    static void prepareFirstFrame() {
        if (!available) return;
        try {
            activeTexture.invoke(null, GL_TEXTURE0);
            bindFramebuffer.invoke(null, GL_FRAMEBUFFER, 0);
        } catch (Throwable t) {
            available = false;
            System.out.println("[SplashSync] could not prepare first splash frame: " + t);
        }
    }

    static State save() {
        if (!available) return null;
        try {
            State s = new State();
            s.framebuffer = get(GL_FRAMEBUFFER_BINDING);
            s.program = get(GL_CURRENT_PROGRAM);
            s.activeTexture = get(GL_ACTIVE_TEXTURE);
            s.matrixMode = get(GL_MATRIX_MODE);
            activeTexture.invoke(null, GL_TEXTURE0);
            s.texture0 = get(GL_TEXTURE_BINDING_2D);
            s.textureActive = s.texture0;
            if (s.activeTexture != GL_TEXTURE0) {
                activeTexture.invoke(null, s.activeTexture);
                s.textureActive = get(GL_TEXTURE_BINDING_2D);
                activeTexture.invoke(null, GL_TEXTURE0);
            }
            pushAttrib.invoke(null, GL_ALL_ATTRIB_BITS);
            matrixMode.invoke(null, GL_PROJECTION);
            pushMatrix.invoke(null);
            matrixMode.invoke(null, GL_MODELVIEW);
            pushMatrix.invoke(null);
            matrixMode.invoke(null, GL_TEXTURE);
            pushMatrix.invoke(null);
            activeTexture.invoke(null, GL_TEXTURE0);
            bindFramebuffer.invoke(null, GL_FRAMEBUFFER, 0);
            return s;
        } catch (Throwable t) {
            available = false;
            System.out.println("[SplashSync] GL state snapshot failed: " + t);
            return null;
        }
    }

    static boolean restore(State s) {
        if (s == null || !available) return false;
        try {
            activeTexture.invoke(null, GL_TEXTURE0);
            matrixMode.invoke(null, GL_TEXTURE);
            popMatrix.invoke(null);
            matrixMode.invoke(null, GL_MODELVIEW);
            popMatrix.invoke(null);
            matrixMode.invoke(null, GL_PROJECTION);
            popMatrix.invoke(null);
            popAttrib.invoke(null);
            matrixMode.invoke(null, s.matrixMode);
            activeTexture.invoke(null, GL_TEXTURE0);
            bindTexture.invoke(null, GL_TEXTURE_2D, s.texture0);
            if (s.activeTexture != GL_TEXTURE0) {
                activeTexture.invoke(null, s.activeTexture);
                bindTexture.invoke(null, GL_TEXTURE_2D, s.textureActive);
            }
            activeTexture.invoke(null, s.activeTexture);
            useProgram.invoke(null, s.program);
            bindFramebuffer.invoke(null, GL_FRAMEBUFFER, s.framebuffer);
            return true;
        } catch (Throwable t) {
            available = false;
            System.out.println("[SplashSync] GL state restore failed: " + t);
            return false;
        }
    }

    private static int get(int pname) throws Exception {
        return ((Integer) getInteger.invoke(null, pname)).intValue();
    }

    static final class State {
        int framebuffer;
        int program;
        int activeTexture;
        int matrixMode;
        int texture0;
        int textureActive;
    }
}
