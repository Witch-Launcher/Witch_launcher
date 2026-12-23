package net.kdt.pojavlaunch;

import android.util.ArrayMap;
import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.BufferedWriter;
import java.io.File;
import java.io.FileFilter;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.jar.JarFile;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import net.kdt.pojavlaunch.uikit.UIKit;
import net.kdt.pojavlaunch.utils.JSONUtils;
import net.kdt.pojavlaunch.value.DependentLibrary;
import net.kdt.pojavlaunch.value.MinecraftAccount;
import net.kdt.pojavlaunch.value.MinecraftLibraryArtifact;

public final class Tools {
    public static final Gson GLOBAL_GSON = new GsonBuilder().setPrettyPrinting().create();

    private static final Set<String> SENSITIVE_LAUNCH_FLAGS = new HashSet<>(Arrays.asList(
            "--accesstoken", "--access_token", "--refreshtoken", "--refresh_token",
            "--clienttoken", "--client_token", "--clientid", "--client_id",
            "--auth_access_token", "--auth_session", "--session",
            "--password", "--passwd", "--secret", "--token",
            "--xbl_token", "--xsts_token"
    ));

    private static String redactLaunchArgs(String[] args) {
        if (args == null) return "null";
        StringBuilder sb = new StringBuilder("[");
        boolean redactNext = false;
        for (String arg : args) {
            if (sb.length() > 1) sb.append(", ");
            if (redactNext) {
                sb.append("[REDACTED]");
                redactNext = false;
                continue;
            }
            if (arg == null) {
                sb.append("null");
                continue;
            }
            String lower = arg.toLowerCase(Locale.ROOT);
            int eq = arg.indexOf('=');
            if (eq > 0 && SENSITIVE_LAUNCH_FLAGS.contains(lower.substring(0, eq))) {
                sb.append(arg, 0, eq + 1).append("[REDACTED]");
                continue;
            }
            if (SENSITIVE_LAUNCH_FLAGS.contains(lower)) {
                sb.append(arg);
                redactNext = true;
                continue;
            }
            sb.append(arg);
        }
        return sb.append(']').toString();
    }

    public static final String DIR_BUNDLE = System.getenv("BUNDLE_PATH"); // path to "PojavLauncher.app"
    public static final String DIR_GAME_HOME = System.getenv("POJAV_HOME");
    public static final String DIR_GAME_NEW = System.getenv("POJAV_GAME_DIR"); // path to "Library/Application Support/minecraft"
    public static final String DIR_GAME_PROFILE = System.getProperty("user.dir");
    
    public static final String DIR_APP_DATA = System.getenv("POJAV_HOME");

    // Launcher-private files (accounts, cursors, runtimes, ...) live in the
    // hidden ".amethyst" dir. Native sets POJAV_HIDDEN_HOME before the JVM
    // starts; fall back to the same convention when it is missing.
    private static String resolveHiddenHome() {
        String hiddenHome = System.getenv("POJAV_HIDDEN_HOME");
        if (hiddenHome == null || hiddenHome.isEmpty()) {
            hiddenHome = DIR_APP_DATA + "/.amethyst";
        }
        return hiddenHome;
    }

    public static final String DIR_HIDDEN_HOME = resolveHiddenHome();
    public static final String DIR_ACCOUNT_NEW = DIR_HIDDEN_HOME + "/accounts";

    // New since 2.4.2
    public static final String DIR_HOME_VERSION = DIR_GAME_NEW + "/versions";
    public static final String DIR_HOME_LIBRARY = DIR_GAME_NEW + "/libraries";

    public static final String ASSETS_PATH = DIR_GAME_NEW + "/assets";
    public static final String OBSOLETE_RESOURCES_PATH=DIR_GAME_NEW + "/resources";

    // Voxy 0.2.20 uses RocksDB+ZSTD for its persistent section store. Older
    // Witch builds could not load RocksDB on iOS (the bundled macOS arm64
    // binary uses ARMv8.3 RCPC instructions that SIGILL on A11), so they
    // rewrote every save to Voxy's volatile "Memory" backend. RocksDB is now
    // built for iOS, so remove only those legacy injected configs and let
    // Voxy generate its default persistent RocksDB config again.
    private static void migrateLegacyVoxyMemoryStorageConfig() {
        File savesDir = new File(DIR_GAME_PROFILE, "saves");
        if (!savesDir.isDirectory()) return;
        File[] worlds = savesDir.listFiles();
        if (worlds == null) return;
        int migrated = 0;
        for (File world : worlds) {
            if (!world.isDirectory() || !new File(world, "level.dat").exists()) continue;
            File configFile = new File(new File(world, "voxy"), "config.json");
            if (!configFile.isFile()) continue;
            try {
                JsonObject root = JsonParser.parseString(read(configFile.getAbsolutePath())).getAsJsonObject();
                JsonObject serializer = root.getAsJsonObject("sectionStorageConfig");
                JsonObject storage = serializer == null ? null : serializer.getAsJsonObject("storage");
                boolean legacy = root.has("version") && root.get("version").getAsInt() == 1
                        && root.has("disabled") && !root.get("disabled").getAsBoolean()
                        && serializer != null && serializer.has("TYPE")
                        && "Serializer".equals(serializer.get("TYPE").getAsString())
                        && storage != null && storage.has("TYPE")
                        && "Memory".equals(storage.get("TYPE").getAsString());
                if (legacy && configFile.delete()) migrated++;
            } catch (Throwable ignored) {}
        }
        if (migrated > 0) {
            System.out.println("[Voxy Fix] Removed legacy Memory storage config from " + migrated + " world(s); Voxy will recreate RocksDB storage");
        }
    }

    public static void launchMinecraft(MinecraftAccount profile, final JMinecraftVersionList.Version versionInfo) throws Throwable {
        System.out.println("[DEBUG] launchMinecraft: id=" + versionInfo.id + " inheritsFrom=" + versionInfo.inheritsFrom + " assets=" + versionInfo.assets + " mainClass=" + versionInfo.mainClass);
        migrateLegacyVoxyMemoryStorageConfig();
        // Forge/NeoForge/Fabric log4j configs write logs/latest.log relative to
        // the process working directory; create it before the game's logging
        // starts or its RollingRandomAccessFile appender fails to open.
        try {
            new File(System.getProperty("user.dir"), "logs").mkdirs();
        } catch (Exception ignored) {}
        String mainClass = versionInfo.mainClass;
        if (mainClass != null && (mainClass.contains("fabric") || mainClass.contains("quilt"))) {
            neutralizeFabricLwjgl(versionInfo);
        }
        String[] launchArgs = getMinecraftArgs(profile, versionInfo);
        String renderer = System.getenv("AMETHYST_RENDERER");
        // Graphics-API forcing is now user-configurable (video.graphics_backend_forcing
        // pref → WITCH_FORCE_BACKEND env, set in JavaLauncher before the JVM boots):
        //   vulkan/opengl → append --graphicsBackend with that value
        //   none          → append nothing; MC 26.x then honors its own in-game
        //                   "Graphics Backend" option (options.txt) again
        //   auto/unset    → legacy behavior, derived from the profile renderer
        String forceBackend = System.getenv("WITCH_FORCE_BACKEND");
        String forcedGraphicsBackend = null;
        if (supportsForcedGraphicsBackend(versionInfo)) {
            if ("vulkan".equals(forceBackend) || "opengl".equals(forceBackend)) {
                forcedGraphicsBackend = forceBackend;
            } else if (forceBackend != null && (forceBackend.isEmpty() || "none".equals(forceBackend))) {
                // follow-minecraft: append nothing; MC reads its own options
            } else if (renderer != null && !renderer.isEmpty()) {
                forcedGraphicsBackend = "libMoltenVK.dylib".equals(renderer) ? "vulkan" : "opengl";
            }
        }
        if (forcedGraphicsBackend != null) {
            String[] withBackend = Arrays.copyOf(launchArgs, launchArgs.length + 2);
            withBackend[launchArgs.length] = "--graphicsBackend";
            withBackend[launchArgs.length + 1] = forcedGraphicsBackend;
            launchArgs = withBackend;
        }
        System.out.println("[DEBUG] Minecraft Args: " + redactLaunchArgs(launchArgs));

        final String launchClassPath = generateLaunchClassPath(versionInfo);
        System.out.println("[DEBUG] Launch classpath: " + launchClassPath);
        prepareJnaDispatch(launchClassPath);
        disableForgeEarlyWindow(launchClassPath);

        System.out.println("Args init finished. Now starting game");

        PojavClassLoader loader = (PojavClassLoader) ClassLoader.getSystemClassLoader();
        // add launcher.jar itself
        for (String s : System.getProperty("java.class.path").split(":")) {
            loader.appendToClassPathForInstrumentation(s);
        }
        for (String s : launchClassPath.split(":")) {
            if (!s.isEmpty()) {
                loader.addURL(new File(s).toURI().toURL());
            }
        }

        // Ensure Log4j libraries are accessible (needed by Fabric mods like config_manager)
        if (mainClass != null && (mainClass.contains("fabric") || mainClass.contains("quilt"))) {
            loadLog4jLibraries(loader);
        }

        Class<?> clazz = loader.loadClass(mainClass);
        Method method = clazz.getMethod("main", String[].class);
        method.invoke(null, new Object[]{launchArgs});
    }

    // Forge 1.18+ opens its own splash window (fmlearlydisplay) on a separate
    // thread and calls GL.createCapabilities() from there. On iOS that thread
    // never has a current GL context, so the game dies with "There is no
    // OpenGL context current in the current thread" before Minecraft's own
    // window exists. Forge falls back to its DummyProvider when
    // earlyWindowControl is off, which is exactly what we need.
    private static void disableForgeEarlyWindow(String launchClassPath) {
        boolean forge = false;
        for (String entry : launchClassPath.split(":")) {
            String name = entry.substring(entry.lastIndexOf('/') + 1);
            if (name.startsWith("fmlearlydisplay-") || name.startsWith("earlydisplay-")
                    || name.startsWith("fmlearlywindow-") || name.contains("neoforge")) {
                forge = true;
                break;
            }
        }
        if (!forge) return;
        try {
            File configDir = new File(DIR_GAME_PROFILE, "config");
            if (!configDir.isDirectory() && !configDir.mkdirs()) return;
            File fmlConfig = new File(configDir, "fml.toml");
            String content = fmlConfig.isFile() ? read(fmlConfig.getAbsolutePath()) : "";
            String patched = patchTomlBool(content, "earlyWindowControl", false);
            if (!fmlConfig.isFile() || !patched.equals(content)) {
                write(fmlConfig.getAbsolutePath(), patched);
                System.out.println("[ForgeFix] earlyWindowControl = false -> " + fmlConfig);
            }
        } catch (Throwable t) {
            System.err.println("[ForgeFix] failed to disable early window: " + t);
        }
    }

    private static String patchTomlBool(String content, String key, boolean value) {
        String wanted = key + " = " + value;
        String[] lines = content.split("\n", -1);
        boolean found = false;
        for (int i = 0; i < lines.length; i++) {
            String trimmed = lines[i].trim();
            if (trimmed.startsWith(key) && trimmed.length() > key.length()) {
                char next = trimmed.charAt(key.length());
                if (next == '=' || next == ' ' || next == '\t') {
                    lines[i] = wanted;
                    found = true;
                }
            }
        }
        if (found) return String.join("\n", lines);
        if (content.isEmpty()) return wanted + "\n";
        return content.endsWith("\n") ? content + wanted + "\n" : content + "\n" + wanted + "\n";
    }

    // MC ships JNA 5.x, whose native dispatch reports version 6.1.6, while the
    // launcher bundle carries a 7.0.4 build: JNA then refuses to initialise
    // ("There is an incompatible JNA native library installed on this system /
    // Expected: 6.1.6 / Found: 7.0.4") and every mod that touches oshi/JNA
    // dies with ExceptionInInitializerError (e.g. wonderland on Forge).
    // Extract the darwin-arm64 dispatch that ships inside the exact jna jar on
    // the game classpath into a writable dir and point jna.boot.library.path
    // at it. The extracted copy is a macOS dylib; the launcher's dyld bypass
    // patches its platform on dlopen, same as any other mod native.
    private static void prepareJnaDispatch(String launchClassPath) {
        try {
            for (String entry : launchClassPath.split(":")) {
                if (entry.isEmpty() || !entry.endsWith(".jar")) continue;
                File jar = new File(entry);
                if (!jar.isFile()) continue;
                byte[] dispatch = null;
                try (ZipFile zip = new ZipFile(jar)) {
                    for (String candidate : new String[] {
                            "com/sun/jna/darwin-aarch64/libjnidispatch.jnilib",
                            "com/sun/jna/darwin-aarch64/libjnidispatch.dylib"}) {
                        ZipEntry nativeEntry = zip.getEntry(candidate);
                        if (nativeEntry == null) continue;
                        try (InputStream in = zip.getInputStream(nativeEntry)) {
                            dispatch = readAllBytes(in);
                        }
                        break;
                    }
                } catch (Exception ignored) {
                    continue;
                }
                if (dispatch == null) continue;

                File dir = new File(System.getProperty("java.io.tmpdir"),
                        "jna_dispatch/" + jar.getName().replaceAll("[^A-Za-z0-9._-]", "_"));
                if (!dir.isDirectory() && !dir.mkdirs()) continue;
                // JNA tries System.mapLibraryName("jnidispatch") and then the
                // explicit suffixes; provide both spellings.
                for (String name : new String[] {"libjnidispatch.dylib", "libjnidispatch.jnilib"}) {
                    File out = new File(dir, name);
                    boolean same = false;
                    if (out.isFile() && out.length() == dispatch.length) {
                        try {
                            same = Arrays.equals(Files.readAllBytes(out.toPath()), dispatch);
                        } catch (IOException ignored) {
                        }
                    }
                    if (!same) {
                        try (FileOutputStream fos = new FileOutputStream(out)) {
                            fos.write(dispatch);
                        }
                    }
                    out.setExecutable(true, false);
                }
                System.setProperty("jna.boot.library.path", dir.getAbsolutePath());
                System.out.println("[JNAFix] dispatch from " + jar.getName() + " -> " + dir);
                return;
            }
        } catch (Throwable t) {
            System.err.println("[JNAFix] prepareJnaDispatch failed: " + t);
        }
    }

    private static byte[] readAllBytes(InputStream in) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        int read;
        while ((read = in.read(buffer)) > 0) out.write(buffer, 0, read);
        return out.toByteArray();
    }

    // Fabric/Quilt instances load Mojang's original (unpatched) LWJGL jars from
    // the version JSON. Those crash on iOS at org.lwjgl.glfw.GLFW init
    // (MemoryUtil -> Library.<clinit> -> System.load of liblwjgl.dylib fails,
    // "Could not initialize class org.lwjgl.glfw.GLFW"). The bundled patched
    // LWJGL (pure-Java, resolves native symbols from the app executable, no
    // .dylib loading) is already on the JVM classpath, so strip org.lwjgl
    // entries from the version JSON files Fabric reads -> Knot delegates to the
    // launcher classloader and picks up the patched jars instead. Only touches
    // Fabric/Quilt instance JSONs, harmless to all other instances and iOS
    // versions. Works on first launch too (JSON files exist by then).
    public static void neutralizeFabricLwjgl(JMinecraftVersionList.Version info) {
        String id = info.id;
        int guard = 0;
        while (id != null && guard++ < 5) {
            File jsonFile = new File(DIR_HOME_VERSION, id + "/" + id + ".json");
            if (jsonFile.exists()) {
                try {
                    String content = Tools.read(jsonFile.getAbsolutePath());
                    JsonObject root = JsonParser.parseString(content).getAsJsonObject();
                    boolean changed = false;
                    if (root.has("libraries")) {
                        JsonArray libs = root.getAsJsonArray("libraries");
                        JsonArray kept = new JsonArray();
                        for (JsonElement el : libs) {
                            String name = null;
                            if (el.isJsonObject() && el.getAsJsonObject().has("name")) {
                                name = el.getAsJsonObject().get("name").getAsString();
                            }
                            if (name != null && name.startsWith("org.lwjgl:")) {
                                changed = true;
                                continue;
                            }
                            kept.add(el);
                        }
                        if (changed) {
                            File backup = new File(jsonFile.getAbsolutePath() + ".no-lwjgl.bak");
                            if (!backup.exists()) {
                                Files.copy(jsonFile.toPath(), backup.toPath(), StandardCopyOption.COPY_ATTRIBUTES);
                            }
                            root.add("libraries", kept);
                            Tools.write(jsonFile.getAbsolutePath(), root.toString());
                            System.out.println("[LWJGLFix] Removed org.lwjgl libraries from " + jsonFile);
                        }
                    }
                } catch (Exception e) {
                    System.err.println("[LWJGLFix] Failed to patch " + jsonFile + ": " + e);
                }
            }
            id = null;
            try {
                JsonObject root = JsonParser.parseString(Tools.read(jsonFile.getAbsolutePath())).getAsJsonObject();
                if (root.has("inheritsFrom")) id = root.get("inheritsFrom").getAsString();
            } catch (Exception ignored) {
            }
        }
        // Drop any stale Mojang lwjgl jars Fabric may have downloaded on a
        // previous run, so they can never be picked up again.
        File lwjglLibDir = new File(DIR_HOME_LIBRARY, "org/lwjgl");
        if (lwjglLibDir.exists()) {
            try {
                deleteRecursively(lwjglLibDir);
                System.out.println("[LWJGLFix] Removed stale Mojang lwjgl jars from " + lwjglLibDir);
            } catch (Exception e) {
                System.err.println("[LWJGLFix] Could not remove " + lwjglLibDir + ": " + e);
            }
        }
    }

    private static void deleteRecursively(File dir) throws IOException {
        if (dir.isDirectory()) {
            File[] children = dir.listFiles();
            if (children != null) {
                for (File child : children) {
                    deleteRecursively(child);
                }
            }
        }
        if (!dir.delete() && dir.exists()) {
            throw new IOException("Could not delete " + dir);
        }
    }

    private static final String[][] LOG4J_ARTIFACTS = {
        {"org/apache/logging/log4j/log4j-api/2.26.0/log4j-api-2.26.0.jar", "https://libraries.minecraft.net/org/apache/logging/log4j/log4j-api/2.26.0/log4j-api-2.26.0.jar"},
        {"org/apache/logging/log4j/log4j-core/2.26.0/log4j-core-2.26.0.jar", "https://libraries.minecraft.net/org/apache/logging/log4j/log4j-core/2.26.0/log4j-core-2.26.0.jar"},
        {"org/apache/logging/log4j/log4j-slf4j2-impl/2.26.0/log4j-slf4j2-impl-2.26.0.jar", "https://libraries.minecraft.net/org/apache/logging/log4j/log4j-slf4j2-impl/2.26.0/log4j-slf4j2-impl-2.26.0.jar"},
    };

    private static void loadLog4jLibraries(PojavClassLoader loader) throws IOException {
        boolean foundAny = false;
        for (String[] artifact : LOG4J_ARTIFACTS) {
            File jarFile = new File(DIR_HOME_LIBRARY, artifact[0]);
            if (jarFile.exists()) {
                loader.addURL(jarFile.toURI().toURL());
                System.out.println("Added Log4j jar: " + jarFile.getAbsolutePath());
                foundAny = true;
            }
        }
        if (foundAny) return;

        // Fallback: download Log4j from Maven if not found locally
        System.out.println("Log4j libraries not found, downloading from Maven...");
        File log4jDir = new File(DIR_HOME_LIBRARY, "org/apache/logging/log4j");
        for (String[] artifact : LOG4J_ARTIFACTS) {
            File destFile = new File(DIR_HOME_LIBRARY, artifact[0]);
            destFile.getParentFile().mkdirs();
            try {
                URL url = new URL(artifact[1]);
                try (InputStream in = url.openStream(); OutputStream out = new FileOutputStream(destFile)) {
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) >= 0) {
                        out.write(buf, 0, n);
                    }
                }
                loader.addURL(destFile.toURI().toURL());
                System.out.println("Downloaded and added Log4j jar: " + destFile.getAbsolutePath());
            } catch (Exception e) {
                System.err.println("Failed to download Log4j library: " + artifact[0] + " - " + e.getMessage());
            }
        }
    }

    // The TouchController mod (v0.3.1-alpha13+) defaults to tick thresholds
    // calibrated for 60fps Android. On the iOS software renderer the game runs
    // at ~14fps, so "hold to break" (viewHoldDetectTicks=5 -> ~350ms) fires on
    // ordinary placement taps. Seed a minimal config with thresholds tuned for
    // the actual frame rate, so taps place blocks and only deliberate long
    // holds break. Only written when absent: in-game TouchController settings
    // take precedence and are never overwritten.
    private static void seedTouchControllerConfig(File gameDir) {
        try {
            File cfgDir = new File(gameDir, "config/touchcontroller");
            File cfgFile = new File(cfgDir, "config.json");
            if (cfgFile.exists()) {
                return;
            }
            cfgDir.mkdirs();
            String json = "{\n"
                + "  \"control\": {\n"
                + "    \"viewHoldDetectTicks\": 8,\n"
                + "    \"creativeBreakDetectTicks\": 10\n"
                + "  }\n"
                + "}\n";
            BufferedWriter writer = new BufferedWriter(new java.io.FileWriter(cfgFile));
            try {
                writer.write(json);
            } finally {
                writer.close();
            }
            System.out.println("Seeded TouchController config: " + cfgFile.getAbsolutePath());
        } catch (Exception e) {
            System.err.println("Failed to seed TouchController config: " + e.getMessage());
        }
    }

    public static String[] getMinecraftArgs(MinecraftAccount profile, JMinecraftVersionList.Version versionInfo) {
        String username = profile.username.replace("Demo.", "");
        String versionName = versionInfo.id;
        if (versionInfo.inheritsFrom != null) {
            versionName = versionInfo.inheritsFrom;
        }

        File gameDir = new File(Tools.DIR_GAME_PROFILE);
        gameDir.mkdirs();

        seedTouchControllerConfig(gameDir);

        Map<String, String> varArgMap = new ArrayMap<String, String>();
        varArgMap.put("auth_session", profile.accessToken); // For legacy versions of MC
        varArgMap.put("auth_access_token", profile.accessToken);
        varArgMap.put("auth_player_name", username);
        varArgMap.put("auth_uuid", profile.profileId.replace("-", ""));
        varArgMap.put("auth_xuid", profile.xuid);
        varArgMap.put("assets_root", Tools.ASSETS_PATH);
        varArgMap.put("assets_index_name", versionInfo.assets);
        varArgMap.put("clientid", profile.clientToken);
        varArgMap.put("game_assets", Tools.ASSETS_PATH);
        varArgMap.put("game_directory", gameDir.getAbsolutePath());
        varArgMap.put("user_properties", "{}");
        varArgMap.put("user_type", "mojang");
        varArgMap.put("version_name", versionName);
        varArgMap.put("version_type", versionInfo.type);
        varArgMap.put("natives_directory", System.getProperty("java.library.path"));

        List<String> minecraftArgs = new ArrayList<String>();
        boolean hasArgs = versionInfo.arguments != null && versionInfo.arguments.game != null && versionInfo.arguments.game.length > 0;
        if (hasArgs) {
            // Support Minecraft 1.13+
            for (Object arg : versionInfo.arguments.game) {
                if (arg instanceof String) {
                    minecraftArgs.add((String) arg);
                    if (arg.equals("--xuid")) {
                        varArgMap.put("user_type", "msa");
                    }
                } else {
                    /*
                    JMinecraftVersionList.Arguments.ArgValue argv = (JMinecraftVersionList.Arguments.ArgValue) arg;
                    if (argv.values != null) {
                        minecraftArgs.add(argv.values[0]);
                    } else {
                        
                         for (JMinecraftVersionList.Arguments.ArgValue.ArgRules rule : arg.rules) {
                         // rule.action = allow
                         // TODO implement this
                         }
                         
                    }
                    */
                }
            }
        }
        if (!hasArgs && versionInfo.minecraftArguments == null) {
            // Default arguments for modern Minecraft when version JSON lacks them
            String[][] defaultArgs = {
                {"--username", "${auth_player_name}"},
                {"--version", "${version_name}"},
                {"--gameDir", "${game_directory}"},
                {"--assetsDir", "${assets_root}"},
                {"--assetIndex", "${assets_index_name}"},
                {"--uuid", "${auth_uuid}"},
                {"--accessToken", "${auth_session}"},
                {"--userType", "${user_type}"},
                {"--versionType", "${version_type}"},
                {"--xuid", "${auth_xuid}"},
                {"--clientId", "${clientid}"},
            };
            for (String[] argPair : defaultArgs) {
                minecraftArgs.add(argPair[0]);
                minecraftArgs.add(argPair[1]);
                if (argPair[0].equals("--xuid")) {
                    varArgMap.put("user_type", "msa");
                }
            }
            System.out.println("[DEBUG] Using default Minecraft arguments");
        }
        String[] argsFromJson = JSONUtils.insertJSONValueList(
            splitAndFilterEmpty(
                versionInfo.minecraftArguments == null ?
                fromStringArray(minecraftArgs.toArray(new String[0])):
                versionInfo.minecraftArguments,
                profile
            ), varArgMap
        );
        // Tools.dialogOnUiThread(this, "Result args", Arrays.asList(argsFromJson).toString());
        return argsFromJson;
    }

    public static boolean supportsForcedGraphicsBackend(JMinecraftVersionList.Version versionInfo) {
        try {
            File jar = new File(DIR_HOME_VERSION + "/" + versionInfo.id + "/" + versionInfo.id + ".jar");
            try (ZipFile zip = new ZipFile(jar)) {
                return zip.getEntry("net/minecraft/client/PreferredGraphicsApi.class") != null;
            }
        } catch (Throwable t) {
            return false;
        }
    }

    public static String fromStringArray(String[] strArr) {
        StringBuilder builder = new StringBuilder();
        for (int i = 0; i < strArr.length; i++) {
            if (i > 0) builder.append(" ");
            builder.append(strArr[i]);
        }

        return builder.toString();
    }

    private static String[] splitAndFilterEmpty(String argStr, MinecraftAccount profile) {
        List<String> strList = new ArrayList<String>();
        if(profile.username.startsWith("Demo.")) {
            strList.add("--demo");
        }
        for (String arg : argStr.split(" ")) {
            if (!arg.isEmpty()) {
                strList.add(arg);
            }
        }
        return strList.toArray(new String[0]);
    }

    public static String artifactToPath(DependentLibrary library) {
        if (library.downloads != null &&
            library.downloads.artifact != null &&
            library.downloads.artifact.path != null)
            return library.downloads.artifact.path;
        // Handle Maven coordinates with an explicit extension and/or
        // classifier ("net.neoforged:mergetool:1.1.5:api@jar"), which some
        // NeoForge/Forge version JSONs use and which would otherwise produce
        // a path containing the raw "@jar" token.
        String name = library.name;
        String extension = "jar";
        int extAt = name.indexOf('@');
        if (extAt >= 0) {
            extension = name.substring(extAt + 1);
            name = name.substring(0, extAt);
        }
        String[] libInfos = name.split(":");
        String classifier = libInfos.length > 3 && !libInfos[3].isEmpty() ? "-" + libInfos[3] : "";
        return libInfos[0].replaceAll("\\.", "/") + "/" + libInfos[1] + "/" + libInfos[2] + "/" + libInfos[1] + "-" + libInfos[2] + classifier + "." + extension;
    }

/*
    private static String getLWJGL3ClassPath() {
        StringBuilder libStr = new StringBuilder();
        File lwjgl3Folder = new File(Tools.DIR_GAME_NEW, "lwjgl3");
        if (/* info.arguments != null && @lwjgl3Folder.exists()) {
            for (File file: lwjgl3Folder.listFiles()) {
                if (file.getName().endsWith(".jar")) {
                    libStr.append(file.getAbsolutePath() + ":");
                }
            }
            // Remove the ':' at the end
            libStr.setLength(libStr.length() - 1);
        }
        return libStr.toString();
    }
*/
    public static String generateLaunchClassPath(JMinecraftVersionList.Version info) {
        System.out.println("[DEBUG] generateLaunchClassPath: info.id=" + info.id);
        StringBuilder libStr = new StringBuilder(); //versnDir + "/" + version + "/" + version + ".jar:";

        String[] classpath = generateLibClasspath(info);

        // Debug: LWJGL 3 override
        // File lwjgl2Folder = new File(Tools.MAIN_PATH, "lwjgl2");

        /*
         File lwjgl3Folder = new File(Tools.MAIN_PATH, "lwjgl3");
         if (lwjgl3Folder.exists()) {
         for (File file: lwjgl3Folder.listFiles()) {
         if (file.getName().endsWith(".jar")) {
         libStr.append(file.getAbsolutePath() + ":");
         }
         }
         } else if (lwjgl2Folder.exists()) {
         for (File file: lwjgl2Folder.listFiles()) {
         if (file.getName().endsWith(".jar")) {
         libStr.append(file.getAbsolutePath() + ":");
         }
         }
         }
         */

        for (String perJar : classpath) {
            if (!new File(perJar).exists()) {
                System.out.println("Ignored non-exists file: " + perJar);
                continue;
            }
            libStr.append(perJar + ":");
        }
        String jarPath = DIR_HOME_VERSION + "/" + info.id + "/" + info.id + ".jar";
        File jarFile = new File(jarPath);
        System.out.println("[DEBUG] Main JAR: " + jarPath + " exists=" + jarFile.exists() + " size=" + (jarFile.exists() ? jarFile.length() : -1));
        libStr.append(jarPath);

        return libStr.toString();
    }
    
    public static void moveInside(String from, String to) {
        File fromFile = new File(from);
        for (File fromInside : fromFile.listFiles()) {
            moveRecursive(fromInside.getAbsolutePath(), to);
        }
        fromFile.delete();
    }

    public static void moveRecursive(String from, String to) {
        moveRecursive(new File(from), new File(to));
    }

    public static void moveRecursive(File from, File to) {
        File toFrom = new File(to, from.getName());
        try {
            if (from.isDirectory()) {
                for (File child : from.listFiles()) {
                    moveRecursive(child, toFrom);
                }
            }
        } finally {
            from.getParentFile().mkdirs();
            from.renameTo(toFrom);
        }
    }

    public static void preProcessLibraries(DependentLibrary[] libraries) {
        if (libraries == null) return;
        // ASM 9.9.1 is only required to read Java 25 class files (major 69).
        boolean asmBumpAllowed = javaFeatureVersion() >= 25;
        // Ignore some libraries since they are unsupported (jinput, text2speech) or unused (LWJGL)
        // Support for text2speech is not planned, so skip it for now.
        for (int i = 0; i < libraries.length; i++) {
            DependentLibrary libItem = libraries[i];
            if (libItem.name.startsWith("com.mojang:text2speech") ||
                //libItem.name.startsWith("net.java.jinput") ||
                libItem.name.startsWith("net.java.dev.jna:platform:") ||
                libItem.name.startsWith("org.lwjgl") ||
                libItem.name.startsWith("tv.twitch")) {
                    libItem._skip = true;
                    continue;
            }

            String[] libParts = libItem.name.split(":");
            if (libParts.length < 3) {
                System.out.println("Skipping malformed library entry: " + libItem.name);
                libItem._skip = true;
                continue;
            }
            // NeoForge/Forge version JSONs may pin a Maven extension on the
            // version token ("org.ow2.asm:asm-commons:9.8@jar"), so strip
            // "@ext" before splitting or parseInt throws on "8@jar".
            String versionToken = libParts[2];
            int extAt = versionToken.indexOf('@');
            if (extAt >= 0) versionToken = versionToken.substring(0, extAt);
            String[] version = versionToken.split("\\.");
            if (libItem.name.startsWith("net.java.dev.jna:jna:")) {
                // Special handling for LabyMod 1.8.9 and Forge 1.12.2(?)
                // we have libjnidispatch 5.13.0 in Frameworks directory
                if (parseLeadingInt(version, 0, -1) >= 5 && parseLeadingInt(version, 1, -1) >= 13) continue;
                //System.out.println("Library " + libItem.name + " has been changed to version 5.13.0");
                
createLibraryInfo(libItem);
                libItem.name = "net.java.dev.jna:jna:5.13.0";
                libItem.downloads.artifact.path = "net/java/dev/jna/jna/5.13.0/jna-5.13.0.jar";
                libItem.downloads.artifact.url = "https://libraries.minecraft.net/net/java/dev/jna/jna/5.13.0/jna-5.13.0.jar";
            } else if (libItem.name.startsWith("org.ow2.asm:asm-all:")) {
                if(parseLeadingInt(version, 0, -1) >= 5) continue;
                //System.out.println("Library " + libItem.name + " has been changed to version 5.0.4");
                createLibraryInfo(libItem);
                libItem.name = "org.ow2.asm:asm-all:5.0.4";
                libItem.url = null;
                libItem.downloads.artifact.path = "org/ow2/asm/asm-all/5.0.4/asm-all-5.0.4.jar";
                libItem.downloads.artifact.sha1 = "e6244859997b3d4237a552669279780876228909";
                libItem.downloads.artifact.url = "https://repo1.maven.org/maven2/org/ow2/asm/asm-all/5.0.4/asm-all-5.0.4.jar";
            } else if (asmBumpAllowed && (libItem.name.startsWith("org.ow2.asm:asm:") ||
                       libItem.name.startsWith("org.ow2.asm:asm-analysis:") ||
                       libItem.name.startsWith("org.ow2.asm:asm-commons:") ||
                       libItem.name.startsWith("org.ow2.asm:asm-tree:") ||
                       libItem.name.startsWith("org.ow2.asm:asm-util:"))) {
                // Replace ASM < 9.9.1 with 9.9.1 for Java 25 class file support (major version 69).
                // 9.7.1 (used by Quilt meta and NeoForge < 26.2) cannot read Java 25 class files.
                // Only do this on a Java 25+ runtime: NeoForge 20.4 puts the original ASM
                // jars on its -p module path, so bumping only the classpath copy creates a
                // second module named org.objectweb.asm.tree.analysis and bootstraplauncher
                // dies with "reads more than one module named ...".
                if (version.length >= 2) {
                    int major = parseLeadingInt(version, 0, -1);
                    int minor = parseLeadingInt(version, 1, -1);
                    int patch = parseLeadingInt(version, 2, 0);
                    if (major > 9 || (major == 9 && minor > 9) || (major == 9 && minor == 9 && patch >= 1)) {
                        continue;
                    }
                }
                String asmArtifact = libParts[1];
                createLibraryInfo(libItem);
                libItem.name = "org.ow2.asm:" + asmArtifact + ":9.9.1";
                libItem.url = "https://repo1.maven.org/maven2/";
                libItem.downloads.artifact.path = "org/ow2/asm/" + asmArtifact + "/9.9.1/" + asmArtifact + "-9.9.1.jar";
                libItem.downloads.artifact.url = "https://repo1.maven.org/maven2/org/ow2/asm/" + asmArtifact + "/9.9.1/" + asmArtifact + "-9.9.1.jar";
            }
        }
    }

    // java.specification.version without Runtime.version() (Java 8 target).
    private static int javaFeatureVersion() {
        String version = System.getProperty("java.specification.version", "8");
        try {
            if (version.startsWith("1.")) version = version.substring(2);
            int dot = version.indexOf('.');
            return Integer.parseInt(dot >= 0 ? version.substring(0, dot) : version);
        } catch (Throwable t) {
            return 8;
        }
    }

    // Reads the leading integer of version[index] ("8@jar" -> 8, "9-beta"
    // -> 9) and returns fallback when there is no numeric prefix at all.
    private static int parseLeadingInt(String[] version, int index, int fallback) {
        if (version == null || index < 0 || index >= version.length) return fallback;
        String token = version[index];
        int end = 0;
        while (end < token.length() && Character.isDigit(token.charAt(end))) end++;
        if (end == 0) return fallback;
        try {
            return Integer.parseInt(token.substring(0, end));
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private static void createLibraryInfo(DependentLibrary library) {
        if(library.downloads == null || library.downloads.artifact == null)
            library.downloads = new DependentLibrary.LibraryDownloads(new MinecraftLibraryArtifact());
    }

    public static String[] generateLibClasspath(JMinecraftVersionList.Version info) {
        List<String> libDir = new ArrayList<String>();

        preProcessLibraries(info.libraries);
        for (DependentLibrary libItem : info.libraries) {
            if (libItem._skip) continue;
            String fullPath = Tools.DIR_HOME_LIBRARY + "/" + artifactToPath(libItem);
            if (!libDir.contains(fullPath)) {
                libDir.add(fullPath);
            }
        }
        // net.minecraft:launchwrapper:1.12 is required by Mixin's service
        // discovery (MixinServiceLaunchWrapper must be instantiable) but is
        // missing from the downloaded instance profiles. PojavLauncher copies
        // the bundled jar here; append it if present.
        File launchWrapperJar = new File(Tools.DIR_HOME_LIBRARY + "/net/minecraft/launchwrapper/1.12/launchwrapper-1.12.jar");
        if (launchWrapperJar.exists() && !libDir.contains(launchWrapperJar.getAbsolutePath())) {
            libDir.add(launchWrapperJar.getAbsolutePath());
        }
        // Forge 26.x keeps the "forge" system mod inside the *-universal.jar
        // artifact, but the installed instance version JSON omits that
        // classifier entry, so the jar never lands on the classpath and FML
        // aborts with "Failed to find system mod: forge". Append every
        // *-universal.jar shipped under libraries/net/minecraftforge/forge/.
        // Only for Forge-family instances: doing this unconditionally put the
        // 1.20.1 Forge universal jar on LabyMod 26.3's classpath and injected
        // foreign net.minecraftforge/FML classes into it.
        File forgeLibRoot = new File(Tools.DIR_HOME_LIBRARY + "/net/minecraftforge/forge");
        if (isForgeFamily(info) && forgeLibRoot.isDirectory()) {
            File[] forgeVersionDirs = forgeLibRoot.listFiles();
            if (forgeVersionDirs != null) {
                for (File forgeVersionDir : forgeVersionDirs) {
                    if (!forgeVersionDir.isDirectory()) continue;
                    File[] forgeJars = forgeVersionDir.listFiles();
                    if (forgeJars == null) continue;
                    for (File forgeJar : forgeJars) {
                        if (forgeJar.getName().endsWith("-universal.jar")
                                && !libDir.contains(forgeJar.getAbsolutePath())) {
                            libDir.add(forgeJar.getAbsolutePath());
                        }
                    }
                }
            }
        }
        return libDir.toArray(new String[0]);
    }

    // True for Forge/NeoForge instances (whose launch needs the Forge
    // *-universal.jar on the classpath). Deliberately ignores unrelated
    // net.minecraftforge artifacts such as srgutils, which LabyMod ships too.
    private static boolean isForgeFamily(JMinecraftVersionList.Version info) {
        String id = info.id == null ? "" : info.id.toLowerCase(java.util.Locale.ROOT);
        String mainClass = info.mainClass == null ? "" : info.mainClass.toLowerCase(java.util.Locale.ROOT);
        if (id.contains("forge") || mainClass.contains("bootstraplauncher") || mainClass.contains("modlauncher")) {
            return true;
        }
        if (info.libraries != null) {
            for (DependentLibrary lib : info.libraries) {
                String name = lib.name;
                if (name == null) continue;
                if (name.startsWith("net.minecraftforge:forge:")
                        || name.startsWith("net.neoforged:neoforge:")
                        || name.startsWith("net.neoforged:forge:")) {
                    return true;
                }
            }
        }
        return false;
    }

    public static JMinecraftVersionList.Version getVersionInfo(String versionName) {
        try {
            System.out.println("[DEBUG] getVersionInfo: loading version " + versionName);
            JMinecraftVersionList.Version version = Tools.GLOBAL_GSON.fromJson(read(DIR_HOME_VERSION + "/" + versionName + "/" + versionName + ".json"), JMinecraftVersionList.Version.class);
            System.out.println("[DEBUG] Raw version: id=" + version.id + " inheritsFrom=" + version.inheritsFrom + " assets=" + version.assets + " mainClass=" + version.mainClass);
            
            // Resolve the full inheritsFrom chain recursively
            if (version.inheritsFrom != null && !version.inheritsFrom.equals(version.id)) {
                version = resolveInheritsChain(version, new HashSet<String>());
            }
            
            System.out.println("[DEBUG] Merged version: id=" + version.id + " inheritsFrom=" + version.inheritsFrom + " assets=" + version.assets + " mainClass=" + version.mainClass + " logging=" + (version.logging != null ? version.logging.client != null ? version.logging.client.file != null ? version.logging.client.file.id : "noFile" : "noClient" : "null"));
            
            preProcessLibraries(version.libraries);
            
            return version;
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
    }
    
    private static JMinecraftVersionList.Version resolveInheritsChain(JMinecraftVersionList.Version child, Set<String> seen) throws IOException {
        if (child.inheritsFrom == null || child.inheritsFrom.equals(child.id) || seen.contains(child.inheritsFrom)) {
            return child;
        }
        seen.add(child.inheritsFrom);
        
        JMinecraftVersionList.Version parent = Tools.GLOBAL_GSON.fromJson(
            read(DIR_HOME_VERSION + "/" + child.inheritsFrom + "/" + child.inheritsFrom + ".json"),
            JMinecraftVersionList.Version.class);
        
        // Recursively resolve grandparent first
        if (parent.inheritsFrom != null && !parent.inheritsFrom.equals(parent.id)) {
            parent = resolveInheritsChain(parent, seen);
        }
        
        // Merge child's fields into parent (keep child id so jar path resolves correctly)
        insertSafety(parent, child,
                     "id", "assetIndex", "assets",
                     "mainClass", "minecraftArguments",
                     "releaseTime", "time", "type"
                     );

        // Merge libraries: child's libs override parent's libs by name
        List<DependentLibrary> parentLibList = new ArrayList<>(Arrays.asList(parent.libraries));
        for (DependentLibrary library : child.libraries) {
            if (library.name == null || !library.name.contains(":")) continue;
            String libGroup = library.name.substring(0, library.name.lastIndexOf(":"));
            int matchedIdx = -1;
            for (int i = 0; i < parentLibList.size(); i++) {
                String parentLibName = parentLibList.get(i).name;
                if (parentLibName != null && parentLibName.contains(":")) {
                    String parentLibGroup = parentLibName.substring(0, parentLibName.lastIndexOf(":"));
                    if (libGroup.equals(parentLibGroup)) {
                        matchedIdx = i;
                        break;
                    }
                }
            }
            if (matchedIdx >= 0) {
                parentLibList.set(matchedIdx, library);
            } else {
                parentLibList.add(library);
            }
        }
        parent.libraries = parentLibList.toArray(new DependentLibrary[0]);

        // Merge arguments for Minecraft 1.13+
        if (parent.arguments != null && child.arguments != null) {
            List totalArgList = new ArrayList();
            totalArgList.addAll(Arrays.asList(parent.arguments.game));
            
            int nskip = 0;
            for (int i = 0; i < child.arguments.game.length; i++) {
                if (nskip > 0) {
                    nskip--;
                    continue;
                }
                
                Object perCustomArg = child.arguments.game[i];
                if (perCustomArg instanceof String) {
                    String perCustomArgStr = (String) perCustomArg;
                    if (perCustomArgStr.startsWith("--") && totalArgList.contains(perCustomArgStr)) {
                        perCustomArg = child.arguments.game[i + 1];
                        if (perCustomArg instanceof String) {
                            perCustomArgStr = (String) perCustomArg;
                            if (!perCustomArgStr.startsWith("--")) {
                                nskip++;
                            }
                        }
                    } else {
                        totalArgList.add(perCustomArgStr);
                    }
                } else if (!totalArgList.contains(perCustomArg)) {
                    totalArgList.add(perCustomArg);
                }
            }

            parent.arguments.game = totalArgList.toArray(new Object[0]);
        }

        return parent;
    }

    // Prevent NullPointerException
    private static void insertSafety(JMinecraftVersionList.Version targetVer, JMinecraftVersionList.Version fromVer, String... keyArr) {
        for (String key : keyArr) {
            Object value = null;
            try {
                Field fieldA = fromVer.getClass().getField(key);
                value = fieldA.get(fromVer);
                if (((value instanceof String) && !((String) value).isEmpty()) || value != null) {
                    Field fieldB = targetVer.getClass().getField(key);
                    fieldB.set(targetVer, value);
                }
            } catch (Throwable th) {
                System.err.println("Unable to insert " + key + "=" + value);
                th.printStackTrace();
            }
        }
    }
    
    public static String convertStream(InputStream inputStream) throws IOException {
        return convertStream(inputStream, Charset.forName("UTF-8"));
    }
    
    public static String convertStream(InputStream inputStream, Charset charset) throws IOException {
        String out = "";
        int len;
        byte[] buf = new byte[512];
        while((len = inputStream.read(buf))!=-1) {
            out += new String(buf,0,len,charset);
        }
        return out;
    }

    public static void copy(final InputStream input, final OutputStream output) throws IOException {
        final byte[] buffer = new byte[8192];
        int n = 0;
        while ((n = input.read(buffer)) != -1) {
            output.write(buffer, 0, n);
        }
    }

    public static File lastFileModified(String dir) {
        File fl = new File(dir);

        File[] files = fl.listFiles(new FileFilter() {
                public boolean accept(File file) {
                    return file.isFile();
                }
            });

        long lastMod = Long.MIN_VALUE;
        File choice = null;
        for (File file : files) {
            if (file.lastModified() > lastMod) {
                choice = file;
                lastMod = file.lastModified();
            }
        }

        return choice;
    }

    public static String read(InputStream is) throws IOException {
        String out = "";
        int len;
        byte[] buf = new byte[512];
        while((len = is.read(buf))!=-1) {
            out += new String(buf,0,len);
        }
        return out;
    }

    public static String read(String path) throws IOException {
        return read(new FileInputStream(path));
    }

    public static void write(String path, byte[] content) throws IOException
    {
        File outPath = new File(path);
        outPath.getParentFile().mkdirs();
        outPath.createNewFile();

        BufferedOutputStream fos = new BufferedOutputStream(new FileOutputStream(path));
        fos.write(content, 0, content.length);
        fos.close();
    }

    public static void write(String path, String content) throws IOException {
        write(path, content.getBytes());
    }

    // ==================== Distant Horizons Fix ====================
    // Distant Horizons ships its zstd native inside its own jar
    // (darwin/aarch64/libzstd-jni_dh-<version>.dylib). On iOS that library is
    // a macOS binary, so the launcher has to patch its platform and re-sign it
    // before dyld accepts it - that happens natively in the dlopen hook
    // (PLPatchMachOPlatformForFile) whenever the library is loaded.
    //
    // The launcher pre-extracts the native into a persistent directory that is
    // part of java.library.path, so zstd-jni finds it with System.loadLibrary()
    // instead of unpacking an unsigned copy into the temp directory first.
    // The file name has to match the one the jar ships, otherwise the lookup
    // fails and zstd-jni falls back to the temp directory copy.

    private static final String DH_MOD_ID = "distanthorizons";
    private static final String ZSTD_LIB_KEYWORD = "zstd-jni";

    /**
     * Detect if a mod with the given keyword is in the library list.
     */
    public static boolean hasModLibrary(JMinecraftVersionList.Version versionInfo, String keyword) {
        String kw = keyword.toLowerCase();
        if (versionInfo != null && versionInfo.libraries != null) {
            for (DependentLibrary lib : versionInfo.libraries) {
                if (lib.name != null && lib.name.toLowerCase().contains(kw)) {
                    return true;
                }
            }
        }
        // Fallback: the mod jar may have been dropped manually into the
        // instance's mods folder instead of the version libraries.
        String[] modDirs = {DIR_GAME_PROFILE + "/mods", DIR_GAME_PROFILE + "/.minecraft/mods"};
        for (String dirPath : modDirs) {
            File dir = new File(dirPath);
            if (!dir.isDirectory()) continue;
            File[] jars = dir.listFiles((d, name) -> name.endsWith(".jar"));
            if (jars == null) continue;
            for (File jar : jars) {
                if (jar.getName().toLowerCase().contains(kw)) {
                    return true;
                }
            }
        }
        return false;
    }

    /**
     * Detect if Distant Horizons mod is installed: either in the version
     * library list (Forge-style) or dropped manually into the instance's
     * mods folder (Fabric/Quilt).
     */
    public static boolean hasDistantHorizonsMod(JMinecraftVersionList.Version versionInfo) {
        if (versionInfo != null && versionInfo.libraries != null) {
            for (DependentLibrary lib : versionInfo.libraries) {
                if (lib.name != null && lib.name.toLowerCase().contains(DH_MOD_ID)) {
                    return true;
                }
            }
        }
        String[] modDirs = {DIR_GAME_PROFILE + "/mods", DIR_GAME_PROFILE + "/.minecraft/mods"};
        for (String dirPath : modDirs) {
            File dir = new File(dirPath);
            if (!dir.isDirectory()) continue;
            File[] jars = dir.listFiles((d, name) -> name.endsWith(".jar"));
            if (jars == null) continue;
            for (File jar : jars) {
                if (jar.getName().toLowerCase().contains("distant")) {
                    return true;
                }
            }
        }
        return false;
    }

    /**
     * Extract the zstd-jni native library of Distant Horizons.
     * Returns the directory containing the library, or null if failed.
     *
     * The library is not signed here: the launcher patches the platform and
     * rebuilds the ad-hoc signature natively when the library is loaded, so
     * the copy that ships in the jar stays the single source of truth.
     */
    public static String prepareDistantHorizonsNativeLib(JMinecraftVersionList.Version versionInfo) {
        if (!hasDistantHorizonsMod(versionInfo)) {
            System.err.println("[DH Fix] Distant Horizons mod not found in version libraries or mods folder");
            return null;
        }

        System.out.println("[DH Fix] Distant Horizons detected, preparing native library...");

        // Find DH jar in libraries
        String dhJarPath = findDhJarPath(versionInfo);
        if (dhJarPath == null) {
            System.err.println("[DH Fix] Could not find Distant Horizons jar");
            return null;
        }

        // Extract library to the hidden app data directory (persistent, so the
        // patched + re-signed copy survives the next launch)
        String hiddenHome = System.getenv("POJAV_HIDDEN_HOME");
        if (hiddenHome == null || hiddenHome.isEmpty()) {
            hiddenHome = DIR_APP_DATA + "/.amethyst";
        }
        File extractDir = new File(hiddenHome, "dh_natives");
        if (!extractDir.exists()) {
            extractDir.mkdirs();
        }

        // The jar ships libzstd-jni_dh-<version>.dylib; zstd-jni looks the
        // library up by that exact name, so it has to be kept.
        String libName;
        try (JarFile jar = new JarFile(dhJarPath)) {
            ZipEntry entry = findLibEntry(jar, ZSTD_LIB_KEYWORD);
            if (entry == null) {
                System.err.println("[DH Fix] No zstd-jni library found in DH jar");
                return null;
            }
            libName = entry.getName();
            int slash = libName.lastIndexOf('/');
            if (slash >= 0) {
                libName = libName.substring(slash + 1);
            }
        } catch (IOException e) {
            System.err.println("[DH Fix] Could not read DH jar: " + e.getMessage());
            return null;
        }

        File targetLib = new File(extractDir, libName);
        if (targetLib.exists()) {
            System.out.println("[DH Fix] Library already exists at: " + targetLib.getAbsolutePath());
        } else {
            if (!extractNativeLibFromJar(dhJarPath, targetLib)) {
                System.err.println("[DH Fix] Failed to extract native library from DH jar");
                return null;
            }
        }

        System.out.println("[DH Fix] DH native library ready at: " + targetLib.getAbsolutePath());
        return extractDir.getAbsolutePath();
    }

    private static String findDhJarPath(JMinecraftVersionList.Version versionInfo) {
        if (versionInfo.libraries != null) {
            for (DependentLibrary lib : versionInfo.libraries) {
                if (lib.name != null && lib.name.toLowerCase().contains(DH_MOD_ID)) {
                    String artifactPath = artifactToPath(lib);
                    File jarFile = new File(DIR_HOME_LIBRARY, artifactPath);
                    if (jarFile.exists()) {
                        return jarFile.getAbsolutePath();
                    }
                }
            }
        }
        // Fallback: the mod jar may have been dropped manually into the
        // instance's mods folder instead of the version libraries.
        String[] modDirs = {DIR_GAME_PROFILE + "/mods", DIR_GAME_PROFILE + "/.minecraft/mods"};
        for (String dirPath : modDirs) {
            File dir = new File(dirPath);
            if (!dir.isDirectory()) continue;
            File[] jars = dir.listFiles((d, name) -> name.endsWith(".jar"));
            if (jars == null) continue;
            for (File jar : jars) {
                if (jar.getName().toLowerCase().contains("distant")) {
                    return jar.getAbsolutePath();
                }
            }
        }
        return null;
    }

    private static boolean extractNativeLibFromJar(String jarPath, File targetLib) {
        try (JarFile jar = new JarFile(jarPath)) {
            ZipEntry entry = findLibEntry(jar, ZSTD_LIB_KEYWORD);
            if (entry == null) {
                System.err.println("[DH Fix] No zstd-jni library found in DH jar");
                return false;
            }

            System.out.println("[DH Fix] Extracting " + entry.getName() + " from DH jar");
            try (InputStream is = jar.getInputStream(entry);
                 FileOutputStream fos = new FileOutputStream(targetLib)) {
                byte[] buffer = new byte[8192];
                int len;
                while ((len = is.read(buffer)) > 0) {
                    fos.write(buffer, 0, len);
                }
            }
            return true;
        } catch (IOException e) {
            System.err.println("[DH Fix] Error extracting library: " + e.getMessage());
            e.printStackTrace();
            return false;
        }
    }

    private static ZipEntry findLibEntry(JarFile jar, String keyword) {
        java.util.jar.JarEntry fallback = null;
        for (java.util.Enumeration<java.util.jar.JarEntry> e = jar.entries(); e.hasMoreElements(); ) {
            java.util.jar.JarEntry entry = e.nextElement();
            String name = entry.getName().toLowerCase();
            if (name.contains(keyword.toLowerCase()) && name.endsWith(".dylib")) {
                if (name.contains("aarch64") || name.contains("arm64")) {
                    return entry;
                }
                if (fallback == null) fallback = entry;
            }
        }
        return fallback;
    }
}
