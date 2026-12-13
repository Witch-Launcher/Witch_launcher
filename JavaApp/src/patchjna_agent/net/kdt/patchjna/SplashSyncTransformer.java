package net.kdt.patchjna;

import java.io.ByteArrayOutputStream;
import java.lang.instrument.ClassFileTransformer;
import java.security.ProtectionDomain;

/**
 * Makes Forge 1.12's SplashProgress safe and animated on GL4ES.
 *
 * Bytecode changes, none of which need new stack map frames:
 *
 * 1) net.minecraftforge.fml.client.SplashProgress$2.run():
 *    - the outer "while (!done)" loop back-edge is retargeted past the loop, so
 *      each run() call renders exactly one frame and falls into the handoff;
 *    - the trailing clearGL() call is replaced by SplashSync.endFrame(), which
 *      only performs clearGL() on the first call;
 *    - the texture/font construction is replaced by cached init helpers, so
 *      repeated frames do not leak a new texture set every time.
 *
 * 2) net.minecraftforge.fml.client.SplashProgress.start(): the
 *    "thread.start()" call is redirected to SplashSync.runSplash(Thread),
 *    which runs the first frame on the client thread. No second GL thread.
 *
 * 3) net.minecraftforge.fml.common.ProgressManager and
 *    ProgressManager$ProgressBar: FMLCommonHandler.processWindowMessages()
 *    calls are replaced by SplashSync.afterProgress(Object). On non-Windows
 *    that method is a no-op in Forge, so nothing is lost; on our side it
 *    renders the next splash frame after the progress bar changed.
 */
final class SplashSyncTransformer implements ClassFileTransformer {

    private static final String SPLASH = "net/minecraftforge/fml/client/SplashProgress";
    private static final String SPLASH_RUNNER = SPLASH + "$2";
    private static final String PROGRESS_MANAGER = "net/minecraftforge/fml/common/ProgressManager";
    private static final String PROGRESS_BAR = PROGRESS_MANAGER + "$ProgressBar";

    private static final String SYNC = "net/kdt/patchjna/SplashSync";
    private static final String FML_HANDLER = "net/minecraftforge/fml/common/FMLCommonHandler";

    private static final String[] INIT_NAMES = {
            "initFontTexture", "initLogoTexture", "initForgeTexture", "initFontRenderer"
    };
    private static final String[] INIT_DESCS = {
            "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
            "(Ljava/lang/Object;Ljava/lang/Object;Z)Ljava/lang/Object;",
            "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
            "()Ljava/lang/Object;"
    };

    public byte[] transform(ClassLoader loader, String className, Class<?> classBeingRedefined,
                            ProtectionDomain protectionDomain, byte[] classfileBuffer) {
        if (SPLASH_RUNNER.equals(className)) {
            RunPatch patch = patchRun(classfileBuffer);
            if (patch != null) {
                SplashSync.setRunPatched(true);
                SplashSync.setEndFramePatched(patch.endFrame);
                SplashSync.setSetupCached(patch.setup);
                System.out.println("[SplashSync] SplashProgress$2.run() patched: one frame per call, endFrame="
                        + patch.endFrame + ", setupCache=" + patch.setup);
                return patch.bytes;
            }
            SplashSync.setRunPatched(false);
            SplashSync.setEndFramePatched(false);
            SplashSync.setSetupCached(false);
            System.out.println("[SplashSync] WARN SplashProgress$2.run() shape not recognized; splash will be prepared without frames");
        } else if (SPLASH.equals(className)) {
            byte[] patched = patchThreadStart(classfileBuffer);
            if (patched != null) {
                System.out.println("[SplashSync] SplashProgress.start() runs splash synchronously on client thread");
                return patched;
            }
            System.out.println("[SplashSync] WARN SplashProgress.start() shape not recognized; left untouched");
        } else if (PROGRESS_MANAGER.equals(className)) {
            byte[] patched = patchProgress(classfileBuffer, true);
            if (patched != null) {
                System.out.println("[SplashSync] ProgressManager hook installed");
                return patched;
            }
        } else if (PROGRESS_BAR.equals(className)) {
            byte[] patched = patchProgress(classfileBuffer, false);
            if (patched != null) {
                System.out.println("[SplashSync] ProgressBar hook installed");
                return patched;
            }
        }
        return null;
    }

    /* ------------------------------------------------------------------ */
    /* SplashProgress$2.run(): one frame + cached setup + endFrame.        */
    /* ------------------------------------------------------------------ */

    private static final class RunPatch {
        final byte[] bytes;
        final boolean endFrame;
        final boolean setup;

        RunPatch(byte[] bytes, boolean endFrame, boolean setup) {
            this.bytes = bytes;
            this.endFrame = endFrame;
            this.setup = setup;
        }
    }

    private static RunPatch patchRun(byte[] original) {
        try {
            ClassFile cf = new ClassFile(original);
            MethodInfo run = cf.findMethod("run", "()V");
            if (run == null || run.code == null) return null;

            byte[] code = run.code;
            int head = -1;
            int exit = -1;
            for (int pc = 0; pc < code.length; ) {
                int op = code[pc] & 0xFF;
                if (op == 0xB8 && isAccess400(cf, u2(code, pc + 1))) {
                    head = pc;
                    if (pc + 5 <= code.length && (code[pc + 3] & 0xFF) == 0x9A) {
                        exit = pc + 3 + s2(code, pc + 4);
                    }
                    break;
                }
                pc += insnLen(code, pc);
            }
            if (head < 0 || exit < 0) return null;

            int backEdge = -1;
            for (int pc = 0; pc < code.length; ) {
                int op = code[pc] & 0xFF;
                int len = insnLen(code, pc);
                if (op == 0xA7 && pc + len <= code.length) {
                    int target = pc + s2(code, pc + 1);
                    if (target == head) {
                        if (backEdge >= 0) return null;
                        backEdge = pc;
                    }
                }
                pc += len;
            }
            if (backEdge < 0) return null;

            int clearRef = cf.findMethodRef(SPLASH_RUNNER, "clearGL", "()V");
            int clearCall = -1;
            if (clearRef >= 0) {
                for (int pc = exit; pc < code.length; ) {
                    int op = code[pc] & 0xFF;
                    if (op == 0xB7 && u2(code, pc + 1) == clearRef) {
                        clearCall = pc;
                        break;
                    }
                    pc += insnLen(code, pc);
                }
            }

            Site[] sites = findSetupSites(cf, code);
            boolean endFrame = clearCall >= 0;
            boolean setup = sites != null;
            if (!endFrame && !setup) {
                byte[] loopOnly = original.clone();
                patchBackEdge(run, loopOnly, backEdge, exit);
                return new RunPatch(loopOnly, false, false);
            }

            int base = cf.cpCount;
            String[] names = new String[(endFrame ? 1 : 0) + (setup ? 4 : 0)];
            String[] descs = new String[names.length];
            int[] refs = new int[names.length];
            int at = 0;
            int endFrameRef = -1;
            if (endFrame) {
                names[at] = "endFrame";
                descs[at] = "(Ljava/lang/Object;)V";
                refs[at] = base + 5 + 4 * at;
                endFrameRef = refs[at];
                at++;
            }
            int[] initRefs = new int[4];
            if (setup) {
                for (int i = 0; i < 4; i++) {
                    names[at] = INIT_NAMES[i];
                    descs[at] = INIT_DESCS[i];
                    refs[at] = base + 5 + 4 * at;
                    initRefs[i] = refs[at];
                    at++;
                }
            }

            byte[] out = original.clone();
            patchBackEdge(run, out, backEdge, exit);
            if (endFrame) {
                int off = run.codeOffset + clearCall;
                out[off] = (byte) 0xB8;
                out[off + 1] = (byte) (endFrameRef >> 8);
                out[off + 2] = (byte) endFrameRef;
            }
            if (setup) {
                applySetup(run, out, sites, initRefs);
            }
            return new RunPatch(appendMethods(out, cf, names, descs), endFrame, setup);
        } catch (Throwable t) {
            System.out.println("[SplashSync] run() patch failed: " + t);
            t.printStackTrace();
            return null;
        }
    }

    private static void patchBackEdge(MethodInfo run, byte[] out, int backEdge, int exit) {
        out[run.codeOffset + backEdge + 1] = (byte) ((exit - backEdge) >> 8);
        out[run.codeOffset + backEdge + 2] = (byte) (exit - backEdge);
    }

    private static boolean isAccess400(ClassFile cf, int methodRefIndex) {
        return "access$400".equals(cf.methodName(methodRefIndex))
                && "()Z".equals(cf.methodDesc(methodRefIndex));
    }

    private static final class Site {
        int newPc;
        int dupPc;
        int invPc;
        int setterPc;
        int popPc;
        int initIndex;
    }

    private static Site[] findSetupSites(ClassFile cf, byte[] code) {
        Site[] sites = new Site[4];
        int found = 0;
        for (int pc = 0; pc < code.length; ) {
            int op = code[pc] & 0xFF;
            if (op == 0xBB) {
                int clsIdx = u2(code, pc + 1);
                if (clsIdx <= 0 || clsIdx >= cf.classToUtf8.length || cf.classToUtf8[clsIdx] == 0) {
                    pc += insnLen(code, pc);
                    continue;
                }
                String cls = cf.utf8[cf.classToUtf8[clsIdx]];
                boolean texture = "net/minecraftforge/fml/client/SplashProgress$Texture".equals(cls);
                boolean fontRenderer = "net/minecraftforge/fml/client/SplashProgress$SplashFontRenderer".equals(cls);
                if (texture || fontRenderer) {
                    if (pc + 4 > code.length || (code[pc + 3] & 0xFF) != 0x59) return null;
                    int inv = -1;
                    for (int q = pc + 4; q < code.length; ) {
                        int qop = code[q] & 0xFF;
                        if (qop == 0xB7) {
                            int ref = u2(code, q + 1);
                            String owner = cf.utf8[cf.classToUtf8[cf.refClass[ref]]];
                            if (cls.equals(owner) && "<init>".equals(cf.methodName(ref))) {
                                inv = q;
                                break;
                            }
                        }
                        q += insnLen(code, q);
                    }
                    if (inv < 0) return null;
                    int setter = inv + 3;
                    if (setter + 3 > code.length || (code[setter] & 0xFF) != 0xB8) return null;
                    String setterName = cf.methodName(u2(code, setter + 1));
                    int idx;
                    if ("access$002".equals(setterName)) idx = 0;
                    else if ("access$102".equals(setterName)) idx = 1;
                    else if ("access$202".equals(setterName)) idx = 2;
                    else if ("access$302".equals(setterName)) idx = 3;
                    else return null;
                    if (texture && idx == 3) return null;
                    if (fontRenderer && idx != 3) return null;
                    int popPc = setter + 3;
                    if (popPc >= code.length || (code[popPc] & 0xFF) != 0x57) return null;
                    if (sites[idx] != null) return null;
                    Site site = new Site();
                    site.newPc = pc;
                    site.dupPc = pc + 3;
                    site.invPc = inv;
                    site.setterPc = setter;
                    site.popPc = popPc;
                    site.initIndex = idx;
                    sites[idx] = site;
                    found++;
                }
            }
            pc += insnLen(code, pc);
        }
        return found == 4 ? sites : null;
    }

    private static void applySetup(MethodInfo run, byte[] out, Site[] sites, int[] initRefs) {
        for (int i = 0; i < 4; i++) {
            Site site = sites[i];
            int off = run.codeOffset + site.newPc;
            out[off] = 0x01;
            out[off + 1] = 0x00;
            out[off + 2] = 0x00;
            out[run.codeOffset + site.dupPc] = 0x00;
            int inv = run.codeOffset + site.invPc;
            out[inv] = (byte) 0xB8;
            out[inv + 1] = (byte) (initRefs[i] >> 8);
            out[inv + 2] = (byte) initRefs[i];
            int setter = run.codeOffset + site.setterPc;
            out[setter] = 0x57;
            out[setter + 1] = 0x00;
            out[setter + 2] = 0x00;
        }
    }

    /* ------------------------------------------------------------------ */
    /* ProgressManager / ProgressBar: processWindowMessages -> afterProgress. */
    /* ------------------------------------------------------------------ */

    private static byte[] patchProgress(byte[] original, boolean manager) {
        try {
            ClassFile cf = new ClassFile(original);
            int pwm = cf.findMethodRef(FML_HANDLER, "processWindowMessages", "()V");
            if (pwm < 0) return null;

            MethodInfo[] targets;
            if (manager) {
                targets = new MethodInfo[]{
                        cf.findMethod("push", "(Ljava/lang/String;IZ)Lnet/minecraftforge/fml/common/ProgressManager$ProgressBar;"),
                        cf.findMethod("pop", "(Lnet/minecraftforge/fml/common/ProgressManager$ProgressBar;)V")
                };
            } else {
                targets = new MethodInfo[]{
                        cf.findMethod("step", "(Ljava/lang/String;)V")
                };
            }

            int afterRef = cf.cpCount + 5;
            byte[] out = original.clone();
            int patched = 0;
            for (MethodInfo target : targets) {
                if (target == null || target.code == null) continue;
                byte[] code = target.code;
                for (int pc = 0; pc < code.length; ) {
                    int op = code[pc] & 0xFF;
                    if (op == 0xB6 && u2(code, pc + 1) == pwm) {
                        int off = target.codeOffset + pc;
                        out[off] = (byte) 0xB8;
                        out[off + 1] = (byte) (afterRef >> 8);
                        out[off + 2] = (byte) afterRef;
                        patched++;
                    }
                    pc += insnLen(code, pc);
                }
            }
            if (patched == 0) return null;
            return appendMethods(out, cf, new String[]{"afterProgress"}, new String[]{"(Ljava/lang/Object;)V"});
        } catch (Throwable t) {
            System.out.println("[SplashSync] progress hook patch failed: " + t);
            t.printStackTrace();
            return null;
        }
    }

    /* ------------------------------------------------------------------ */
    /* SplashProgress.start(): Thread.start() -> SplashSync.runSplash.     */
    /* ------------------------------------------------------------------ */

    private static byte[] patchThreadStart(byte[] original) {
        try {
            ClassFile cf = new ClassFile(original);
            MethodInfo start = cf.findMethod("start", "()V");
            if (start == null || start.code == null) return null;

            int startRef = cf.findMethodRef("java/lang/Thread", "start", "()V");
            if (startRef < 0) return null;

            int callAt = -1;
            byte[] code = start.code;
            for (int pc = 0; pc < code.length; ) {
                int op = code[pc] & 0xFF;
                if (op == 0xB6 && u2(code, pc + 1) == startRef) {
                    if (callAt >= 0) return null;
                    callAt = pc;
                }
                pc += insnLen(code, pc);
            }
            if (callAt < 0) return null;

            int newCpCount = cf.cpCount + 6;
            int utfSync = cf.cpCount;
            int clsSync = utfSync + 1;
            int utfRun = utfSync + 2;
            int utfDesc = utfSync + 3;
            int natRun = utfSync + 4;
            int refRun = utfSync + 5;

            byte[] appended = concat(
                    utf8("net/kdt/patchjna/SplashSync"),
                    new byte[]{0x07, (byte) (utfSync >> 8), (byte) utfSync},
                    utf8("runSplash"),
                    utf8("(Ljava/lang/Thread;)V"),
                    new byte[]{0x0C,
                            (byte) (utfRun >> 8), (byte) utfRun,
                            (byte) (utfDesc >> 8), (byte) utfDesc},
                    new byte[]{0x0A,
                            (byte) (clsSync >> 8), (byte) clsSync,
                            (byte) (natRun >> 8), (byte) natRun}
            );

            byte[] out = original.clone();
            int insn = start.codeOffset + callAt;
            out[insn] = (byte) 0xB8;
            out[insn + 1] = (byte) (refRun >> 8);
            out[insn + 2] = (byte) refRun;

            ByteArrayOutputStream result = new ByteArrayOutputStream(out.length + appended.length + 2);
            result.write(out, 0, 8);
            result.write((newCpCount >> 8) & 0xFF);
            result.write(newCpCount & 0xFF);
            result.write(out, 10, cf.cpEnd - 10);
            result.write(appended, 0, appended.length);
            result.write(out, cf.cpEnd, out.length - cf.cpEnd);
            return result.toByteArray();
        } catch (Throwable t) {
            System.out.println("[SplashSync] start() patch failed: " + t);
            t.printStackTrace();
            return null;
        }
    }

    /* ------------------------------------------------------------------ */
    /* Constant pool append helper.                                       */
    /* ------------------------------------------------------------------ */

    private static byte[] appendMethods(byte[] classBytes, ClassFile cf, String[] names, String[] descs) {
        int base = cf.cpCount;
        int newCpCount = base + 2 + 4 * names.length;
        ByteArrayOutputStream appended = new ByteArrayOutputStream();
        byte[] clsUtf8 = utf8(SYNC);
        appended.write(clsUtf8, 0, clsUtf8.length);
        appended.write(0x07);
        appended.write((base >> 8) & 0xFF);
        appended.write(base & 0xFF);
        for (int i = 0; i < names.length; i++) {
            byte[] name = utf8(names[i]);
            byte[] desc = utf8(descs[i]);
            appended.write(name, 0, name.length);
            appended.write(desc, 0, desc.length);
            int nameIdx = base + 2 + 4 * i;
            int descIdx = base + 3 + 4 * i;
            appended.write(0x0C);
            appended.write((nameIdx >> 8) & 0xFF);
            appended.write(nameIdx & 0xFF);
            appended.write((descIdx >> 8) & 0xFF);
            appended.write(descIdx & 0xFF);
            int natIdx = base + 4 + 4 * i;
            appended.write(0x0A);
            appended.write((base + 1) >> 8 & 0xFF);
            appended.write((base + 1) & 0xFF);
            appended.write((natIdx >> 8) & 0xFF);
            appended.write(natIdx & 0xFF);
        }
        byte[] extra = appended.toByteArray();
        ByteArrayOutputStream result = new ByteArrayOutputStream(classBytes.length + extra.length + 2);
        result.write(classBytes, 0, 8);
        result.write((newCpCount >> 8) & 0xFF);
        result.write(newCpCount & 0xFF);
        result.write(classBytes, 10, cf.cpEnd - 10);
        result.write(extra, 0, extra.length);
        result.write(classBytes, cf.cpEnd, classBytes.length - cf.cpEnd);
        return result.toByteArray();
    }

    private static byte[] utf8(String s) {
        byte[] b = s.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        byte[] out = new byte[b.length + 3];
        out[0] = 0x01;
        out[1] = (byte) (b.length >> 8);
        out[2] = (byte) b.length;
        System.arraycopy(b, 0, out, 3, b.length);
        return out;
    }

    private static byte[] concat(byte[]... parts) {
        int len = 0;
        for (byte[] p : parts) len += p.length;
        byte[] out = new byte[len];
        int at = 0;
        for (byte[] p : parts) {
            System.arraycopy(p, 0, out, at, p.length);
            at += p.length;
        }
        return out;
    }

    /* ------------------------------------------------------------------ */
    /* Minimal class file parsing.                                        */
    /* ------------------------------------------------------------------ */

    private static final class MethodInfo {
        int nameIdx;
        int descIdx;
        int codeOffset;
        byte[] code;
    }

    private static final class ClassFile {
        final byte[] b;
        int cpCount;
        int cpEnd;
        final int[] tag;
        final int[] off;
        final int[] len;
        final String[] utf8;
        final int[] classToUtf8;
        final int[] natName;
        final int[] natDesc;
        final int[] refClass;
        final int[] refNat;

        ClassFile(byte[] bytes) {
            b = bytes;
            if (u4(b, 0) != 0xCAFEBABE) throw new IllegalArgumentException("not a class file");
            cpCount = u2(b, 8);
            tag = new int[cpCount];
            off = new int[cpCount];
            len = new int[cpCount];
            utf8 = new String[cpCount];
            classToUtf8 = new int[cpCount];
            natName = new int[cpCount];
            natDesc = new int[cpCount];
            refClass = new int[cpCount];
            refNat = new int[cpCount];
            int p = 10;
            for (int i = 1; i < cpCount; i++) {
                off[i] = p;
                int t = b[p] & 0xFF;
                tag[i] = t;
                p++;
                switch (t) {
                    case 1: {
                        int l = u2(b, p);
                        utf8[i] = new String(b, p + 2, l, java.nio.charset.StandardCharsets.UTF_8);
                        p += 2 + l;
                        break;
                    }
                    case 7:
                        classToUtf8[i] = u2(b, p);
                        p += 2;
                        break;
                    case 8:
                    case 16:
                    case 19:
                    case 20:
                        p += 2;
                        break;
                    case 15:
                        p += 3;
                        break;
                    case 3:
                    case 4:
                    case 9:
                    case 10:
                    case 11:
                    case 12:
                    case 17:
                    case 18:
                        if (t == 9 || t == 10 || t == 11) {
                            refClass[i] = u2(b, p);
                            refNat[i] = u2(b, p + 2);
                        } else if (t == 12) {
                            natName[i] = u2(b, p);
                            natDesc[i] = u2(b, p + 2);
                        }
                        p += 4;
                        break;
                    case 5:
                    case 6:
                        p += 8;
                        i++;
                        break;
                    default:
                        throw new IllegalArgumentException("bad cp tag " + t + " at " + i);
                }
                len[i] = p - off[i];
            }
            cpEnd = p;
        }

        String methodName(int methodRefIdx) {
            if (tag[methodRefIdx] != 10 && tag[methodRefIdx] != 11) return null;
            int nat = refNat[methodRefIdx];
            return nat == 0 ? null : utf8[natName[nat]];
        }

        String methodDesc(int methodRefIdx) {
            if (tag[methodRefIdx] != 10 && tag[methodRefIdx] != 11) return null;
            int nat = refNat[methodRefIdx];
            return nat == 0 ? null : utf8[natDesc[nat]];
        }

        int findMethodRef(String owner, String name, String desc) {
            for (int i = 1; i < cpCount; i++) {
                if (tag[i] != 10) continue;
                int cls = refClass[i];
                if (cls == 0 || tag[cls] != 7) continue;
                String cn = utf8[classToUtf8[cls]];
                if (!owner.equals(cn)) continue;
                int nat = refNat[i];
                if (nat == 0) continue;
                if (name.equals(utf8[natName[nat]]) && desc.equals(utf8[natDesc[nat]])) return i;
            }
            return -1;
        }

        MethodInfo findMethod(String name, String desc) {
            int p = cpEnd;
            p += 6; // access, this, super
            int interfaces = u2(b, p);
            p += 2 + interfaces * 2;
            int fields = u2(b, p);
            p += 2;
            for (int i = 0; i < fields; i++) {
                p += 6;
                int attrs = u2(b, p);
                p += 2;
                for (int a = 0; a < attrs; a++) {
                    p += 2;
                    int l = u4(b, p);
                    p += 4 + l;
                }
            }
            int methods = u2(b, p);
            p += 2;
            for (int i = 0; i < methods; i++) {
                int access = u2(b, p);
                int nameIdx = u2(b, p + 2);
                int descIdx = u2(b, p + 4);
                int attrs = u2(b, p + 6);
                p += 8;
                MethodInfo info = null;
                for (int a = 0; a < attrs; a++) {
                    int attrName = u2(b, p);
                    int attrLen = u4(b, p + 2);
                    int attrData = p + 6;
                    if ("Code".equals(utf8[attrName])) {
                        int codeLen = u4(b, attrData + 4);
                        int codeStart = attrData + 8;
                        if (info == null) info = new MethodInfo();
                        if (info.code == null) {
                            info.nameIdx = nameIdx;
                            info.descIdx = descIdx;
                            info.codeOffset = codeStart;
                            info.code = new byte[codeLen];
                            System.arraycopy(b, codeStart, info.code, 0, codeLen);
                        }
                    }
                    p = attrData + attrLen;
                }
                if (info != null && name.equals(utf8[info.nameIdx]) && desc.equals(utf8[info.descIdx])) {
                    return info;
                }
            }
            return null;
        }
    }

    private static int u2(byte[] b, int p) {
        return ((b[p] & 0xFF) << 8) | (b[p + 1] & 0xFF);
    }

    private static int s2(byte[] b, int p) {
        return (short) u2(b, p);
    }

    private static int u4(byte[] b, int p) {
        return ((b[p] & 0xFF) << 24) | ((b[p + 1] & 0xFF) << 16) | ((b[p + 2] & 0xFF) << 8) | (b[p + 3] & 0xFF);
    }

    private static int insnLen(byte[] c, int pc) {
        int op = c[pc] & 0xFF;
        if (op == 0xAA || op == 0xAB) { // tableswitch / lookupswitch
            int p = (pc + 4) & ~3;
            if (op == 0xAA) {
                int low = u4(c, p + 4);
                int high = u4(c, p + 8);
                return (p - pc) + 12 + (high - low + 1) * 4;
            }
            int npairs = u4(c, p + 4);
            return (p - pc) + 8 + npairs * 8;
        }
        if (op == 0xC4) { // wide
            int next = c[pc + 1] & 0xFF;
            return next == 0x84 ? 6 : 4;
        }
        return LEN[op];
    }

    private static final int[] LEN = new int[256];

    static {
        for (int i = 0; i < 256; i++) LEN[i] = 1;
        int[] two = {0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xBB, 0xBD, 0xC0, 0xC1};
        LEN[0xBC] = 2; // newarray
        for (int o : two) LEN[o] = 3;
        for (int o = 0x15; o <= 0x19; o++) LEN[o] = 2; // iload..aload
        for (int o = 0x36; o <= 0x3A; o++) LEN[o] = 2; // istore..astore
        LEN[0xA9] = 2; // ret
        LEN[0x10] = 2; // bipush
        LEN[0x12] = 2; // ldc
        LEN[0x11] = 3; // sipush
        LEN[0x13] = 3; // ldc_w
        LEN[0x14] = 3; // ldc2_w
        LEN[0x84] = 3; // iinc
        LEN[0xB9] = 5; // invokeinterface
        LEN[0xBA] = 5; // invokedynamic
        LEN[0xC5] = 4; // multianewarray
        LEN[0xC8] = 5; // goto_w
        LEN[0xC9] = 5; // jsr_w
        LEN[0xC6] = 3; // ifnull
        LEN[0xC7] = 3; // ifnonnull
        for (int o = 0x99; o <= 0xA8; o++) LEN[o] = 3; // if*, goto, jsr
        LEN[0xAA] = -1;
        LEN[0xAB] = -1;
        LEN[0xC4] = -1;
        LEN[0xC2] = 1; // monitorenter
        LEN[0xC3] = 1; // monitorexit
    }
}
