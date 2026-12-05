package net.kdt.patchjna;

import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;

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

    private static final int SAMPLE_PERIOD_MS = 30000;
    private static final int STALL_SAMPLES = 4;
    private static final int MAX_DUMPS = 3;
    private static final int GUARANTEED_DUMP_AT_MS = 360000;

    private static volatile boolean watchdogStarted;
    private static volatile Field doneField;
    private static volatile Class<?> splashClass;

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
        startWatchdog(splashThread);
    }

    /**
     * Diagnostic only: the game goes silent for minutes after recipe loading on
     * some packs (RLCraft) while the client thread works under a Full-GC storm.
     * latestlog has no Java stacks, so sample the client thread periodically
     * and dump every thread when its stack stops changing.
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
