package net.kdt.patchjna;

import java.lang.reflect.Field;

/**
 * Runs the Forge 1.12 splash "thread" synchronously on the client thread.
 *
 * GL4ES keeps a single global state (render lists, texture bookkeeping) and is
 * not thread safe. Forge's SplashProgress renders on a dedicated thread while
 * the client thread also uploads textures and compiles shaders, which corrupts
 * GL4ES' heap. Instead we run one splash frame synchronously inside
 * SplashProgress.start(), then put back the shared drawable that Forge expects
 * to be current on the client thread while mods load.
 *
 * run() itself makes the main drawable current (setGL), so the frame we render
 * goes to the real window and Display.update() presents it. Afterwards clearGL
 * releases that context; we then rebind SplashProgress.d (the shared drawable
 * created just before start() spawned its thread) so the rest of the loading
 * phase - texture uploads on this same thread - keeps working exactly as
 * Forge intends. finish() later releases d and makes the main drawable current
 * again.
 */
public final class SplashSync {

    private SplashSync() {
    }

    public static void runSplash(Thread splashThread) {
        try {
            splashThread.run();
        } catch (Throwable t) {
            System.out.println("[SplashSync] synchronous splash frame failed: " + t);
            t.printStackTrace();
        }
        try {
            ClassLoader cl = splashThread.getContextClassLoader();
            if (cl == null) cl = ClassLoader.getSystemClassLoader();

            Object drawable = null;
            try {
                Class<?> splash = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, cl);
                Field field = splash.getDeclaredField("d");
                field.setAccessible(true);
                drawable = field.get(null);
            } catch (Throwable t) {
                System.out.println("[SplashSync] shared drawable lookup failed, falling back to main drawable: " + t);
            }

            Class<?> drawableClass = Class.forName("org.lwjgl.opengl.Drawable", true, cl);
            if (drawable == null) {
                Class<?> displayClass = Class.forName("org.lwjgl.opengl.Display", true, cl);
                drawable = displayClass.getMethod("getDrawable").invoke(null);
            }
            drawableClass.getMethod("makeCurrent").invoke(drawable);
            System.out.println("[SplashSync] splash frame presented synchronously; shared GL context rebound");
        } catch (Throwable t) {
            System.out.println("[SplashSync] could not rebind shared GL context: " + t);
            t.printStackTrace();
        }
    }
}
