#!/usr/bin/env python3
"""Fill missing Localizable.strings keys for every shipped .lproj pack."""

import argparse
import collections
import json
import os
import random
import re
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

try:
    import fcntl
except ImportError:
    fcntl = None

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "Natives" / "resources"
DEFAULT_SOURCE = "en"
CACHE_PATH = Path(tempfile.gettempdir()) / "witch-localization-cache.json"

ENTRY_RE = re.compile(r'(?m)^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
TOKEN_RE = re.compile(
    r'\\(?:["\\nrt]|x[0-9A-Fa-f]{2}|u[0-9A-Fa-f]{4}|[0-7]{1,3})'
    r'|%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|L|z|j|t)?[diuoxXfFeEgGaAcsp@%]'
)
TOKEN_RESTORE_RE = re.compile(r'\[+\s*(\d{4,5})\s*\]+')
ZERO_WIDTH = dict.fromkeys(map(ord, "\u200b\u2060\ufeff"), None)

GLOSSARY = [
    "UniversalJIT26.js", "PojavLauncher", "CurseForge", "StikDebug",
    "MobileGlues", "Minecraft", "Amethyst", "Modrinth", "MoltenVK", "OpenGL",
    "AirPlay", "Microsoft", "Discord", "Vulkan", "LWJGL", "iPadOS", "Xbox", "Java",
    "Metal", "ANGLE", "Mesa", "Witch", "JIT", "JVM", "JDK", "JRE", "FPS",
    "CPU", "GPU", "RAM", "LTW", "iOS", "API", "URL", "SHA1", "SHA256", "F3",
]
GLOSSARY_RE = re.compile(
    r"\b(?:" + "|".join(re.escape(item) for item in sorted(GLOSSARY, key=len, reverse=True)) + r")\b"
)


class TranslationUnavailable(RuntimeError):
    pass


TARGETS = {
    "af": "af",
    "ar": "ar",
    "az": "az",
    "ba": "ba",
    "bn": "bn",
    "bn-IN": "bn",
    "ca": "ca",
    "cs": "cs",
    "da": "da",
    "de": "de",
    "el": "el",
    "es": "es",
    "et": "et",
    "fa": "fa",
    "fi": "fi",
    "fil": "fil",
    "fr": "fr",
    "he": "he",
    "hi": "hi",
    "hu": "hu",
    "id": "id",
    "it": "it",
    "ja": "ja",
    "kk": "kk",
    "ko": "ko",
    "la": "la",
    "lt": "lt",
    "ms": "ms",
    "nl": "nl",
    "no": "no",
    "pl": "pl",
    "pt": "pt-PT",
    "pt-BR": "pt",
    "ro": "ro",
    "ru": "ru",
    "sk": "sk",
    "sr": "sr",
    "sr-Latn": "sr",
    "sv": "sv",
    "th": "th",
    "tr": "tr",
    "tt": "tt",
    "uk": "uk",
    "vi": "vi",
    "zh-Hans": "zh-CN",
    "zh-Hant": "zh-TW",
}

COPY_PACKS = {"en-GB", "en-PT", "lol", "pr"}
SPECIAL_PACKS = COPY_PACKS | {"en", "en-UD"}
DERIVED_PACKS = COPY_PACKS | {"en-UD", "sr-Latn"}

SR_TRANSLITERATION = {
    "Љ": "Lj", "Њ": "Nj", "Џ": "Dž", "Ђ": "Đ", "Ј": "J",
    "А": "A", "Б": "B", "В": "V", "Г": "G", "Д": "D", "Е": "E",
    "Ж": "Ž", "З": "Z", "И": "I", "К": "K", "Л": "L", "М": "M",
    "Н": "N", "О": "O", "П": "P", "Р": "R", "С": "S", "Т": "T",
    "Ћ": "Ć", "У": "U", "Ф": "F", "Х": "H", "Ц": "C", "Ч": "Č",
    "Ш": "Š", "Й": "J", "љ": "lj", "њ": "nj", "џ": "dž", "ђ": "đ",
    "ј": "j", "а": "a", "б": "b", "в": "v", "г": "g", "д": "d",
    "е": "e", "ж": "ž", "з": "z", "и": "i", "к": "k", "л": "l",
    "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s",
    "т": "t", "ћ": "ć", "у": "u", "ф": "f", "х": "h", "ц": "c",
    "ч": "č", "ш": "š", "й": "j",
}

UPSIDE_DOWN = str.maketrans({
    "a": "ɐ", "b": "q", "c": "ɔ", "d": "p", "e": "ǝ", "f": "ɟ",
    "g": "ƃ", "h": "ɥ", "i": "ᴉ", "j": "ɾ", "k": "ʞ", "l": "l",
    "m": "ɯ", "n": "u", "o": "o", "p": "d", "q": "b", "r": "ɹ",
    "s": "s", "t": "ʇ", "u": "n", "v": "ʌ", "w": "ʍ", "x": "x",
    "y": "ʎ", "z": "z",
    "A": "∀", "B": "𐐒", "C": "Ɔ", "D": "◖", "E": "Ǝ", "F": "Ⅎ",
    "G": "⅁", "H": "H", "I": "I", "J": "ſ", "K": "ʞ", "L": "˥",
    "M": "W", "N": "N", "O": "O", "P": "Ԁ", "Q": "Ό", "R": "ᴚ",
    "S": "S", "T": "⊥", "U": "∩", "V": "Λ", "W": "M", "X": "X",
    "Y": "⅄", "Z": "Z",
    "0": "0", "1": "Ɩ", "2": "ᄅ", "3": "Ɛ", "4": "ㄣ", "5": "ϛ",
    "6": "9", "7": "ㄥ", "8": "8", "9": "6",
    ".": "˙", ",": "'", "?": "¿", "!": "¡", '"': "„", "'": ",",
    "(": ")", ")": "(", "[": "]", "]": "[", "{": "}", "}": "{",
    "<": ">", ">": "<", "_": "‾", "&": "⅋", ";": "؛", ":": ":",
    "/": "/", "\\": "\\", "-": "-", "+": "+", "=": "=", "*": "*",
    "%": "%", "@": "@", "#": "#", "$": "$", "^": "^", "~": "~",
    "`": "`", "|": "|",
})


def parse_strings(path):
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    text = raw.decode("utf-8-sig")
    entries = [(m.group(1), m.group(2)) for m in ENTRY_RE.finditer(text)]
    return entries, text, bom


def write_strings(path, text, bom):
    path.write_bytes(text.encode("utf-8-sig" if bom else "utf-8"))


def tokenize(value):
    tokens = {}
    counter = [7000]

    def replace(match):
        counter[0] += 1
        key = str(counter[0])
        tokens[key] = match.group(0)
        return "[[%s]]" % key

    protected = TOKEN_RE.sub(replace, value)
    return GLOSSARY_RE.sub(replace, protected), tokens


def restore_tokens(text, tokens):
    missing = []

    def replace(match):
        key = match.group(1)
        raw = tokens.get(key)
        if raw is None:
            missing.append(key)
            return match.group(0)
        return raw

    return TOKEN_RESTORE_RE.sub(replace, text), missing


def token_counts(text):
    return collections.Counter(TOKEN_RESTORE_RE.findall(text))


def clean_translation(value):
    return value.translate(ZERO_WIDTH)


def escape_value(value):
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def preserve_outer_spaces(source, translated):
    if not source:
        return source
    if not source.strip(" "):
        return source
    left = source[: len(source) - len(source.lstrip(" "))]
    right = source[len(source.rstrip(" ")) :]
    return left + translated.strip(" ") + right


def transliterate_sr(text):
    for source, target in sorted(SR_TRANSLITERATION.items(), key=lambda item: -len(item[0])):
        text = text.replace(source, target)
    return text


def upside_down(value):
    tokenized, tokens = tokenize(value)
    protected = []
    placeholders = {}

    def replace(match):
        char = chr(0xF0000 + len(protected))
        protected.append(char)
        placeholders[char] = tokens[match.group(1)]
        return char

    text = TOKEN_RESTORE_RE.sub(replace, tokenized)
    text = "".join(reversed(text)).translate(UPSIDE_DOWN)
    text = escape_value(text)
    for char, raw in placeholders.items():
        text = text.replace(char, raw)
    return text


def request_translation(text, target, source="en"):
    url = (
        "https://translate.googleapis.com/translate_a/single"
        "?client=gtx&sl="
        + urllib.parse.quote(source)
        + "&dt=t&tl="
        + urllib.parse.quote(target)
        + "&q="
        + urllib.parse.quote(text)
    )
    request = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
            "Accept-Language": "en-US,en;q=0.9",
        },
    )
    with urllib.request.urlopen(request, timeout=90) as response:
        data = json.load(response)
    return "".join(segment[0] for segment in data[0] if segment and segment[0])


def translate_batch(values, target, source="en"):
    text = "\n".join(values)
    for attempt in range(8):
        try:
            output = request_translation(text, target, source)
            lines = output.split("\n")
            if len(lines) == len(values):
                return lines
            if output.endswith("\n") and len(lines) == len(values) + 1:
                lines = lines[:-1]
                if len(lines) == len(values):
                    return lines
            break
        except urllib.error.HTTPError as error:
            if error.code == 400:
                break
            if error.code in (429, 500, 502, 503, 504):
                time.sleep(min(90, (2 ** attempt) + random.random()))
                continue
            break
        except Exception:
            time.sleep(min(30, 1 + attempt * 2))

    if len(values) == 1:
        for attempt in range(8):
            try:
                return [request_translation(values[0], target, source)]
            except urllib.error.HTTPError as error:
                if error.code in (429, 500, 502, 503, 504):
                    time.sleep(min(90, (2 ** attempt) + random.random()))
                    continue
                return None
            except Exception:
                time.sleep(min(30, 1 + attempt * 2))
        return None

    middle = len(values) // 2
    left = translate_batch(values[:middle], target, source)
    if left is None:
        return None
    right = translate_batch(values[middle:], target, source)
    if right is None:
        return None
    return left + right


def translate_segmented(tokenized, tokens, target, source="en"):
    newline_ids = [key for key, raw in tokens.items() if raw in ("\\n", "\\r")]
    if newline_ids:
        pattern = r"(\[\[(?:" + "|".join(re.escape(key) for key in newline_ids) + r")\]\])"
        parts = re.split(pattern, tokenized)
        output = []
        for part in parts:
            if not part:
                continue
            match = re.fullmatch(r"\[\[(\d{4,5})\]\]", part)
            if match and match.group(1) in newline_ids:
                output.append(part)
                continue
            translated = translate_batch([part], target, source)
            if translated is None:
                return None
            output.append(translated[0])
        result = "".join(output)
    else:
        parts = re.split(r"(?<=[.!?])\s+", tokenized)
        output = []
        for part in parts:
            translated = translate_batch([part], target, source)
            if translated is None:
                return None
            output.append(translated[0])
        result = " ".join(output)
    if token_counts(result) != token_counts(tokenized):
        return None
    return result


def make_batches(items, max_lines=250, max_chars=9000):
    batch = []
    chars = 0
    for item in items:
        tokenized = item[1]
        if batch and (len(batch) >= max_lines or chars + len(tokenized) + 1 > max_chars):
            yield batch
            batch = []
            chars = 0
        batch.append(item)
        chars += len(tokenized) + 1
    if batch:
        yield batch


def load_cache():
    if not CACHE_PATH.exists():
        return {}
    try:
        return json.loads(CACHE_PATH.read_text("utf-8"))
    except Exception:
        return {}


def save_cache(cache):
    CACHE_PATH.parent.mkdir(parents=True, exist_ok=True)
    lock = None
    try:
        if fcntl is not None:
            lock = open(CACHE_PATH.with_suffix(".lock"), "a+")
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        merged = load_cache()
        merged.update(cache)
        temporary = CACHE_PATH.with_name("%s.%d.tmp" % (CACHE_PATH.name, os.getpid()))
        temporary.write_text(json.dumps(merged, ensure_ascii=False), "utf-8")
        os.replace(temporary, CACHE_PATH)
        cache.clear()
        cache.update(merged)
    finally:
        if lock is not None:
            try:
                fcntl.flock(lock.fileno(), fcntl.LOCK_UN)
            except OSError:
                pass
            lock.close()


def cache_key(source, target, tokenized):
    return source + "\x00" + target + "\x00" + tokenized


def translate_values(values, target, cache, source="en"):
    pending = []
    for value in values:
        tokenized, tokens = tokenize(value)
        key = cache_key(source, target, tokenized)
        cached = cache.get(key)
        if cached is not None:
            if token_counts(cached) == token_counts(tokenized):
                continue
            del cache[key]
        pending.append((value, tokenized, tokens, key))

    if not pending:
        return 0

    translated = 0
    last_save = time.time()
    for index, batch in enumerate(make_batches(pending), 1):
        lines = translate_batch([item[1] for item in batch], target, source)
        if lines is None:
            if len(batch) > 1:
                raise TranslationUnavailable("translation request failed")
            continue
        for (value, tokenized, tokens, key), line in zip(batch, lines):
            line = clean_translation(line)
            if token_counts(line) != token_counts(tokenized):
                individual = translate_batch([tokenized], target, source)
                if individual:
                    line = clean_translation(individual[0])
                if token_counts(line) != token_counts(tokenized):
                    segmented = translate_segmented(tokenized, tokens, target, source)
                    if segmented is None:
                        continue
                    line = clean_translation(segmented)
                    if token_counts(line) != token_counts(tokenized):
                        continue
            cache[key] = line
            translated += 1
        if time.time() - last_save > 15:
            save_cache(cache)
            last_save = time.time()
        print("  batches=%d translated=%d pending=%d" % (index, translated, len(pending)), flush=True)
    save_cache(cache)
    return translated


def translated_value(value, target, cache, latin=False, source="en"):
    tokenized, tokens = tokenize(value)
    line = cache.get(cache_key(source, target, tokenized))
    if line is None:
        return None
    line = clean_translation(line)
    if latin:
        line = transliterate_sr(line)
    line = escape_value(line)
    restored, missing = restore_tokens(line, tokens)
    if missing:
        return None
    restored = re.sub(r" *(\\n|\\r) *", r"\1", restored)
    return preserve_outer_spaces(value, restored)


def translation_code(code):
    if code in TARGETS:
        return TARGETS[code]
    if code in ("en", "en-GB", "en-PT", "en-UD", "lol", "pr"):
        return "en"
    return None


def unique_entries(entries):
    seen = set()
    unique = []
    for key, value in entries:
        if key in seen:
            continue
        seen.add(key)
        unique.append((key, value))
    return unique


def load_packs():
    packs = {}
    for path in sorted(RES.glob("*.lproj")):
        strings = path / "Localizable.strings"
        if not strings.exists():
            continue
        entries, _, _ = parse_strings(strings)
        packs[path.name[:-6]] = unique_entries(entries)
    return packs


def eligible_codes(packs):
    codes = sorted(code for code in packs if code not in DERIVED_PACKS)
    return codes or sorted(packs)


def key_frequencies(packs, codes):
    frequencies = collections.Counter()
    for code in codes:
        frequencies.update({key for key, _ in packs[code]})
    return frequencies


def select_source(requested="", packs=None):
    if packs is None:
        packs = load_packs()
    if requested:
        if requested not in packs:
            raise SystemExit("unknown source language: %s" % requested)
        source = requested
    else:
        candidates = eligible_codes(packs)
        frequencies = key_frequencies(packs, candidates)

        def score(code):
            keys = {key for key, _ in packs[code]}
            return (
                len(keys),
                sum(frequencies[key] for key in keys),
                code == DEFAULT_SOURCE,
            )

        source = candidates[0]
        best = score(source)
        for code in candidates[1:]:
            current = score(code)
            if current > best:
                source = code
                best = current
    return source, packs[source], packs


def format_key_list(keys, limit=60):
    ordered = sorted(keys)
    if not ordered:
        return "(none)"
    shown = ", ".join(ordered[:limit])
    if len(ordered) > limit:
        shown += " … (+%d more)" % (len(ordered) - limit)
    return shown


def stats_report(requested=""):
    packs = load_packs()
    source_code, source_entries, _ = select_source(requested, packs)
    source_keys = {key for key, _ in source_entries}
    candidates = eligible_codes(packs)
    frequencies = key_frequencies(packs, candidates)
    union_keys = set()
    for code in candidates:
        union_keys.update(key for key, _ in packs[code])

    def weight(code):
        return sum(frequencies[key] for key, _ in packs[code])

    ranked = sorted(
        candidates,
        key=lambda code: (
            -len(packs[code]),
            -weight(code),
            code != DEFAULT_SOURCE,
            code,
        ),
    )
    overlaps = source_keys & union_keys
    pct_union = (len(overlaps) / len(union_keys) * 100.0) if union_keys else 100.0
    lines = [
        "Localization stats",
        "  source (most keys / most complete): %s — %d unique keys, covers %d/%d union keys (%.1f%%)"
        % (source_code, len(source_keys), len(overlaps), len(union_keys), pct_union),
    ]
    derived = sorted(code for code in packs if code in DERIVED_PACKS)
    if derived:
        lines.append(
            "  derived packs excluded from source selection: %s"
            % ", ".join("%s=%d" % (code, len(packs[code])) for code in derived)
        )
    lines.append("")
    lines.append(
        "  %-4s %-10s %6s %8s %6s %9s"
        % ("Rank", "Language", "Keys", "Missing", "Extra", "Coverage")
    )
    for index, code in enumerate(ranked, 1):
        keys = {key for key, _ in packs[code]}
        missing = missing_entries(packs[code], source_entries)
        extra = keys - source_keys
        present = len(keys & source_keys)
        pct = (present / len(source_keys) * 100.0) if source_keys else 100.0
        label = code + (" *" if code == source_code else "")
        lines.append(
            "  %-4d %-10s %6d %8d %6d %8.1f%%"
            % (index, label, len(keys), len(missing), len(extra), pct)
        )
    lines.append("")
    top = ranked[:3]
    lines.append("Top %d languages by key count:" % len(top))
    for index, code in enumerate(top, 1):
        role = " (source)" if code == source_code else ""
        lines.append("  %d. %s — %d keys%s" % (index, code, len(packs[code]), role))
    lines.append("")
    lines.append("Top-%d key-set comparison:" % len(top))
    for i in range(len(top)):
        for j in range(i + 1, len(top)):
            left, right = top[i], top[j]
            left_keys = {key for key, _ in packs[left]}
            right_keys = {key for key, _ in packs[right]}
            only_left = left_keys - right_keys
            only_right = right_keys - left_keys
            equal_count = len(left_keys) == len(right_keys)
            if equal_count and not only_left and not only_right:
                lines.append(
                    "  %s vs %s: equal key count (%d) and identical key sets"
                    % (left, right, len(left_keys))
                )
                continue
            if equal_count:
                note = "equal key count (%d) but different key sets" % len(left_keys)
            else:
                note = "%d vs %d keys" % (len(left_keys), len(right_keys))
            lines.append("  %s vs %s: %s" % (left, right, note))
            lines.append(
                "    only in %s (%d): %s"
                % (left, len(only_left), format_key_list(only_left))
            )
            lines.append(
                "    only in %s (%d): %s"
                % (right, len(only_right), format_key_list(only_right))
            )
    mismatches = []
    groups = collections.defaultdict(list)
    for code in candidates:
        groups[len(packs[code])].append(code)
    for count, group in sorted(groups.items()):
        if len(group) < 2:
            continue
        first = group[0]
        first_keys = {key for key, _ in packs[first]}
        for other in group[1:]:
            other_keys = {key for key, _ in packs[other]}
            if other_keys != first_keys:
                mismatches.append((first, other, count, first_keys - other_keys, other_keys - first_keys))
    if mismatches:
        lines.append("")
        lines.append("Equal-key-count languages with different key sets:")
        for left, right, count, only_left, only_right in mismatches[:10]:
            lines.append(
                "  %s vs %s (%d keys): only in %s: %s; only in %s: %s"
                % (
                    left,
                    right,
                    count,
                    left,
                    format_key_list(only_left),
                    right,
                    format_key_list(only_right),
                )
            )
        if len(mismatches) > 10:
            lines.append("  … (+%d more pairs)" % (len(mismatches) - 10))
    return "\n".join(lines)


def missing_entries(entries, source_entries):
    existing = {key for key, _ in entries}
    return [
        (key, value)
        for key, value in source_entries
        if key not in existing and key != "language.name"
    ]


def fill_language(code, source_code, source_entries, limit=0, dry_run=False, cache=None):
    path = RES / (code + ".lproj") / "Localizable.strings"
    if not path.exists():
        print("skip %s: missing file" % code, flush=True)
        return 0
    if code == source_code:
        if dry_run:
            print("%-10s source=%d" % (code, len(source_entries)), flush=True)
        else:
            print("%-10s source" % code, flush=True)
        return 0
    entries, text, bom = parse_strings(path)
    missing = missing_entries(entries, source_entries)
    if limit:
        missing = missing[:limit]
    if dry_run:
        print("%-10s missing=%d" % (code, len(missing)), flush=True)
        return 0
    if not missing:
        print("%-10s complete" % code, flush=True)
        return 0

    source_language = translation_code(source_code) or "en"
    generated = []
    failed = 0
    if code in COPY_PACKS or code == "en-UD":
        english = missing
        if source_language != "en":
            values = list(dict.fromkeys(value for _, value in missing))
            translate_values(values, "en", cache, source_language)
            english = []
            for key, value in missing:
                translated = translated_value(value, "en", cache, source=source_language)
                if translated is None:
                    failed += 1
                    continue
                english.append((key, translated))
        if code == "en-UD":
            generated = [(key, upside_down(value)) for key, value in english]
        else:
            generated = [(key, value) for key, value in english]
    else:
        target = translation_code(code)
        if target is None:
            print("skip %s: no translation target" % code, flush=True)
            return 0
        unique_values = list(dict.fromkeys(value for _, value in missing))
        translate_values(unique_values, target, cache, source_language)
        latin = code == "sr-Latn"
        for key, value in missing:
            translated = translated_value(value, target, cache, latin=latin, source=source_language)
            if translated is None:
                failed += 1
                continue
            generated.append((key, translated))

    if generated:
        if not text.endswith("\n"):
            text += "\n"
        text += "\n/* Missing translations generated from %s.lproj. */\n" % source_code
        for key, value in generated:
            text += '"%s" = "%s";\n' % (key, value)
        write_strings(path, text, bom)
    print("%-10s appended=%d failed=%d" % (code, len(generated), failed), flush=True)
    if failed:
        raise TranslationUnavailable("%s: %d keys could not be translated" % (code, failed))
    return len(generated)


def graph_output():
    source_code, source_entries, packs = select_source()
    targets = []
    for code in sorted(packs):
        if code == source_code:
            continue
        missing = missing_entries(packs[code], source_entries)
        targets.append((len(missing), code))
    targets.sort(key=lambda item: (-item[0], item[1]))
    names = ["localizations-" + code for _, code in targets]
    lines = ["localizations-parallel:" + (" " + " ".join(names) if names else "")]
    lines.extend(name + ":" for name in names)
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--only", default="")
    parser.add_argument("--source", default="")
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--graph", action="store_true")
    parser.add_argument("--print-source", action="store_true")
    parser.add_argument("--stats", action="store_true")
    args = parser.parse_args()

    if args.graph:
        print(graph_output(), flush=True)
        return 0

    if args.stats and not args.print_source:
        print(stats_report(args.source), flush=True)
        if not args.dry_run:
            return 0

    source_code, source_entries, packs = select_source(args.source)
    if args.print_source:
        print(source_code, flush=True)
        return 0
    print("source: %s (%d keys)" % (source_code, len(source_entries)), flush=True)
    requested = {item.strip() for item in args.only.split(",") if item.strip()}
    unknown = sorted(requested - set(packs))
    if unknown:
        raise SystemExit("unknown language: %s" % ", ".join(unknown))
    codes = sorted(packs)
    if requested:
        codes = [code for code in codes if code in requested]

    if args.dry_run:
        for code in codes:
            fill_language(code, source_code, source_entries, limit=args.limit, dry_run=True)
        return 0

    cache = load_cache()
    total = 0
    try:
        for code in codes:
            total += fill_language(code, source_code, source_entries, limit=args.limit, cache=cache)
            save_cache(cache)
    except KeyboardInterrupt:
        save_cache(cache)
        raise
    except TranslationUnavailable as error:
        save_cache(cache)
        print("stopped: %s; cache saved, rerun to continue" % error, flush=True)
        return 2
    print("done: appended=%d" % total, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
