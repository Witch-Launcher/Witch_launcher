package net.kdt.patchjna;

import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Semaphore;

/**
 * Makes the Forge 1.12 splash animate on GL4ES without a second GL thread.
 *
 * GL4ES keeps a single global state (render lists, texture bookkeeping) and is
 * not thread safe. Forge's SplashProgress normally renders on a dedicated
 * thread while the client thread uploads textures and compiles shaders, which
 * corrupts GL4ES. The old workaround rendered exactly one frame and froze.
 *
 * This class instead runs every splash frame on the client thread with the
 * main drawable current. The first frame runs inside SplashProgress.start()
 * (which is redirected here); later frames are driven by ProgressManager:
 * push/pop/step are patched to call afterProgress(), which renders a frame
 * (throttled) with the progress bar state that was just updated. Because it is
 * all one thread and one context, GL4ES never sees concurrent access.
 *
 * The run() bytecode is also patched so its texture/font setup is cached
 * (initFontTexture/initLogoTexture/initForgeTexture/initFontRenderer) and its
 * trailing clearGL() is replaced by endFrame(): the first call performs the
 * normal handoff, later calls leave the context current and SplashGl restores
 * the mod loader's GL state around the frame.
 */
public final class SplashSync {

    private static final int SAMPLE_PERIOD_MS = 30000;
    private static final int STALL_SAMPLES = 4;
    private static final int MAX_DUMPS = 3;
    private static final int GUARANTEED_DUMP_AT_MS = 360000;
    private static final long FRAME_INTERVAL_NANOS = 100L * 1000L * 1000L;

    private static volatile ClassLoader gameLoader;
    private static volatile Class<?> splashClass;
    private static volatile Field doneField;
    private static volatile Thread clientThread;
    private static volatile Thread splashThreadRef;

    private static volatile boolean runPatched;
    private static volatile boolean endFramePatched;
    private static volatile boolean setupCached;
    private static volatile boolean active;
    private static volatile boolean rendering;
    private static volatile boolean firstEndFrame = true;
    private static volatile long lastFrameNanos;

    private static Method displayGetDrawable;
    private static Method drawableMakeCurrent;
    private static Object splashLock;
    private static Method lockUnlock;
    private static Method lockIsHeld;
    private static Field mutexField;

    private static volatile boolean watchdogStarted;

    private SplashSync() {
    }

    /* ------------------------------------------------------------------ */
    /* Called from the patched SplashProgress.start() instead of start().  */
    /* ------------------------------------------------------------------ */

    public static void runSplash(Thread splashThread) {
        ClassLoader cl = splashThread.getContextClassLoader();
        if (cl == null) cl = ClassLoader.getSystemClassLoader();
        gameLoader = cl;
        splashThreadRef = splashThread;
        clientThread = Thread.currentThread();

        try {
            splashClass = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, cl);
            doneField = splashClass.getDeclaredField("done");
            doneField.setAccessible(true);
        } catch (Throwable t) {
            System.out.println("[SplashSync] splash class lookup failed: " + t);
            return;
        }

        resolveSplashLock();

        boolean nativeSplash = "1".equals(System.getenv("WITCH_LAUNCH_SPLASH_ACTIVE"));
        if (nativeSplash && !markSplashDone(cl)) {
            System.out.println("[SplashSync] WARN SplashProgress.done not found; native splash falls back to one frame");
            nativeSplash = false;
        }

        if (!runPatched) {
            System.out.println("[SplashSync] run() loop patch missing; preparing Forge splash without frames");
            if (markSplashDone(cl)) {
                try {
                    splashThread.run();
                } catch (Throwable t) {
                    System.out.println("[SplashSync] splash preparation failed: " + t);
                    t.printStackTrace();
                    markSplashDisabled(cl);
                } finally {
                    forceUnlockSplashLock();
                }
                rebindSharedDrawable(cl);
            } else {
                markSplashDisabled(cl);
            }
            return;
        }

        if (nativeSplash) {
            System.out.println("[SplashSync] native launch splash active: Forge splash prepared without presenting a frame");
            try {
                splashThread.run();
            } catch (Throwable t) {
                System.out.println("[SplashSync] native splash preparation failed: " + t);
                t.printStackTrace();
                markSplashDisabled(cl);
            } finally {
                forceUnlockSplashLock();
            }
            rebindSharedDrawable(cl);
            return;
        }

        try {
            resolveDisplay(cl);
            SplashGl.init(cl);
        } catch (Throwable t) {
            System.out.println("[SplashSync] splash GL/context setup failed: " + t);
            t.printStackTrace();
            markSplashDisabled(cl);
            return;
        }

        try {
            rebindMainDrawable();
            SplashGl.prepareFirstFrame();
            boolean firstOk = renderFrameInternal(true);
            if (firstOk && setupCached && endFramePatched && SplashGl.available()) {
                active = true;
                startWatchdog(splashThread);
                System.out.println("[SplashSync] Forge splash animates on the client thread; ProgressManager updates drive frames");
            } else {
                System.out.println("[SplashSync] Forge splash left at one frame (setupCached=" + setupCached
                        + ", endFrame=" + endFramePatched + ", glState=" + SplashGl.available() + ")");
                if (firstOk) {
                    rebindSharedDrawable(cl);
                } else {
                    markSplashDisabled(cl);
                }
            }
        } catch (Throwable t) {
            System.out.println("[SplashSync] multi-frame splash setup failed: " + t);
            t.printStackTrace();
            markSplashDisabled(cl);
        }
    }

    /* ------------------------------------------------------------------ */
    /* Frame driver.                                                      */
    /* ------------------------------------------------------------------ */

    public static void afterProgress(Object handler) {
        renderFrame();
    }

    private static void renderFrame() {
        if (!active) return;
        if (Thread.currentThread() != clientThread) return;
        if (rendering) return;
        long now = System.nanoTime();
        if (now - lastFrameNanos < FRAME_INTERVAL_NANOS) return;
        if (isDoneNow()) {
            active = false;
            return;
        }
        rendering = true;
        try {
            if (!renderFrameInternal(false)) {
                active = false;
            }
        } finally {
            rendering = false;
        }
    }

    private static boolean renderFrameInternal(boolean first) {
        if (splashThreadRef == null) return false;
        try {
            rebindMainDrawable();
        } catch (Throwable t) {
            System.out.println("[SplashSync] could not make the main GL context current: " + t);
            return false;
        }
        SplashGl.State state = null;
        if (!first) {
            state = SplashGl.save();
            if (state == null) {
                active = false;
                System.out.println("[SplashSync] GL state snapshot unavailable; keeping the one-frame splash");
                return false;
            }
        }
        boolean ok = true;
        try {
            splashThreadRef.run();
        } catch (Throwable t) {
            ok = false;
            System.out.println("[SplashSync] splash frame failed: " + t);
            t.printStackTrace();
            forceReleaseMutex();
        } finally {
            try {
                rebindMainDrawable();
            } catch (Throwable t) {
                System.out.println("[SplashSync] could not rebind main GL context: " + t);
            }
            if (state != null && !SplashGl.restore(state)) {
                ok = false;
            }
            forceUnlockSplashLock();
        }
        if (ok) lastFrameNanos = System.nanoTime();
        return ok;
    }

    /**
     * Called by the patched SplashProgress$2.run() in place of its trailing
     * clearGL(). The first call performs Forge's normal context handoff; later
     * calls leave the main context current so renderFrameInternal() can put
     * back the mod loader's GL state.
     */
    public static void endFrame(Object runnable) {
        if (!firstEndFrame) return;
        firstEndFrame = false;
        try {
            Method clear = runnable.getClass().getDeclaredMethod("clearGL");
            clear.setAccessible(true);
            clear.invoke(runnable);
        } catch (Throwable t) {
            System.out.println("[SplashSync] clearGL handoff failed: " + t);
            forceUnlockSplashLock();
        }
    }

    /* ------------------------------------------------------------------ */
    /* Cached splash resources (called from the patched run()).            */
    /* ------------------------------------------------------------------ */

    public static Object initFontTexture(Object loc, Object fallback) {
        return initTexture("fontTexture", loc, fallback, false);
    }

    public static Object initLogoTexture(Object loc, Object fallback, boolean unused) {
        return initTexture("logoTexture", loc, fallback, true);
    }

    public static Object initForgeTexture(Object loc, Object fallback) {
        return initTexture("forgeTexture", loc, fallback, false);
    }

    public static Object initFontRenderer() {
        try {
            Field field = field("fontRenderer");
            Object existing = field.get(null);
            if (existing != null) return existing;
            Class<?> cls = Class.forName("net.minecraftforge.fml.client.SplashProgress$SplashFontRenderer",
                    true, loader());
            Constructor<?> ctor = cls.getDeclaredConstructor();
            ctor.setAccessible(true);
            Object renderer = ctor.newInstance();
            field.set(null, renderer);
            return renderer;
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }

    private static Object initTexture(String name, Object loc, Object fallback, boolean logo) {
        try {
            Field field = field(name);
            Object existing = field.get(null);
            if (existing != null) return existing;
            Class<?> cls = Class.forName("net.minecraftforge.fml.client.SplashProgress$Texture", true, loader());
            Constructor<?> ctor = findConstructor(cls, logo ? 3 : 2);
            Object texture = logo ? ctor.newInstance(loc, fallback, Boolean.FALSE) : ctor.newInstance(loc, fallback);
            field.set(null, texture);
            return texture;
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }

    private static Field field(String name) throws Exception {
        Class<?> splash = splashClass;
        if (splash == null) {
            splash = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, loader());
            splashClass = splash;
        }
        Field f = splash.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static ClassLoader loader() {
        ClassLoader cl = gameLoader;
        return cl != null ? cl : SplashSync.class.getClassLoader();
    }

    private static Constructor<?> findConstructor(Class<?> cls, int params) {
        for (Constructor<?> c : cls.getDeclaredConstructors()) {
            if (c.getParameterTypes().length == params) {
                c.setAccessible(true);
                return c;
            }
        }
        throw new IllegalStateException("no " + params + "-arg constructor on " + cls.getName());
    }

    /* ------------------------------------------------------------------ */
    /* Transformer flags.                                                 */
    /* ------------------------------------------------------------------ */

    public static void setRunPatched(boolean patched) {
        runPatched = patched;
    }

    public static void setEndFramePatched(boolean patched) {
        endFramePatched = patched;
    }

    public static void setSetupCached(boolean cached) {
        setupCached = cached;
    }

    /* ------------------------------------------------------------------ */
    /* Context and lock plumbing.                                         */
    /* ------------------------------------------------------------------ */

    private static void resolveDisplay(ClassLoader cl) throws Exception {
        Class<?> displayClass = Class.forName("org.lwjgl.opengl.Display", true, cl);
        displayGetDrawable = displayClass.getMethod("getDrawable");
        Class<?> drawableClass = Class.forName("org.lwjgl.opengl.Drawable", true, cl);
        drawableMakeCurrent = drawableClass.getMethod("makeCurrent");
    }

    private static void rebindMainDrawable() throws Exception {
        Object drawable = displayGetDrawable.invoke(null);
        drawableMakeCurrent.invoke(drawable);
    }

    private static void rebindSharedDrawable(ClassLoader cl) {
        try {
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
            System.out.println("[SplashSync] client thread rebound to the shared GL context");
        } catch (Throwable t) {
            System.out.println("[SplashSync] could not rebind shared GL context: " + t);
            t.printStackTrace();
        }
    }

    private static void resolveSplashLock() {
        try {
            Field f = splashClass.getDeclaredField("lock");
            f.setAccessible(true);
            splashLock = f.get(null);
            Class<?> lockClass = splashLock.getClass();
            lockUnlock = lockClass.getMethod("unlock");
            lockIsHeld = lockClass.getMethod("isHeldByCurrentThread");
        } catch (Throwable t) {
            System.out.println("[SplashSync] splash lock lookup failed: " + t);
        }
    }

    private static void forceUnlockSplashLock() {
        try {
            if (splashLock != null && lockIsHeld != null && lockUnlock != null
                    && Boolean.TRUE.equals(lockIsHeld.invoke(splashLock))) {
                lockUnlock.invoke(splashLock);
            }
        } catch (Throwable t) {
            System.out.println("[SplashSync] splash lock unlock failed: " + t);
        }
    }

    private static void forceReleaseMutex() {
        try {
            if (mutexField == null) {
                mutexField = splashClass.getDeclaredField("mutex");
                mutexField.setAccessible(true);
            }
            Object mutex = mutexField.get(null);
            if (mutex instanceof Semaphore) {
                Semaphore sem = (Semaphore) mutex;
                if (sem.availablePermits() == 0) {
                    sem.release();
                    System.out.println("[SplashSync] released Forge splash mutex after frame failure");
                }
            }
        } catch (Throwable ignored) {
        }
    }

    private static boolean isDoneNow() {
        try {
            return doneField != null && doneField.getBoolean(null);
        } catch (Throwable t) {
            return false;
        }
    }

    /**
     * Stops the Forge splash loop before it runs while the native launch splash
     * owns the screen. run() still executes its one-time setup (textures, font,
     * resize) and Forge's finish() later deletes those textures normally.
     */
    private static boolean markSplashDone(ClassLoader cl) {
        try {
            if (doneField == null) {
                splashClass = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, cl);
                doneField = splashClass.getDeclaredField("done");
                doneField.setAccessible(true);
            }
            doneField.setBoolean(null, true);
            return true;
        } catch (Throwable t) {
            System.out.println("[SplashSync] done flag patch failed: " + t);
            return false;
        }
    }

    /**
     * Forge's finish() dereferences fontTexture/logoTexture/forgeTexture, so if
     * we could not prepare the splash at all we must turn it off or the game
     * crashes on a NullPointerException during loading.
     */
    private static boolean markSplashDisabled(ClassLoader cl) {
        try {
            if (splashClass == null) {
                splashClass = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, cl);
            }
            Field f = splashClass.getDeclaredField("enabled");
            f.setAccessible(true);
            f.setBoolean(null, false);
            System.out.println("[SplashSync] Forge splash disabled; loading continues");
            return true;
        } catch (Throwable t) {
            System.out.println("[SplashSync] could not disable Forge splash: " + t);
            return false;
        }
    }

    /* ------------------------------------------------------------------ */
    /* Loading watchdog (diagnostics only).                               */
    /* ------------------------------------------------------------------ */

    /**
     * The game goes silent for minutes after recipe loading on some packs
     * (RLCraft) while the client thread works under a Full-GC storm. latestlog
     * has no Java stacks, so sample the client thread periodically and dump
     * every thread when its stack stops changing.
     */
    private static void startWatchdog(final Thread splashThread) {
        if (watchdogStarted) return;
        watchdogStarted = true;
        Thread watchdog = new Thread(new Runnable() {
            @Override
            public void run() {
                watchdogLoop(splashThread);
            }
        }, "SplashSync-Watchdog");
        watchdog.setDaemon(true);
        watchdog.setPriority(Thread.MIN_PRIORITY);
        watchdog.start();
        System.out.println("[SplashSync] watchdog armed: sampling Client thread every "
                + (SAMPLE_PERIOD_MS / 1000) + "s, thread dump after "
                + (STALL_SAMPLES * SAMPLE_PERIOD_MS / 1000) + "s without stack change");
    }

    private static void watchdogLoop(Thread splashThread) {
        try {
            ClassLoader cl = splashThread.getContextClassLoader();
            if (cl == null) cl = ClassLoader.getSystemClassLoader();
            Thread.sleep(60000L);
            long startNs = System.nanoTime();
            String lastSignature = null;
            int sameCount = 0;
            int dumps = 0;
            while (true) {
                long elapsedMs = (System.nanoTime() - startNs) / 1000000L;
                boolean done = isDone(cl);
                Thread client = findClientThread();
                String top = "?";
                String signature = null;
                if (client != null) {
                    StackTraceElement[] stack = client.getStackTrace();
                    top = compact(stack, 4);
                    signature = compact(stack, 10);
                }
                Runtime rt = Runtime.getRuntime();
                long usedMb = (rt.totalMemory() - rt.freeMemory()) / 1048576L;
                System.out.println("[SplashSync] watchdog +" + (elapsedMs / 1000L)
                        + "s done=" + done + " heap=" + usedMb + "/"
                        + (rt.totalMemory() / 1048576L) + "/" + (rt.maxMemory() / 1048576L)
                        + "MB client=" + top);
                if (done) {
                    System.out.println("[SplashSync] watchdog: SplashProgress.finish reached, loading handoff complete");
                    return;
                }
                if (signature != null && signature.equals(lastSignature)) {
                    sameCount++;
                } else {
                    sameCount = 0;
                    lastSignature = signature;
                }
                boolean stalled = sameCount >= STALL_SAMPLES;
                boolean guaranteed = elapsedMs >= GUARANTEED_DUMP_AT_MS && dumps == 0;
                if ((stalled || guaranteed) && dumps < MAX_DUMPS) {
                    dumps++;
                    System.out.println("[SplashSync] === thread dump #" + dumps + " at +"
                            + (elapsedMs / 1000L) + "s (stack unchanged for "
                            + (sameCount * SAMPLE_PERIOD_MS / 1000L) + "s, done=" + done + ") ===");
                    dumpAllThreads();
                    System.out.println("[SplashSync] === end thread dump #" + dumps + " ===");
                    sameCount = 0;
                }
                Thread.sleep(SAMPLE_PERIOD_MS);
            }
        } catch (InterruptedException ie) {
            return;
        } catch (Throwable t) {
            System.out.println("[SplashSync] watchdog error: " + t);
        }
    }

    private static boolean isDone(ClassLoader cl) {
        try {
            if (doneField == null) {
                splashClass = Class.forName("net.minecraftforge.fml.client.SplashProgress", false, cl);
                doneField = splashClass.getDeclaredField("done");
                doneField.setAccessible(true);
            }
            return doneField.getBoolean(null);
        } catch (Throwable t) {
            return false;
        }
    }

    private static Thread findClientThread() {
        ThreadGroup root = Thread.currentThread().getThreadGroup();
        while (root != null && root.getParent() != null) root = root.getParent();
        if (root == null) return null;
        Thread[] threads = new Thread[root.activeCount() + 16];
        int count = root.enumerate(threads, true);
        for (int i = 0; i < count; i++) {
            Thread thread = threads[i];
            if (thread != null && "Client thread".equals(thread.getName())) return thread;
        }
        return null;
    }

    private static String compact(StackTraceElement[] stack, int limit) {
        StringBuilder sb = new StringBuilder();
        int n = Math.min(limit, stack.length);
        for (int i = 0; i < n; i++) {
            if (i > 0) sb.append(" <- ");
            StackTraceElement e = stack[i];
            sb.append(e.getClassName()).append('.').append(e.getMethodName())
                    .append(':').append(e.getLineNumber());
        }
        return sb.toString();
    }

    private static void dumpAllThreads() {
        Map<Thread, StackTraceElement[]> all = Thread.getAllStackTraces();
        List<Thread> threads = new ArrayList<Thread>(all.keySet());
        Collections.sort(threads, new java.util.Comparator<Thread>() {
            @Override
            public int compare(Thread a, Thread b) {
                return a.getName().compareTo(b.getName());
            }
        });
        for (Thread thread : threads) {
            System.out.println("[SplashSync] thread \"" + thread.getName() + "\" state="
                    + thread.getState() + " daemon=" + thread.isDaemon());
            StackTraceElement[] stack = all.get(thread);
            if (stack != null) {
                for (StackTraceElement e : stack) {
                    System.out.println("[SplashSync]     at " + e);
                }
            }
        }
    }
}
