package net.kdt.patchjna;

import java.io.ByteArrayOutputStream;
import java.lang.instrument.ClassFileTransformer;
import java.security.ProtectionDomain;

/**
 * Makes Forge 1.12's SplashProgress safe on GL4ES.
 *
 * Two surgical bytecode changes, no stack map changes:
 *
 * 1) net.minecraftforge.fml.client.SplashProgress$2.run(): the outer
 *    "while (!done)" loop back-edge is retargeted past the loop, so the run()
 *    method renders exactly one frame and then falls into clearGL()/return.
 *
 * 2) net.minecraftforge.fml.client.SplashProgress.start(): the
 *    "thread.start()" call is redirected to SplashSync.runSplash(Thread),
 *    which executes run() on the client thread and rebinds the main GL
 *    context afterwards. No second GL thread alongside the client thread.
 */
final class SplashSyncTransformer implements ClassFileTransformer {

    private static final String SPLASH = "net/minecraftforge/fml/client/SplashProgress";
    private static final String SPLASH_RUNNER = SPLASH + "$2";

    public byte[] transform(ClassLoader loader, String className, Class<?> classBeingRedefined,
                            ProtectionDomain protectionDomain, byte[] classfileBuffer) {
        if (SPLASH_RUNNER.equals(className)) {
            byte[] patched = patchLoopOnce(classfileBuffer);
            if (patched != null) {
                System.out.println("[SplashSync] SplashProgress$2.run() limited to one frame (GL4ES thread safety)");
                return patched;
            }
            System.out.println("[SplashSync] WARN SplashProgress$2.run() shape not recognized; left untouched");
        } else if (SPLASH.equals(className)) {
            byte[] patched = patchThreadStart(classfileBuffer);
            if (patched != null) {
                System.out.println("[SplashSync] SplashProgress.start() runs splash synchronously on client thread");
                return patched;
            }
            System.out.println("[SplashSync] WARN SplashProgress.start() shape not recognized; left untouched");
        }
        return null;
    }

    /* ------------------------------------------------------------------ */
    /* 1) $2.run(): retarget outer loop back-edge to the loop exit.        */
    /* ------------------------------------------------------------------ */

    private static byte[] patchLoopOnce(byte[] original) {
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

            byte[] out = original.clone();
            out[run.codeOffset + backEdge + 1] = (byte) ((exit - backEdge) >> 8);
            out[run.codeOffset + backEdge + 2] = (byte) (exit - backEdge);
            return out;
        } catch (Throwable t) {
            System.out.println("[SplashSync] loop patch failed: " + t);
            t.printStackTrace();
            return null;
        }
    }

    private static boolean isAccess400(ClassFile cf, int methodRefIndex) {
        return "access$400".equals(cf.methodName(methodRefIndex))
                && "()Z".equals(cf.methodDesc(methodRefIndex));
    }

    /* ------------------------------------------------------------------ */
    /* 2) SplashProgress.start(): Thread.start() -> SplashSync.runSplash.  */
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
        int[] two = {0xBC, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xBB, 0xBD, 0xC0, 0xC1};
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
