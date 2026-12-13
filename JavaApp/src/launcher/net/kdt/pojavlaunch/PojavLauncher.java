package net.kdt.pojavlaunch;

import java.beans.Beans;
import java.io.*;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.*;
import java.util.concurrent.*;
import java.util.zip.*;

import org.lwjgl.glfw.CallbackBridge;
import org.lwjgl.glfw.GLFW;

import net.kdt.pojavlaunch.uikit.*;
import net.kdt.pojavlaunch.touchcontroller.TouchControllerManager;
import net.kdt.pojavlaunch.utils.*;
import net.kdt.pojavlaunch.value.*;

public class PojavLauncher {
    private static float currProgress, maxProgress;

    public static void main(String[] args) throws Throwable {
        // Skip calling to com.apple.eawt.Application.nativeInitializeApplicationDelegate()
        Beans.setDesignTime(true);
        try {
            // Some places use macOS-specific code, which is unavailable on iOS
            // In this case, try to get it to use Linux-specific code instead.
            com.apple.eawt.Application.getApplication();
            Class clazz = Class.forName("com.apple.eawt.Application");
            Field field = clazz.getDeclaredField("sApplication");
            field.setAccessible(true);
            field.set(null, null);
            sun.font.FontUtilities.isLinux = true;
            System.setProperty("java.util.prefs.PreferencesFactory", "java.util.prefs.FileSystemPreferencesFactory");
        } catch (Throwable th) {
            // Not on JRE8, ignore exception
            //Tools.showError(th);
        }

        // Ensure JNA uses a writable directory with valid code signing support
        String pojavHome = System.getenv("POJAV_HOME");
        if (pojavHome != null) {
            // Native launcher exports the hidden home (POJAV_HOME/.amethyst);
            // fall back to the same layout when built/run standalone.
            String hiddenHome = System.getenv("POJAV_HIDDEN_HOME");
            if (hiddenHome == null || hiddenHome.isEmpty()) {
                hiddenHome = pojavHome + "/.amethyst";
            }
            String jnaTmpDir = hiddenHome + "/jna_tmp";
            new File(jnaTmpDir).mkdirs();
            System.setProperty("jna.tmpdir", jnaTmpDir);
            System.setProperty("jna.nosys", "true");
            // The native launcher sets jna.boot.library.path to Frameworks
            // (signed libjnidispatch). Do not overwrite that with jna_tmp —
            // leftover unsigned extracts there fail dlopen on iOS 26+.
            if (System.getProperty("jna.boot.library.path") == null) {
                System.setProperty("jna.boot.library.path", jnaTmpDir);
            }
        }

        // Create logs directory before any class loading triggers log4j init.
        // Fabric/Forge log4j configs write logs/latest.log relative to user.dir.
        try {
            new File(System.getProperty("user.dir"), "logs").mkdirs();
        } catch (Exception ignored) {}

        // Skip JNA's internal class-initialization that tries to dlopen dyld
        // shared-cache images (non-existent on iOS), preventing spurious
        // UnsatisfiedLinkError during Native.<clinit>
        System.setProperty("jna.nounpack", "true");
        System.setProperty("jna.noclassinit", "true");

        Thread.currentThread().setUncaughtExceptionHandler(new Thread.UncaughtExceptionHandler() {

            public void uncaughtException(Thread t, Throwable th) {
                System.err.println("===== UNCAUGHT EXCEPTION on thread: " + t.getName() + " =====");
                th.printStackTrace();
                System.err.println("===== END UNCAUGHT EXCEPTION =====");
                System.err.flush();
                System.out.flush();
                try { Thread.sleep(500); } catch (InterruptedException e) {}
                System.exit(1);
            }
        });

        try {
            // Try to initialize Caciocavallo17
            Class.forName("com.github.caciocavallosilano.cacio.ctc.CTCPreloadClassLoader");
        } catch (ClassNotFoundException e) {}

        // CTCPreloadClassLoader's static initializer clears the AWT
        // SurfaceManagerFactory, so it has to be (re)installed afterwards or
        // every Swing repaint fails with "No SurfaceManagerFactory set." and
        // windows (e.g. the jar/mod installer) stay black.
        net.kdt.pojavlaunch.cacioinitagent.CacioInitAgent.install();

        startMemoryProbe();

        String runJar = System.getProperty("pojav.runJar");
        if (runJar != null) {
            // Forge/NeoForge installers: run headless with --installClient into the
            // game directory (POJAV_GAME_DIR), which the ObjC side passes as
            // -Dpojav.installDir=... when launching the installer jar.
            String installDir = System.getProperty("pojav.installDir");
            String[] jarArgs = (installDir != null && !installDir.isEmpty())
                ? new String[]{"--installClient", installDir}
                : new String[0];
            // The ObjC installer progress UI writes a marker file to cancel the
            // install; halt the JVM as soon as it appears (installers write their
            // output synchronously, so a halt here is safe).
            String cancelFile = System.getProperty("pojav.cancelFile");
            if (cancelFile != null && !cancelFile.isEmpty()) {
                final File cancelMarker = new File(cancelFile);
                Thread cancelWatcher = new Thread(() -> {
                    try {
                        while (!cancelMarker.exists()) {
                            Thread.sleep(400);
                        }
                        System.out.println("[Launcher] Install cancelled by user, stopping JVM");
                        System.out.flush();
                        Runtime.getRuntime().halt(130);
                    } catch (InterruptedException e) {
                        // watcher stopped
                    }
                }, "pojav-install-cancel-watcher");
                cancelWatcher.setDaemon(true);
                cancelWatcher.start();
            }
            // Legacy Forge installers (<= 1.12.2) reject --installClient; run
            // their client install headlessly instead of invoking main().
            if (installDir != null && !installDir.isEmpty() && isLegacyForgeInstaller(runJar)) {
                boolean ok;
                try {
                    ok = runLegacyForgeClientInstall(installDir);
                } catch (Throwable t) {
                    System.err.println("[JarLauncher] Legacy Forge headless install failed: " + t);
                    t.printStackTrace();
                    ok = false;
                }
                System.out.println(ok
                    ? "[JarLauncher] Legacy Forge client install succeeded"
                    : "[JarLauncher] Legacy Forge client install failed");
                System.out.flush();
                System.err.flush();
                System.exit(ok ? 0 : 1);
                return;
            }
            UIKit.callback_JavaGUIViewController_launchJarFile(runJar, jarArgs);
        } else {
            try {
                launchMinecraft(args);
            } catch (Throwable th) {
                System.err.println("===== FATAL ERROR in launchMinecraft =====");
                th.printStackTrace();
                System.err.println("===== END FATAL ERROR =====");
                System.exit(1);
            }
        }
    }

    // Legacy Forge installers (<= 1.12.2, before the 1.13 installer rewrite) do
    // not understand --installClient: their SimpleInstaller only accepts
    // --installServer/--extract/--help/--offline and otherwise opens the Swing
    // GUI, so passing --installClient dies with UnrecognizedOptionException.
    // Detect that shape (InstallerAction present, but no "installClient" option
    // string in SimpleInstaller) and run the GUI client's headless equivalent
    // directly via InstallerAction.CLIENT.run(installDir, predicate).
    private static boolean isLegacyForgeInstaller(String jarPath) {
        try (ZipFile zip = new ZipFile(jarPath)) {
            if (zip.getEntry("net/minecraftforge/installer/InstallerAction.class") == null) return false;
            ZipEntry mainEntry = zip.getEntry("net/minecraftforge/installer/SimpleInstaller.class");
            if (mainEntry == null) return false;
            byte[] mainClass = readZipEntry(zip, mainEntry);
            if (mainClass == null) return false;
            return !new String(mainClass, StandardCharsets.ISO_8859_1).contains("installClient");
        } catch (Exception e) {
            System.out.println("[JarLauncher] legacy Forge detection failed for " + jarPath + ": " + e);
            return false;
        }
    }

    private static boolean runLegacyForgeClientInstall(String installDirStr) throws Throwable {
        File installDir = new File(installDirStr);
        installDir.mkdirs();
        // Legacy ClientInstall refuses to run (Swing dialog) unless a launcher
        // profile file exists, and finishes by injecting a "forge" profile into
        // it. The Witch game dir normally has none, so drop a minimal stub -
        // but never clobber an existing profiles file.
        File profilesFile = new File(installDir, "launcher_profiles.json");
        if (!profilesFile.exists()) {
            System.out.println("[JarLauncher] Creating stub launcher_profiles.json in " + installDir.getAbsolutePath());
            Files.write(profilesFile.toPath(), "{\"profiles\":{}}".getBytes(StandardCharsets.UTF_8));
        }
        ClassLoader cl = ClassLoader.getSystemClassLoader();
        // Mirror SimpleInstaller.main: the FixSSL fixup helps Java 8 reach the
        // download mirrors. Package-private class, so invoke reflectively and
        // treat any failure as non-fatal.
        try {
            Class<?> fixSsl = Class.forName("net.minecraftforge.installer.FixSSL", true, cl);
            Method fixup = fixSsl.getDeclaredMethod("fixup", java.util.function.Consumer.class);
            fixup.setAccessible(true);
            fixup.invoke(null, (java.util.function.Consumer<String>) msg -> System.out.println("[FixSSL] " + msg));
        } catch (Throwable t) {
            System.out.println("[JarLauncher] FixSSL fixup skipped: " + t.getMessage());
        }
        // Same flag the installer's own --installServer path sets: stdout
        // monitor instead of the Swing progress frame.
        try {
            Class.forName("net.minecraftforge.installer.ServerInstall", true, cl)
                .getField("headless").setBoolean(null, true);
        } catch (Throwable ignored) {}
        // Initialise VersionInfo from the installer's install_profile.json
        // (mirrors SimpleInstaller.handleOptions) and log the target profile.
        Class<?> versionInfo = Class.forName("net.minecraftforge.installer.VersionInfo", true, cl);
        Object targetId = versionInfo.getMethod("getVersionTarget").invoke(null);
        System.out.println("[JarLauncher] Legacy Forge installer target " + targetId + " -> " + installDir.getAbsolutePath());
        Class<?> actionClass = Class.forName("net.minecraftforge.installer.InstallerAction", true, cl);
        Object clientAction = actionClass.getField("CLIENT").get(null);
        // The predicate only gates *optional* libraries (required clientreq
        // libraries are always downloaded), so select none of them: installers
        // of this era corrupt the written profile when appending an optional
        // library entry (their name-line println has a ternary precedence bug
        // and emits a bare ","), leaving an unparseable version JSON. A Proxy
        // is used because Predicates.alwaysFalse() does not exist in the
        // Guava 14 copy bundled with these installers.
        Class<?> predicateClass = Class.forName("com.google.common.base.Predicate", true, cl);
        Object noOptionals = Proxy.newProxyInstance(cl, new Class<?>[]{predicateClass},
            (proxy, method, methodArgs) -> {
                if (method.getName().equals("apply")) return Boolean.FALSE;
                if (method.getName().equals("toString")) return "pojav-no-optionals";
                if (method.getName().equals("hashCode")) return System.identityHashCode(proxy);
                if (method.getName().equals("equals")) return methodArgs != null && methodArgs.length > 0 && proxy == methodArgs[0];
                return null;
            });
        Method run = null;
        for (Method m : actionClass.getMethods()) {
            if (m.getName().equals("run") && m.getParameterCount() == 2) { run = m; break; }
        }
        if (run == null) throw new NoSuchMethodException("InstallerAction.run(File, Predicate)");
        Object result;
        try {
            result = run.invoke(clientAction, installDir, noOptionals);
        } catch (InvocationTargetException e) {
            throw e.getCause() != null ? e.getCause() : e;
        }
        boolean success = Boolean.TRUE.equals(result);
        if (success && targetId != null) repairLegacyVersionJson(installDir, String.valueOf(targetId));
        return success;
    }

    // Safety net for the appended-library corruption described above (e.g.
    // appended transform entries, which the predicate cannot gate): if the
    // written version JSON contains malformed "{, \"url\": ...}" entries,
    // drop them and rewrite the file. Deliberately Gson-free: the installer
    // jar bundles its own old Gson, which may shadow the launcher's copy on
    // the shared classpath and lack current APIs.
    private static void repairLegacyVersionJson(File installDir, String targetId) {
        File jsonFile = new File(installDir, "versions/" + targetId + "/" + targetId + ".json");
        if (!jsonFile.isFile()) return;
        try {
            String text = new String(Files.readAllBytes(jsonFile.toPath()), StandardCharsets.UTF_8);
            String fixed = text.replaceAll("(?s),\\s*\\{\\s*,\\s*\"url\"\\s*:\\s*\"[^\"]*\"\\s*\\}", "");
            fixed = fixed.replaceAll("(?s)\\{\\s*,\\s*\"url\"\\s*:\\s*\"[^\"]*\"\\s*\\}", "{}");
            if (!fixed.equals(text)) {
                Files.write(jsonFile.toPath(), fixed.getBytes(StandardCharsets.UTF_8));
                System.out.println("[JarLauncher] Repaired malformed appended library entries in " + jsonFile.getAbsolutePath());
            }
        } catch (Throwable e) {
            System.err.println("[JarLauncher] Could not repair legacy Forge profile " + jsonFile.getAbsolutePath() + ": " + e);
        }
    }

    private static String downloadLog4jConfig(JMinecraftVersionList.LoggingConfig logging) {
        if (logging == null || logging.client == null || logging.client.file == null) return null;
        String fileId = logging.client.file.id;
        String fileUrl = logging.client.file.url;
        if (fileId == null) return null;

        // Known bundled configs
        if ("client-1.12.xml".equals(fileId)) {
            return Tools.DIR_BUNDLE + "/log4j-rce-patch-1.12.xml";
        }
        if ("client-1.7.xml".equals(fileId)) {
            return Tools.DIR_BUNDLE + "/log4j-rce-patch-1.7.xml";
        }

        // For unknown config IDs, try to download from the provided URL
        if (fileUrl == null) return null;

        String localPath = Tools.DIR_GAME_NEW + "/log4j/" + fileId;
        File localFile = new File(localPath);
        if (localFile.exists()) {
            return localPath;
        }

        try {
            System.out.println("Downloading log4j config: " + fileId + " from " + fileUrl);
            localFile.getParentFile().mkdirs();
            URL url = new URL(fileUrl);
            try (InputStream in = url.openStream()) {
                Files.copy(in, localFile.toPath(), StandardCopyOption.REPLACE_EXISTING);
            }
            System.out.println("Downloaded log4j config to: " + localPath);
            return localPath;
        } catch (Exception e) {
            System.err.println("Failed to download log4j config: " + fileId + " - " + e.getMessage());
            return null;
        }
    }

    // ============ LWJGL Library-order fix ============
    // The game's LWJGL (Fabric/Knot classloader) fails on JDK 25+ because eager
    // class init during System.load of the native executable initializes
    // org.lwjgl.glfw.GLFW before liblwjgl.dylib is registered: GLFWErrorCallbackI
    // <clinit> -> LibFFI.<clinit> -> FFI_TYPE_DOUBLE() throws UnsatisfiedLinkError
    // ("Could not initialize class org.lwjgl.glfw.GLFW"). Older builds of the
    // lwjgl jar call System.load(app binary) BEFORE loadSystem("org.lwjgl").
    // This patches the instance's lwjgl core jar with the fixed Library.class
    // (loadSystem first), matching lwjgl41's build.
    private static void patchInstanceLwjgl() {
        byte[] fixedLibrary = readResourceBytes("/lwjglfix/Library.class");
        if (fixedLibrary == null) {
            System.out.println("[LWJGLFix] fixed Library.class resource missing, skipping");
            return;
        }
        int patched = 0;
        File gameDir = new File(Tools.DIR_GAME_NEW);
        List<File> jars = new ArrayList<>();
        try {
            Files.walk(gameDir.toPath()).filter(p -> p.toString().endsWith(".jar"))
                .forEach(p -> jars.add(p.toFile()));
        } catch (IOException e) {
            System.err.println("[LWJGLFix] walk failed: " + e);
            return;
        }
        for (File jar : jars) {
            try {
                if (patchJarLibraryClass(jar, fixedLibrary)) patched++;
            } catch (Exception e) {
                System.err.println("[LWJGLFix] failed on " + jar + ": " + e);
            }
        }
        System.out.println("[LWJGLFix] patched " + patched + " lwjgl jar(s) under " + gameDir);
    }

    private static boolean patchJarLibraryClass(File jar, byte[] fixedLibrary) throws IOException {
        byte[] oldBytes = readJarEntry(jar, "org/lwjgl/system/Library.class");
        if (oldBytes == null) return false;
        if (Arrays.equals(oldBytes, fixedLibrary)) return false;
        File tmp = new File(jar.getParentFile(), jar.getName() + ".lwjglfix.tmp");
        byte[] buf = new byte[65536];
        try (ZipInputStream zin = new ZipInputStream(new FileInputStream(jar));
             ZipOutputStream zout = new ZipOutputStream(new FileOutputStream(tmp))) {
            ZipEntry in;
            while ((in = zin.getNextEntry()) != null) {
                ZipEntry out = new ZipEntry(in.getName());
                out.setTime(in.getTime());
                zout.putNextEntry(out);
                if (in.getName().equals("org/lwjgl/system/Library.class")) {
                    zout.write(fixedLibrary);
                } else {
                    int n;
                    while ((n = zin.read(buf)) > 0) zout.write(buf, 0, n);
                }
                zout.closeEntry();
            }
        }
        if (!tmp.renameTo(jar)) {
            Files.move(tmp.toPath(), jar.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
        System.out.println("[LWJGLFix] replaced Library.class in " + jar);
        return true;
    }

    // Mega-mods like Essential bundle unrelocated copies of LWJGL / blaze3d
    // platform classes inside their own jars. Fabric's Knot resolves classes
    // child-first across every game/mod jar BEFORE delegating to the launcher
    // classloader, so those REAL classes shadow the launcher's iOS shims
    // (com.mojang.blaze3d.platform.MacosUtil.IS_MACOS=false and the stubbed
    // GLFWNativeCocoa). Minecraft's macOS-only window utilities then execute
    // on iOS and die inside GLFWNativeCocoa$Functions.<clinit>
    // ("A required function is missing: glfwGetCocoaMonitor") as soon as such
    // a mod is installed.
    // Fix: overwrite the affected class files INSIDE every jar under the game
    // directory with the launcher's own shim bytecode (bundled under
    // /macosfix/), so no classloading order can pick the real ones anymore.
    // Same approach as patchInstanceLwjglNatives(); jars whose entries already
    // match are skipped, so repeat launches don't rewrite anything.
    // MacosUtil is version dependent (26.x Mojang names + IS_MACOS, 1.19-1.21
    // srg m_xxxxxx_ names) and the game dir is shared by every installed
    // version, so a stub must satisfy all of them: MacosUtilStub.unionStub
    // keeps the installed class's own API, adds the other known one and
    // neutralises every body.
    private static void patchMacPlatformShims() {
        byte[] glfwNativeCocoa = readResourceBytes("/macosfix/GLFWNativeCocoa.class");
        byte[] functions = readResourceBytes("/macosfix/GLFWNativeCocoa$Functions.class");
        List<File> jars = new ArrayList<>();
        try {
            Files.walk(new File(Tools.DIR_GAME_NEW).toPath())
                .filter(p -> p.toString().endsWith(".jar"))
                .forEach(p -> jars.add(p.toFile()));
        } catch (IOException e) {
            System.err.println("[MacShims] walk failed: " + e);
            return;
        }
        int patched = 0;
        int macosUtilPatched = 0;
        for (File jar : jars) {
            try {
                Map<String, byte[]> replacements = new HashMap<>();
                if (glfwNativeCocoa != null) {
                    replacements.put("org/lwjgl/glfw/GLFWNativeCocoa.class", glfwNativeCocoa);
                    if (functions != null) {
                        replacements.put("org/lwjgl/glfw/GLFWNativeCocoa$Functions.class", functions);
                    }
                }
                byte[] existing = readJarEntry(jar, MACOS_UTIL_ENTRY);
                if (existing != null) {
                    byte[] replacement = MacosUtilStub.unionStub(existing);
                    if (!Arrays.equals(existing, replacement)) {
                        replacements.put(MACOS_UTIL_ENTRY, replacement);
                        macosUtilPatched++;
                    }
                }
                if (!replacements.isEmpty() && replaceJarEntries(jar, replacements)) patched++;
            } catch (Exception e) {
                System.err.println("[MacShims] failed on " + jar + ": " + e);
            }
        }
        System.out.println("[MacShims] patched " + patched + " jar(s) under " + Tools.DIR_GAME_NEW
                + " (MacosUtil rewritten in " + macosUtilPatched + ")");
    }

    // Mods bundle native libraries for the desktop platforms they support.
    // On Apple Silicon the macOS arm64 dylib is a Mach-O with platform macOS,
    // and dyld refuses to load it inside an iOS process ("mach-o file, but
    // incompatible platform (have 'macOS', need 'iOS')"). Mods that extract
    // such a dylib from their jar and System.load() it (imgui-java/Anubis,
    // Orchard, Distant Horizons' zstd, ...) die before the launcher's dlopen /
    // dyld_mmap hooks can rewrite the file, because the JVM extracts it into
    // <tmp>/nrt*.tmp and dyld validates the platform before mapping it.
    // Fix: rewrite every arm64 Mach-O found in the instance's jars (including
    // Fabric's nested META-INF/jars bundles) to platform iOS and rebuild its
    // ad-hoc signature, so the copy the mod extracts is already an iOS binary.
    private static void patchModNativeJars() {
        List<File> jars = new ArrayList<File>();
        try {
            Files.walk(new File(Tools.DIR_GAME_NEW).toPath())
                .filter(p -> p.toString().endsWith(".jar"))
                .forEach(p -> jars.add(p.toFile()));
        } catch (IOException e) {
            System.err.println("[MachOFix] walk failed: " + e);
            return;
        }
        int patchedJars = 0;
        int patchedNatives = 0;
        for (File jar : jars) {
            try {
                Map<String, byte[]> replacements = new HashMap<String, byte[]>();
                try (ZipFile zip = new ZipFile(jar)) {
                    Enumeration<? extends ZipEntry> entries = zip.entries();
                    while (entries.hasMoreElements()) {
                        ZipEntry entry = entries.nextElement();
                        if (entry.isDirectory()) continue;
                        String name = entry.getName();
                        if (isJarSignatureFile(name)) continue;
                        if (entry.getSize() >= 0 && entry.getSize() < 32) continue;
                        byte[] prefix = readZipEntryPrefix(zip, entry, 4);
                        if (prefix == null) continue;
                        if (isMachOMagic(prefix)) {
                            byte[] data = readZipEntry(zip, entry);
                            byte[] patchedNative = MachOPlatformPatcher.patchIfNeeded(data);
                            if (patchedNative != null) {
                                replacements.put(name, patchedNative);
                                patchedNatives++;
                            }
                        } else if (isZipMagic(prefix)) {
                            // Fabric embeds dependency mods (and their native
                            // dylibs) as nested jars; patch those as well.
                            byte[] nested = readZipEntry(zip, entry);
                            byte[] patchedNested = patchNestedMachOJar(nested, 2);
                            if (patchedNested != null) {
                                replacements.put(name, patchedNested);
                                patchedNatives++;
                            }
                        }
                    }
                }
                if (!replacements.isEmpty() && replaceJarEntries(jar, replacements, "[MachOFix]")) patchedJars++;
            } catch (Exception e) {
                System.err.println("[MachOFix] failed on " + jar + ": " + e);
            }
        }
        System.out.println("[MachOFix] patched " + patchedNatives + " native(s) in "
                + patchedJars + " jar(s) under " + Tools.DIR_GAME_NEW);
    }

    private static byte[] patchNestedMachOJar(byte[] nestedJar, int depth) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream(nestedJar.length);
        boolean patched = false;
        try (ZipInputStream zin = new ZipInputStream(new ByteArrayInputStream(nestedJar));
             ZipOutputStream zout = new ZipOutputStream(out)) {
            ZipEntry in;
            while ((in = zin.getNextEntry()) != null) {
                String name = in.getName();
                if (isJarSignatureFile(name)) continue;
                byte[] data = readAll(zin);
                if (!in.isDirectory() && data.length >= 4) {
                    if (isMachOMagic(data)) {
                        byte[] patchedNative = MachOPlatformPatcher.patchIfNeeded(data);
                        if (patchedNative != null) {
                            data = patchedNative;
                            patched = true;
                        }
                    } else if (depth > 0 && isZipMagic(data)) {
                        byte[] patchedNested = patchNestedMachOJar(data, depth - 1);
                        if (patchedNested != null) {
                            data = patchedNested;
                            patched = true;
                        }
                    }
                }
                ZipEntry outEntry = new ZipEntry(name);
                if (in.getTime() != -1) outEntry.setTime(in.getTime());
                zout.putNextEntry(outEntry);
                zout.write(data);
                zout.closeEntry();
            }
        }
        return patched ? out.toByteArray() : null;
    }

    private static boolean isMachOMagic(byte[] data) {
        if (data == null || data.length < 4) return false;
        int b0 = data[0] & 0xff, b1 = data[1] & 0xff, b2 = data[2] & 0xff, b3 = data[3] & 0xff;
        // MH_MAGIC_64 (little/big endian) and FAT_MAGIC / FAT_CIGAM.
        return (b0 == 0xCF && b1 == 0xFA && b2 == 0xED && b3 == 0xFE)
            || (b0 == 0xFE && b1 == 0xED && b2 == 0xFA && b3 == 0xCF)
            || (b0 == 0xCA && b1 == 0xFE && b2 == 0xBA && b3 == 0xBE)
            || (b0 == 0xBE && b1 == 0xBA && b2 == 0xFE && b3 == 0xCA);
    }

    private static boolean isZipMagic(byte[] data) {
        return data != null && data.length >= 4
            && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04;
    }

    private static byte[] readZipEntryPrefix(ZipFile zip, ZipEntry entry, int length) throws IOException {
        try (InputStream in = zip.getInputStream(entry)) {
            byte[] prefix = new byte[length];
            int read = 0;
            while (read < length) {
                int n = in.read(prefix, read, length - read);
                if (n <= 0) break;
                read += n;
            }
            return read == length ? prefix : null;
        }
    }

    private static byte[] readAll(InputStream in) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[65536];
        int n;
        while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
        return out.toByteArray();
    }

    private static final String MACOS_UTIL_ENTRY = "com/mojang/blaze3d/platform/MacosUtil.class";

    // MC 26.x's NativeLibrariesBootstrap extracts every LWJGL native jar it
    // finds on the game classpath into <tmp>/lwjgl_mobile/<lwjgl version>/<arch>
    // and loads from there. LabyMod downloads its own LWJGL 3.4.3 natives
    // (macOS binaries) at runtime - AFTER this method runs - and the extraction
    // fails twice over: "Incompatible Java and native library versions
    // detected" (Java is 3.4.1-snapshot) and dlopen of a non-iOS dylib
    // (platform 1 instead of 2, error = null) for libopenal.
    // Fix: (a) pre-seed the extraction cache with the app's iOS 3.4.1 dylibs so
    // a bootstrap that skips existing files never sees the wrong ones, and
    // (b) keep a daemon watchdog that rewrites the dylibs inside the jars as
    // soon as LabyMod downloads them, so the extraction itself is correct.
    private static void patchInstanceLwjglNatives() {
        String version = lwjglVersion();
        if (!version.startsWith("3.4") && !version.startsWith("4.")) {
            // LWJGL 3.3 (MC 1.20.x) loads straight from org.lwjgl.librarypath,
            // which already points at the app's iOS natives.
            return;
        }
        File dir = lwjglNativesDir();
        if (dir == null) {
            System.out.println("[LWJGLNatives] no natives directory found");
            return;
        }
        int patched = patchLwjglNativeJars(dir);
        seedLwjglExtractCache(dir);
        startLwjglNativesWatchdog(dir);
        startLwjglPathKeeper();
        System.out.println("[LWJGLNatives] patched " + patched + " native jar(s) from " + dir);
    }

    // LabyMod's thin-lwjgl clears org.lwjgl.librarypath / java.library.path
    // while it swaps in its own natives, and MC 26.x's
    // NativeLibrariesBootstrap then falls back to extracting native jars into
    // <tmp>/lwjgl_mobile. That dlopens a SECOND copy of libSDL3.dylib, while
    // SDL_SetMainReady() was called on the app bundle copy - so SDL_Init()
    // fails with "Application didn't initialize properly, did you include
    // SDL_main.h". Keep both properties pinned to the value the launcher
    // started with, so the bootstrap loads the very images already prepared.
    private static void startLwjglPathKeeper() {
        final String lwjglPath = System.getProperty("org.lwjgl.librarypath");
        final String javaPath = System.getProperty("java.library.path");
        if (lwjglPath == null && javaPath == null) return;
        Thread thread = new Thread(new Runnable() {
            public void run() {
                long deadline = System.currentTimeMillis() + 10 * 60 * 1000L;
                int restores = 0;
                while (System.currentTimeMillis() < deadline) {
                    try {
                        Thread.sleep(100);
                    } catch (InterruptedException e) {
                        return;
                    }
                    try {
                        boolean restored = false;
                        if (lwjglPath != null
                                && !lwjglPath.equals(System.getProperty("org.lwjgl.librarypath"))) {
                            System.setProperty("org.lwjgl.librarypath", lwjglPath);
                            restored = true;
                        }
                        if (javaPath != null
                                && !javaPath.equals(System.getProperty("java.library.path"))) {
                            System.setProperty("java.library.path", javaPath);
                            restored = true;
                        }
                        if (restored && restores++ < 3) {
                            System.out.println("[LWJGLNatives] restored library paths");
                        }
                    } catch (Throwable ignored) {
                        // keep watching
                    }
                }
            }
        }, "LWJGLPathKeeper");
        thread.setDaemon(true);
        thread.start();
    }

    private static String lwjglVersion() {
        try {
            // Reflection: the launcher sources do not compile against LWJGL.
            return String.valueOf(Class.forName("org.lwjgl.VERSION")
                    .getField("VERSION").get(null));
        } catch (Throwable t) {
            return "3.4.1-snapshot";
        }
    }

    private static File lwjglNativesDir() {
        String path = System.getProperty("org.lwjgl.librarypath");
        if (path == null || path.isEmpty()) path = System.getProperty("java.library.path");
        if (path == null || path.isEmpty()) return null;
        for (String part : path.split(":")) {
            if (part.isEmpty()) continue;
            File candidate = new File(part);
            if (candidate.isDirectory()) return candidate;
        }
        return null;
    }

    // The shared libraries dir plus every installed version's labymod-neo
    // libraries dir (where LabyMod downloads its LWJGL jars).
    private static List<File> lwjglLibraryRoots() {
        List<File> roots = new ArrayList<File>();
        roots.add(new File(Tools.DIR_HOME_LIBRARY, "org/lwjgl"));
        File[] versionIds = new File(Tools.DIR_HOME_VERSION).listFiles();
        if (versionIds != null) {
            for (File id : versionIds) {
                roots.add(new File(id, "labymod-neo/libraries/org/lwjgl"));
            }
        }
        return roots;
    }

    // jar path -> "size:mtime" of the last successful pass, so the watchdog
    // does not re-read every dylib of every jar on each tick.
    private static final Map<String, String> LWJGL_NATIVE_SEEN = new HashMap<String, String>();

    private static int patchLwjglNativeJars(File nativesDir) {
        int patched = 0;
        for (File root : lwjglLibraryRoots()) {
            if (!root.isDirectory()) continue;
            List<File> jars = new ArrayList<File>();
            try {
                Files.walk(root.toPath())
                    .filter(p -> {
                        String n = p.getFileName().toString();
                        return n.startsWith("lwjgl-") && n.endsWith("-natives-macos-arm64.jar");
                    })
                    .forEach(p -> jars.add(p.toFile()));
            } catch (IOException e) {
                continue;
            }
            for (File jar : jars) {
                String key = jar.getAbsolutePath();
                String stamp = jar.length() + ":" + jar.lastModified();
                synchronized (LWJGL_NATIVE_SEEN) {
                    if (stamp.equals(LWJGL_NATIVE_SEEN.get(key))) continue;
                }
                try {
                    Map<String, byte[]> replacements = new HashMap<String, byte[]>();
                    List<String> entryNames = new ArrayList<String>();
                    try (ZipFile zip = new ZipFile(jar)) {
                        // The .sha1 entries come before the dylibs in the archive,
                        // so collect every name first.
                        Enumeration<? extends ZipEntry> names = zip.entries();
                        while (names.hasMoreElements()) entryNames.add(names.nextElement().getName());
                        Enumeration<? extends ZipEntry> entries = zip.entries();
                        while (entries.hasMoreElements()) {
                            ZipEntry entry = entries.nextElement();
                            String name = entry.getName();
                            if (!name.endsWith(".dylib")) continue;
                            // LWJGL 3.4 puts them at macos/arm64/org/lwjgl/<lib>/x.dylib,
                            // 3.3 at the jar root: match by file name in both cases.
                            String base = name.substring(name.lastIndexOf('/') + 1);
                            File source = new File(nativesDir, base);
                            if (!source.isFile()) continue;
                            byte[] wanted = Files.readAllBytes(source.toPath());
                            if (Arrays.equals(wanted, readZipEntry(zip, entry))) continue;
                            replacements.put(name, wanted);
                            // META-INF/.../<lib>.dylib.sha1 holds the expected digest;
                            // a stale one would make the extractor reject/redo the file.
                            for (String candidate : entryNames) {
                                if (candidate.equals(name + ".sha1")
                                        || candidate.endsWith("/" + base + ".sha1")) {
                                    replacements.put(candidate,
                                            (sha1Hex(wanted) + "\n").getBytes(StandardCharsets.UTF_8));
                                }
                            }
                        }
                    }
                    if (!replacements.isEmpty() && replaceJarEntries(jar, replacements)) patched++;
                    synchronized (LWJGL_NATIVE_SEEN) {
                        LWJGL_NATIVE_SEEN.put(key, jar.length() + ":" + jar.lastModified());
                    }
                } catch (Exception e) {
                    // Jar is still being downloaded (partial zip) - retry next tick.
                }
            }
        }
        return patched;
    }

    // Copy the app's iOS dylibs into <tmp>/lwjgl_mobile/<version>/<arch>/ so a
    // bootstrap that reuses existing files gets the right ones; size mismatch
    // means a stale (macOS 3.4.3) file and it is overwritten.
    private static void seedLwjglExtractCache(File nativesDir) {
        File[] sources = nativesDir.listFiles((d, n) -> n.endsWith(".dylib"));
        if (sources == null || sources.length == 0) return;
        File tmp = new File(System.getProperty("java.io.tmpdir"), "lwjgl_mobile");
        List<File> versionDirs = new ArrayList<File>();
        File[] found = tmp.listFiles(File::isDirectory);
        if (found != null) {
            Collections.addAll(versionDirs, found);
        }
        if (versionDirs.isEmpty()) {
            versionDirs.add(new File(tmp, lwjglVersion()));
        }
        for (File versionDir : versionDirs) {
            File[] archDirs = versionDir.listFiles(File::isDirectory);
            if (archDirs == null || archDirs.length == 0) {
                archDirs = new File[] { new File(versionDir, "arm64") };
            }
            for (File archDir : archDirs) {
                if (!archDir.isDirectory() && !archDir.mkdirs()) continue;
                for (File source : sources) {
                    File target = new File(archDir, source.getName());
                    // SDL3 must never live in the extraction cache: the native
                    // launcher already dlopen'ed the bundle copy and called
                    // SDL_SetMainReady() on it, and MC's bootstrap loads every
                    // dylib it finds here - a second image from tmp ignores the
                    // flag and SDL_Init() fails with "Application didn't
                    // initialize properly". LWJGL then resolves SDL through
                    // org.lwjgl.librarypath (the bundle dir) and dyld reuses
                    // the instance that was primed.
                    if (source.getName().startsWith("libSDL3")) {
                        if (target.isFile()) target.delete();
                        continue;
                    }
                    if (target.isFile() && target.length() == source.length()) continue;
                    try {
                        Files.copy(source.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING);
                    } catch (IOException ignored) {
                        // read-only or vanished; nothing we can do
                    }
                }
            }
        }
    }

    private static String sha1Hex(byte[] data) {
        try {
            byte[] digest = java.security.MessageDigest.getInstance("SHA-1").digest(data);
            StringBuilder hex = new StringBuilder(digest.length * 2);
            for (byte b : digest) {
                hex.append(Character.forDigit((b >> 4) & 0xf, 16));
                hex.append(Character.forDigit(b & 0xf, 16));
            }
            return hex.toString();
        } catch (Exception e) {
            return "";
        }
    }

    private static void startLwjglNativesWatchdog(final File nativesDir) {
        Thread thread = new Thread(new Runnable() {
            public void run() {
                long deadline = System.currentTimeMillis() + 5 * 60 * 1000L;
                while (System.currentTimeMillis() < deadline) {
                    try {
                        Thread.sleep(400);
                    } catch (InterruptedException e) {
                        return;
                    }
                    try {
                        int patched = patchLwjglNativeJars(nativesDir);
                        if (patched > 0) {
                            seedLwjglExtractCache(nativesDir);
                            System.out.println("[LWJGLNatives] watchdog patched " + patched
                                    + " native jar(s)");
                        }
                    } catch (Throwable ignored) {
                        // keep watching
                    }
                }
            }
        }, "LWJGLNativesWatch");
        thread.setDaemon(true);
        thread.start();
    }

    private static boolean isJarSignatureFile(String name) {
        String lower = name.toLowerCase(java.util.Locale.ROOT);
        return lower.startsWith("meta-inf/")
            && (lower.endsWith(".sf") || lower.endsWith(".rsa") || lower.endsWith(".dsa"));
    }

    private static boolean replaceJarEntries(File jar, Map<String, byte[]> replacements) throws IOException {
        return replaceJarEntries(jar, replacements, "[MacShims]");
    }

    private static boolean replaceJarEntries(File jar, Map<String, byte[]> replacements, String logTag) throws IOException {
        // Cheap central-directory check first: only rewrite when a target
        // entry exists AND differs from its replacement — or when the jar was
        // rewritten earlier but still carries JAR-signature files: Mojang
        // signs the client jar, so replacing a class underneath the old
        // digests makes Knot's JarVerifier reject EVERY read from that jar
        // ("SecurityException: SHA-384 digest error"). Dropping *.SF/*.RSA/
        // *.DSA disables verification for the jar (Fabric never verifies).
        boolean present = false;
        boolean differs = false;
        try (ZipFile zip = new ZipFile(jar)) {
            for (Map.Entry<String, byte[]> entry : replacements.entrySet()) {
                if (zip.getEntry(entry.getKey()) == null) continue;
                present = true;
                if (!Arrays.equals(readJarEntry(jar, entry.getKey()), entry.getValue())) {
                    differs = true;
                    break;
                }
            }
            boolean signed = false;
            if (present && !differs) {
                java.util.Enumeration<? extends ZipEntry> entries = zip.entries();
                while (entries.hasMoreElements()) {
                    if (isJarSignatureFile(entries.nextElement().getName())) {
                        signed = true;
                        break;
                    }
                }
            }
            if (!present || (!differs && !signed)) return false;
        }
        File tmp = new File(jar.getParentFile(), jar.getName() + ".macshim.tmp");
        byte[] buf = new byte[65536];
        try (ZipInputStream zin = new ZipInputStream(new FileInputStream(jar));
             ZipOutputStream zout = new ZipOutputStream(new FileOutputStream(tmp))) {
            ZipEntry in;
            while ((in = zin.getNextEntry()) != null) {
                if (isJarSignatureFile(in.getName())) continue;
                ZipEntry out = new ZipEntry(in.getName());
                out.setTime(in.getTime());
                zout.putNextEntry(out);
                byte[] replacement = replacements.get(in.getName());
                if (replacement != null) {
                    zout.write(replacement);
                } else {
                    int n;
                    while ((n = zin.read(buf)) > 0) zout.write(buf, 0, n);
                }
                zout.closeEntry();
            }
        }
        if (!tmp.renameTo(jar)) {
            Files.move(tmp.toPath(), jar.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
        System.out.println(logTag + " patched " + jar);
        return true;
    }

    private static byte[] readJarEntry(File jar, String entryName) throws IOException {
        try (ZipFile zip = new ZipFile(jar)) {
            return readZipEntry(zip, zip.getEntry(entryName));
        }
    }

    private static byte[] readZipEntry(ZipFile zip, ZipEntry entry) throws IOException {
        if (entry == null) return null;
        try (InputStream in = zip.getInputStream(entry)) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
            return out.toByteArray();
        }
    }

    private static byte[] readResourceBytes(String path) {
        try (InputStream in = PojavLauncher.class.getResourceAsStream(path)) {
            if (in == null) return null;
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
            return out.toByteArray();
        } catch (IOException e) {
            return null;
        }
    }

    // net.minecraft:launchwrapper:1.12 is required by Mixin's service
    // discovery (org.spongepowered.asm.service.mojang.MixinServiceLaunchWrapper
    // must be instantiable on the classpath, otherwise the ServiceLoader loop
    // in MixinService.initService dies with a fatal NoClassDefFoundError
    // before it can reach the loader's own service -> Quilt: "LaunchClassLoader
    // not found" before its Knot service is ever tried). The library is missing
    // from the downloaded instance profiles and from its usual maven locations,
    // so it is bundled into launcher.jar (resources/launchwrapper) and copied
    // here; Tools.generateLibClasspath picks it up automatically.
    private static void ensureLaunchWrapperLibrary() throws IOException {
        byte[] jarBytes = readResourceBytes("/launchwrapper/launchwrapper-1.12.jar");
        if (jarBytes == null) {
            System.out.println("[MixinFix] bundled launchwrapper jar missing, skipping");
            return;
        }
        File libFile = new File(Tools.DIR_HOME_LIBRARY + "/net/minecraft/launchwrapper/1.12/launchwrapper-1.12.jar");
        if (libFile.exists() && libFile.length() == jarBytes.length) {
            System.out.println("[MixinFix] launchwrapper-1.12.jar already installed");
            return;
        }
        libFile.getParentFile().mkdirs();
        Tools.write(libFile.getAbsolutePath(), jarBytes);
        System.out.println("[MixinFix] installed " + libFile);
    }

    // Mixin's ServiceLoader iterates IMixinService providers in classpath
    // order and dies fatally (MixinServiceException "No mixin host service
    // available") when the first provider cannot be instantiated. The
    // LaunchWrapper + ModLauncher providers shipped inside the sponge-mixin jar
    // cannot be instantiated on iOS (net.minecraft.launchwrapper absent,
    // cpw.mods.modlauncher absent), and on Fabric/Quilt the sponge-mixin jar
    // sorts before the loader's own Knot service. Emptying its provider list
    // lets the loader's own MixinServiceKnot be selected. The Forge/NeoForge
    // mixin jars (named mixin-*) are not touched.
    private static void patchSpongeMixinServices() {
        int patched = 0;
        List<File> jars = new ArrayList<>();
        try {
            Files.walk(new File(Tools.DIR_GAME_NEW).toPath())
                .filter(p -> p.toString().endsWith(".jar"))
                .forEach(p -> jars.add(p.toFile()));
        } catch (IOException e) {
            System.err.println("[MixinFix] walk failed: " + e);
            return;
        }
        for (File jar : jars) {
            String name = jar.getName();
            if (!name.startsWith("sponge-mixin") || !name.endsWith(".jar")) continue;
            try {
                if (patchMixinServicesFile(jar)) patched++;
            } catch (Exception e) {
                System.err.println("[MixinFix] failed on " + jar + ": " + e);
            }
        }
        System.out.println("[MixinFix] patched " + patched + " sponge-mixin jar(s)");
    }

    private static boolean patchMixinServicesFile(File jar) throws IOException {
        byte[] providers = readJarEntry(jar, "META-INF/services/org.spongepowered.asm.service.IMixinService");
        if (providers == null) return false;
        if (providers.length == 0) return false; // already patched

        File tmp = new File(jar.getParentFile(), jar.getName() + ".mixinfix.tmp");
        byte[] buf = new byte[65536];
        try (ZipInputStream zin = new ZipInputStream(new FileInputStream(jar));
             ZipOutputStream zout = new ZipOutputStream(new FileOutputStream(tmp))) {
            ZipEntry in;
            while ((in = zin.getNextEntry()) != null) {
                ZipEntry out = new ZipEntry(in.getName());
                out.setTime(in.getTime());
                zout.putNextEntry(out);
                if (!in.getName().equals("META-INF/services/org.spongepowered.asm.service.IMixinService")) {
                    int n;
                    while ((n = zin.read(buf)) > 0) zout.write(buf, 0, n);
                }
                zout.closeEntry();
            }
        }
        Files.move(tmp.toPath(), jar.toPath(), StandardCopyOption.REPLACE_EXISTING);
        System.out.println("[MixinFix] emptied IMixinService providers in " + jar);
        return true;
    }

    private static void startMemoryProbe() {
        if (!"1".equals(System.getenv("WITCH_MEM_PROBE"))) {
            return;
        }
        Thread probe = new Thread(() -> {
            try {
                while (true) {
                    Runtime rt = Runtime.getRuntime();
                    long total = rt.totalMemory();
                    long free = rt.freeMemory();
                    long max = rt.maxMemory();
                    StringBuilder direct = new StringBuilder();
                    for (java.lang.management.BufferPoolMXBean pool
                            : java.lang.management.ManagementFactory
                                .getPlatformMXBeans(java.lang.management.BufferPoolMXBean.class)) {
                        direct.append(pool.getName()).append('=')
                              .append(pool.getMemoryUsed() / 1048576L).append("MB/")
                              .append(pool.getTotalCapacity() / 1048576L).append("MB ");
                    }
                    System.out.println("[JVM-Mem] heap used=" + ((total - free) / 1048576L)
                            + "MB committed=" + (total / 1048576L)
                            + "MB max=" + (max / 1048576L)
                            + "MB pools=" + direct.toString().trim());
                    System.out.flush();
                    Thread.sleep(10000L);
                }
            } catch (InterruptedException e) {
                // probe thread stopped
            } catch (Throwable t) {
                System.err.println("[JVM-Mem] probe failed: " + t);
                System.err.flush();
            }
        }, "witch-mem-probe");
        probe.setDaemon(true);
        probe.start();
    }

    public static void launchMinecraft(String[] args) throws Throwable {
        // Args for Spiral Knights
        System.setProperty("appdir", "./spiral");
        System.setProperty("resource_dir", "./spiral/rsrc");

        String sizeStr = System.getProperty("cacio.managed.screensize");
        System.setProperty("glfw.windowSize", sizeStr);
        String[] size = sizeStr.split("x");
        // The TouchController launcher-side JNI (IosSocketTransport etc.)
        // lives in libTouchControllerBridge.dylib, which the launcher loads
        // here so nativeInit() resolves in the launcher classloader.
        // IMPORTANT: do NOT System.load the main executable (AngelAuraAmethyst)
        // from the launcher: the game's Knot classloader must be the one that
        // loads it (via LWJGL's Library.<clinit>), otherwise Knot's load fails
        // with "already loaded in another classloader" and the game crashes
        // with UnsatisfiedLinkError on the first GLFW native call.
        try {
            System.load(System.getenv("BUNDLE_PATH") + "/Frameworks/libTouchControllerBridge.dylib");
        } catch (Throwable t) {
            System.err.println("[TouchController] TouchControllerBridge load failed: " + t);
        }
        // Initialize the TouchController proxy (dormant until here).
        // Must run in the launcher's classloader, before the game main class,
        // so the shared ring-buffer transport and JNI refs are ready.
        // Only spin it up when the game actually ships the touchcontroller
        // mod; otherwise the socket/daemon sits idle and can cause issues.
        boolean hasTouchControllerMod = Tools.hasModLibrary(Tools.getVersionInfo(args[1]), "touchcontroller");
        try {
            if (hasTouchControllerMod) {
                TouchControllerManager.getInstance().initialize(
                    Integer.parseInt(size[0]), Integer.parseInt(size[1]));
            }
        } catch (Throwable t) {
            // Optional; TouchController is unavailable in this game instance.
        }
        MCOptionUtils.load();
        MCOptionUtils.set("fullscreen", "false");
        MCOptionUtils.set("overrideWidth", size[0]);
        MCOptionUtils.set("overrideHeight", size[1]);
        // Frame pacing (launcher Settings > Game). Defaults are off, which
        // means no lock: VSync disabled and maxFps raised to Minecraft's
        // unlimited value so nothing throttles the render loop below the
        // hardware/display ceiling. Exported by init_loadCustomEnv().
        String vsyncPref = System.getenv("AMETHYST_VSYNC");
        if (vsyncPref != null) {
            MCOptionUtils.set("enableVsync", "1".equals(vsyncPref) ? "true" : "false");
        }
        String maxFpsPref = System.getenv("AMETHYST_MAX_FPS");
        if (maxFpsPref != null && maxFpsPref.matches("\\d+")) {
            int fps = Integer.parseInt(maxFpsPref);
            // 0 = Off = unlimited; Minecraft's own cap for "unlimited" is 260.
            MCOptionUtils.set("maxFps", String.valueOf(fps > 0 ? Math.min(fps, 260) : 260));
        }
        // Uncapped present: the render loop is allowed to run faster than the
        // panel refresh. VSync has to be off for that, whatever the setting
        // above says.
        String uncappedPref = System.getenv("AMETHYST_UNCAPPED");
        if ("1".equals(uncappedPref)) {
            MCOptionUtils.set("enableVsync", "false");
        }
        // Default settings for performance
        MCOptionUtils.setDefault("mipmapLevels", "0");
        MCOptionUtils.setDefault("particles", "1");
        MCOptionUtils.setDefault("renderDistance", "2");
        MCOptionUtils.setDefault("simulationDistance", "5");
        // RenderPearl selects its backend from options.txt. MoltenVK must use
        // Vulkan, while every GL renderer (TGLMT, LTW, gl4es...) must use
        // OpenGL. Without this a previous MoltenVK run leaves
        // "preferredGraphicsBackend: vulkan" behind and MC 26.2/26.3 keeps
        // using Vulkan/MoltenVK after switching back to TGLMT.
        String renderer = System.getenv("AMETHYST_RENDERER");
        if ("libMoltenVK.dylib".equals(renderer)) {
            MCOptionUtils.set("preferredGraphicsBackend", "vulkan");
        } else if (renderer != null && !renderer.isEmpty()) {
            MCOptionUtils.set("preferredGraphicsBackend", "opengl");
        }
        MCOptionUtils.save();

        // Setup Forge splash.properties
        File forgeSplashFile = new File(Tools.DIR_GAME_NEW, "config/splash.properties");
        if (System.getProperty("pojav.internal.keepForgeSplash") == null) {
            forgeSplashFile.getParentFile().mkdir();
            if (forgeSplashFile.exists()) {
                Tools.write(forgeSplashFile.getAbsolutePath(), Tools.read(forgeSplashFile.getAbsolutePath().replace("enabled=true", "enabled=false")));
            } else {
                Tools.write(forgeSplashFile.getAbsolutePath(), "enabled=false");
            }
        }

        // Native launcher already points this at the signed Frameworks copy.
        // Overwriting with a bare name makes LWJGL look in lwjgl41_natives,
        // which has no loadable libMoltenVK.dylib (UnsatisfiedLinkError, error=null).
        if (System.getProperty("org.lwjgl.vulkan.libname") == null) {
            System.setProperty("org.lwjgl.vulkan.libname", "libMoltenVK.dylib");
        }

        // NOTE: SDL_SetMainReady is now called from the native side
        // (aasdl_setMainReady at pojavInit). Do NOT touch org.lwjgl.sdl.SDLMain
        // here: initializing LWJGL in the launcher's classloader preloads
        // liblwjgl.dylib, which then makes Fabric/Knot fail with
        // "Native Library liblwjgl.dylib already loaded in another classloader"
        // (Mojang's LWJGL runs in a separate classloader and tries to load the
        // same native library again).

        MinecraftAccount account = MinecraftAccount.load(args[0]);
        JMinecraftVersionList.Version version = Tools.getVersionInfo(args[1]);
        System.out.println("Launching Minecraft " + (version != null ? version.id : "null"));
        String configPath = downloadLog4jConfig(version != null ? version.logging : null);
        if (configPath != null) {
            System.setProperty("log4j.configurationFile", configPath);
        } else if (version != null && version.logging != null && version.logging.client != null) {
            // Set the argument directly if available, instead of log4j.configurationFile
            String log4jArg = version.logging.client.argument;
            if (log4jArg != null) {
                System.out.println("Using log4j argument: " + log4jArg);
            }
        }

        try {
            patchInstanceLwjgl();
        } catch (Throwable t) {
            System.err.println("[LWJGLFix] patch failed: " + t);
        }
        try {
            patchMacPlatformShims();
        } catch (Throwable t) {
            System.err.println("[MacShims] patch failed: " + t);
        }
        try {
            patchModNativeJars();
        } catch (Throwable t) {
            System.err.println("[MachOFix] patch failed: " + t);
        }
        try {
            patchInstanceLwjglNatives();
        } catch (Throwable t) {
            System.err.println("[LWJGLNatives] patch failed: " + t);
        }
        try {
            ensureLaunchWrapperLibrary();
        } catch (Throwable t) {
            System.err.println("[MixinFix] launchwrapper install failed: " + t);
        }
        try {
            patchSpongeMixinServices();
        } catch (Throwable t) {
            System.err.println("[MixinFix] sponge-mixin services patch failed: " + t);
        }
        try {
            net.kdt.pojavlaunch.touchcontroller.TransportPatcher.patchAll();
        } catch (Throwable t) {
            System.err.println("[TCLoader] touchcontroller Transport patch failed: " + t);
        }

        // Pre-extract the zstd-jni library Distant Horizons needs so DH's
        // java.library.path lookup succeeds (its own tmp extraction is
        // rejected by iOS unless the disable-library-validation entitlement
        // is present, and the load succeeded on the first try is far more
        // reliable than the second).
        try {
            String dhNativeDir = Tools.prepareDistantHorizonsNativeLib(version);
            if (dhNativeDir != null) {
                System.out.println("[DH Fix] DH native library ready at: " + dhNativeDir);
            }
        } catch (Throwable t) {
            System.err.println("[DH Fix] prepareDistHorizonsNativeLib failed: " + t);
        }

        Tools.launchMinecraft(account, version);
    }
}
