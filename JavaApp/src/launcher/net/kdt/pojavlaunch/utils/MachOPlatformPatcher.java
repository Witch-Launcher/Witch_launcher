package net.kdt.pojavlaunch.utils;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * Rewrites the platform of a macOS arm64 dylib to iOS and rebuilds its
 * embedded ad-hoc code signature.
 *
 * Mods such as Anubis bundle imgui-java's macOS natives. dyld refuses to load
 * a Mach-O with platform macOS (1) inside an iOS process, and the launcher's
 * native patcher (Natives/dyld_patch_platform.m) cannot help when dyld rejects
 * the file before it is mapped. This class does the same rewrite on the bytes
 * inside the mod jar, so the extracted dylib is already an iOS binary.
 */
public final class MachOPlatformPatcher {
    private static final int MH_MAGIC_64 = 0xFEEDFACF;
    private static final int FAT_MAGIC = 0xCAFEBABE;
    private static final int CPU_TYPE_ARM64 = 0x0100000C;
    private static final int LC_ID_DYLIB = 0x0D;
    private static final int LC_CODE_SIGNATURE = 0x1D;
    private static final int LC_BUILD_VERSION = 0x32;
    private static final int LC_LOAD_DYLIB = 0x0C;
    private static final int LC_LOAD_WEAK_DYLIB = 0x80000018;
    private static final int LC_REEXPORT_DYLIB = 0x8000001F;
    private static final int LC_LAZY_LOAD_DYLIB = 0x20;
    private static final int LC_LOAD_UPWARD_DYLIB = 0x80000023;
    private static final int PLATFORM_IOS = 2;
    private static final int PAGE_SIZE = 4096;
    private static final int HASH_SIZE = 32;
    private static final int HASH_TYPE_SHA256 = 2;
    private static final int CODE_DIRECTORY_VERSION = 0x20400;
    private static final int CODE_DIRECTORY_HEADER_SIZE = 88;
    private static final int CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0;
    private static final int CSMAGIC_CODEDIRECTORY = 0xFADE0C02;
    private static final int CS_ADHOC = 0x2;

    private MachOPlatformPatcher() {
    }

    /**
     * @return patched bytes, or null when the file is not a macOS arm64
     *         dylib / is already an iOS binary / cannot be patched safely.
     */
    public static byte[] patchIfNeeded(byte[] file) {
        try {
            return patch(file);
        } catch (Throwable t) {
            return null;
        }
    }

    private static byte[] patch(byte[] file) throws Exception {
        if (file == null || file.length < 32) return null;

        int sliceOffset = 0;
        int sliceSize = file.length;
        int magic = readIntBE(file, 0);
        if (magic == FAT_MAGIC) {
            int nfat = readIntBE(file, 4);
            if (nfat <= 0 || nfat > 64) return null;
            boolean found = false;
            for (int i = 0; i < nfat; i++) {
                int base = 8 + i * 20;
                if (base + 20 > file.length) return null;
                int cputype = readIntBE(file, base);
                int offset = readIntBE(file, base + 8);
                int size = readIntBE(file, base + 12);
                if (cputype == CPU_TYPE_ARM64) {
                    sliceOffset = offset;
                    sliceSize = size;
                    found = true;
                    break;
                }
            }
            if (!found) return null;
        } else if (readIntLE(file, 0) != MH_MAGIC_64) {
            // Thin Mach-O: the magic is little endian on arm64, so readIntBE
            // returns 0xCFFAEDFE, not MH_MAGIC_64.
            return null;
        }

        if (sliceOffset < 0 || sliceSize < 32
                || (long) sliceOffset + sliceSize > file.length) {
            return null;
        }
        if (readIntLE(file, sliceOffset) != MH_MAGIC_64) return null;
        if (readIntLE(file, sliceOffset + 4) != CPU_TYPE_ARM64) return null;

        int ncmds = readIntLE(file, sliceOffset + 16);
        int off = sliceOffset + 32;
        int buildVersionOff = -1;
        int codeSignatureOff = -1;
        int sigDataOff = 0;
        int sigDataSize = 0;
        String ident = null;
        List<Integer> versionedDylibCmds = new ArrayList<Integer>();
        for (int i = 0; i < ncmds; i++) {
            if (off + 8 > sliceOffset + sliceSize) return null;
            int cmd = readIntLE(file, off);
            int cmdsize = readIntLE(file, off + 4);
            if (cmdsize < 8 || off + cmdsize > sliceOffset + sliceSize) return null;
            if (cmd == LC_BUILD_VERSION && cmdsize >= 16) {
                buildVersionOff = off;
            } else if (cmd == LC_CODE_SIGNATURE && cmdsize >= 16) {
                codeSignatureOff = off;
                sigDataOff = readIntLE(file, off + 8);
                sigDataSize = readIntLE(file, off + 12);
            } else if (cmd == LC_ID_DYLIB && cmdsize >= 24) {
                int nameOffset = readIntLE(file, off + 8);
                if (nameOffset > 0 && nameOffset < cmdsize) {
                    int start = off + nameOffset;
                    int end = start;
                    while (end < off + cmdsize && file[end] != 0) end++;
                    String path = new String(file, start, end - start, StandardCharsets.UTF_8);
                    int slash = path.lastIndexOf('/');
                    ident = slash >= 0 ? path.substring(slash + 1) : path;
                    if (ident.endsWith(".dylib")) {
                        ident = ident.substring(0, ident.length() - 6);
                    }
                }
            } else if (isDylibLoadCommand(cmd) && cmdsize >= 24) {
                int nameOffset = readIntLE(file, off + 8);
                if (nameOffset > 0 && nameOffset < cmdsize) {
                    int start = off + nameOffset;
                    int end = start;
                    while (end < off + cmdsize && file[end] != 0) end++;
                    String path = new String(file, start, end - start, StandardCharsets.UTF_8);
                    if (stripVersionComponent(path) != null) versionedDylibCmds.add(off);
                }
            }
            off += cmdsize;
        }
        if (buildVersionOff < 0 || codeSignatureOff < 0) return null;
        boolean patchPlatform = readIntLE(file, buildVersionOff + 8) != PLATFORM_IOS;
        if (!patchPlatform && versionedDylibCmds.isEmpty()) return null;
        if (sigDataOff <= 0 || sigDataSize <= 0) return null;
        if ((long) sigDataOff + sigDataSize > sliceSize) return null;
        if (ident == null || ident.isEmpty()) ident = "libimgui-java64";

        byte[] out = file.clone();
        if (patchPlatform) writeIntLE(out, buildVersionOff + 8, PLATFORM_IOS);
        for (int cmdOff : versionedDylibCmds) {
            rewriteVersionedDylibPath(out, cmdOff);
        }

        byte[] identBytes = ident.getBytes(StandardCharsets.UTF_8);
        int nCodeSlots = (sigDataOff + PAGE_SIZE - 1) / PAGE_SIZE;
        int cdLength = CODE_DIRECTORY_HEADER_SIZE + identBytes.length + 1
                + nCodeSlots * HASH_SIZE;
        int newSigSize = 12 + 8 + cdLength;
        if (newSigSize > sigDataSize) return null;

        writeIntLE(out, codeSignatureOff + 12, newSigSize);

        byte[] sig = new byte[newSigSize];
        writeIntBE(sig, 0, CSMAGIC_EMBEDDED_SIGNATURE);
        writeIntBE(sig, 4, newSigSize);
        writeIntBE(sig, 8, 1);
        writeIntBE(sig, 12, 0);
        writeIntBE(sig, 16, 20);

        int cd = 20;
        writeIntBE(sig, cd, CSMAGIC_CODEDIRECTORY);
        writeIntBE(sig, cd + 4, cdLength);
        writeIntBE(sig, cd + 8, CODE_DIRECTORY_VERSION);
        writeIntBE(sig, cd + 12, CS_ADHOC);
        writeIntBE(sig, cd + 16, CODE_DIRECTORY_HEADER_SIZE + identBytes.length + 1);
        writeIntBE(sig, cd + 20, CODE_DIRECTORY_HEADER_SIZE);
        writeIntBE(sig, cd + 24, 0);
        writeIntBE(sig, cd + 28, nCodeSlots);
        writeIntBE(sig, cd + 32, sigDataOff);
        sig[cd + 36] = HASH_SIZE;
        sig[cd + 37] = HASH_TYPE_SHA256;
        sig[cd + 38] = 0;
        sig[cd + 39] = 12;
        System.arraycopy(identBytes, 0, sig, cd + CODE_DIRECTORY_HEADER_SIZE, identBytes.length);
        int hashOffset = cd + CODE_DIRECTORY_HEADER_SIZE + identBytes.length + 1;

        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        int sliceBase = sliceOffset;
        for (int slot = 0; slot < nCodeSlots; slot++) {
            int start = sliceBase + slot * PAGE_SIZE;
            int end = sliceBase + Math.min((slot + 1) * PAGE_SIZE, sigDataOff);
            digest.update(out, start, end - start);
            byte[] hash = digest.digest();
            System.arraycopy(hash, 0, sig, hashOffset + slot * HASH_SIZE, HASH_SIZE);
        }

        int sigBase = sliceOffset + sigDataOff;
        System.arraycopy(sig, 0, out, sigBase, newSigSize);
        Arrays.fill(out, sigBase + newSigSize, sigBase + sigDataSize, (byte) 0);
        return out;
    }

    private static boolean isDylibLoadCommand(int cmd) {
        return cmd == LC_LOAD_DYLIB || cmd == LC_LOAD_WEAK_DYLIB
                || cmd == LC_REEXPORT_DYLIB || cmd == LC_LAZY_LOAD_DYLIB
                || cmd == LC_LOAD_UPWARD_DYLIB;
    }

    private static String stripVersionComponent(String path) {
        int marker = path.indexOf("/Versions/");
        if (marker < 0) return null;
        int after = marker + "/Versions/".length();
        int slash = path.indexOf('/', after);
        if (slash < 0 || slash == after) return null;
        return path.substring(0, marker) + path.substring(slash);
    }

    private static void rewriteVersionedDylibPath(byte[] out, int cmdOff) {
        int cmdsize = readIntLE(out, cmdOff + 4);
        int nameOffset = readIntLE(out, cmdOff + 8);
        if (nameOffset <= 0 || nameOffset >= cmdsize) return;
        int start = cmdOff + nameOffset;
        int end = start;
        int limit = cmdOff + cmdsize;
        while (end < limit && out[end] != 0) end++;
        String path = new String(out, start, end - start, StandardCharsets.UTF_8);
        String fixed = stripVersionComponent(path);
        if (fixed == null) return;
        byte[] bytes = fixed.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > end - start) return;
        System.arraycopy(bytes, 0, out, start, bytes.length);
        for (int i = start + bytes.length; i < end; i++) out[i] = 0;
    }

    private static int readIntBE(byte[] data, int offset) {
        return ((data[offset] & 0xff) << 24)
                | ((data[offset + 1] & 0xff) << 16)
                | ((data[offset + 2] & 0xff) << 8)
                | (data[offset + 3] & 0xff);
    }

    private static int readIntLE(byte[] data, int offset) {
        return (data[offset] & 0xff)
                | ((data[offset + 1] & 0xff) << 8)
                | ((data[offset + 2] & 0xff) << 16)
                | ((data[offset + 3] & 0xff) << 24);
    }

    private static void writeIntBE(byte[] data, int offset, int value) {
        data[offset] = (byte) (value >>> 24);
        data[offset + 1] = (byte) (value >>> 16);
        data[offset + 2] = (byte) (value >>> 8);
        data[offset + 3] = (byte) value;
    }

    private static void writeIntLE(byte[] data, int offset, int value) {
        data[offset] = (byte) value;
        data[offset + 1] = (byte) (value >>> 8);
        data[offset + 2] = (byte) (value >>> 16);
        data[offset + 3] = (byte) (value >>> 24);
    }
}
