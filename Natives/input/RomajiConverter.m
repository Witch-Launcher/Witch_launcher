#import "RomajiConverter.h"

static NSDictionary<NSString *, NSString *> *gRomajiTable;
static NSSet<NSString *> *gRomajiPrefixes;

static BOOL isVowelChar(unichar c) {
    switch (c) {
        case 'a': case 'i': case 'u': case 'e': case 'o':
            return YES;
        default:
            return NO;
    }
}

static BOOL isConsonantChar(unichar c) {
    return c >= 'a' && c <= 'z' && !isVowelChar(c);
}

static NSString *katakanaFromHiragana(NSString *text) {
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c >= 0x3041 && c <= 0x3096) {
            c = (unichar)(c + 0x60);
        }
        [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return out;
}

@implementation RomajiConverter {
    NSMutableString *_pending;
}

+ (void)initialize {
    if (self != [RomajiConverter class]) return;
    gRomajiTable = @{
        // Gojuon
        @"a": @"あ", @"i": @"い", @"u": @"う", @"e": @"え", @"o": @"お",
        @"ka": @"か", @"ki": @"き", @"ku": @"く", @"ke": @"け", @"ko": @"こ",
        @"sa": @"さ", @"shi": @"し", @"su": @"す", @"se": @"せ", @"so": @"そ",
        @"ta": @"た", @"chi": @"ち", @"tsu": @"つ", @"te": @"て", @"to": @"と",
        @"na": @"な", @"ni": @"に", @"nu": @"ぬ", @"ne": @"ね", @"no": @"の",
        @"ha": @"は", @"hi": @"ひ", @"fu": @"ふ", @"he": @"へ", @"ho": @"ほ",
        @"ma": @"ま", @"mi": @"み", @"mu": @"む", @"me": @"め", @"mo": @"も",
        @"ya": @"や", @"yu": @"ゆ", @"yo": @"よ",
        @"ra": @"ら", @"ri": @"り", @"ru": @"る", @"re": @"れ", @"ro": @"ろ",
        @"wa": @"わ", @"wo": @"を",
        // Dakuten / handakuten
        @"ga": @"が", @"gi": @"ぎ", @"gu": @"ぐ", @"ge": @"げ", @"go": @"ご",
        @"za": @"ざ", @"ji": @"じ", @"zu": @"ず", @"ze": @"ぜ", @"zo": @"ぞ",
        @"da": @"だ", @"di": @"ぢ", @"du": @"づ", @"de": @"で", @"do": @"ど",
        @"ba": @"ば", @"bi": @"び", @"bu": @"ぶ", @"be": @"べ", @"bo": @"ぼ",
        @"pa": @"ぱ", @"pi": @"ぴ", @"pu": @"ぷ", @"pe": @"ぺ", @"po": @"ぽ",
        // Va / fa rows
        @"va": @"ゔぁ", @"vi": @"ゔぃ", @"vu": @"ゔ", @"ve": @"ゔぇ", @"vo": @"ゔぉ",
        @"fa": @"ふぁ", @"fi": @"ふぃ", @"fe": @"ふぇ", @"fo": @"ふぉ",
        // Yoin
        @"sha": @"しゃ", @"shu": @"しゅ", @"sho": @"しょ", @"she": @"しぇ",
        @"cha": @"ちゃ", @"chu": @"ちゅ", @"cho": @"ちょ", @"che": @"ちぇ",
        @"ja": @"じゃ", @"ju": @"じゅ", @"jo": @"じょ", @"je": @"じぇ",
        @"kya": @"きゃ", @"kyu": @"きゅ", @"kyo": @"きょ",
        @"gya": @"ぎゃ", @"gyu": @"ぎゅ", @"gyo": @"ぎょ",
        @"rya": @"りゃ", @"ryu": @"りゅ", @"ryo": @"りょ",
        @"mya": @"みゃ", @"myu": @"みゅ", @"myo": @"みょ",
        @"hya": @"ひゃ", @"hyu": @"ひゅ", @"hyo": @"ひょ",
        @"bya": @"びゃ", @"byu": @"びゅ", @"byo": @"びょ",
        @"pya": @"ぴゃ", @"pyu": @"ぴゅ", @"pyo": @"ぴょ",
        @"nya": @"にゃ", @"nyu": @"にゅ", @"nyo": @"にょ",
        @"tya": @"ちゃ", @"tyu": @"ちゅ", @"tyo": @"ちょ",
        @"dya": @"ぢゃ", @"dyu": @"ぢゅ", @"dyo": @"ぢょ",
        // Tcha family (っちゃ...)
        @"tcha": @"っちゃ", @"tchu": @"っちゅ", @"tcho": @"っちょ",
        @"tchi": @"っち",
        // Extended / foreign sounds
        @"tsa": @"つぁ", @"tsi": @"つぃ", @"tse": @"つぇ", @"tso": @"つぉ",
        @"wi": @"うぃ", @"we": @"うぇ", @"ye": @"いぇ",
        @"kwa": @"くぁ", @"kwi": @"くぃ", @"kwe": @"くぇ", @"kwo": @"くぉ",
        // Small kana
        @"xa": @"ぁ", @"xi": @"ぃ", @"xu": @"ぅ", @"xe": @"ぇ", @"xo": @"ぉ",
        @"xya": @"ゃ", @"xyu": @"ゅ", @"xyo": @"ょ",
        @"xtu": @"っ", @"xtsu": @"っ", @"xwa": @"ゎ",
        @"xka": @"ゕ", @"xke": @"ゖ",
        @"la": @"ぁ", @"li": @"ぃ", @"lu": @"ぅ", @"le": @"ぇ", @"lo": @"ぉ",
        @"lya": @"ゃ", @"lyu": @"ゅ", @"lyo": @"ょ",
        @"ltu": @"っ", @"ltsu": @"っ", @"lwa": @"ゎ",
        @"lka": @"ゕ", @"lke": @"ゖ",
    };
    NSMutableSet<NSString *> *prefixes = [NSMutableSet setWithObject:@"n"];
    for (NSString *key in gRomajiTable) {
        for (NSUInteger len = 1; len < key.length; len++) {
            [prefixes addObject:[key substringToIndex:len]];
        }
    }
    gRomajiPrefixes = [prefixes copy];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pending = [NSMutableString string];
    }
    return self;
}

- (NSString *)pendingText {
    return [_pending copy];
}

- (void)reset {
    [_pending setString:@""];
}

- (NSString *)resolveFinal:(BOOL)final {
    NSMutableString *out = [NSMutableString string];
    while (_pending.length > 0) {
        NSUInteger len = _pending.length;
        unichar c0 = [_pending characterAtIndex:0];

        if (c0 == 'n') {
            if (len == 1) {
                if (!final) break;
                [out appendString:@"ん"];
                [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
                continue;
            }
            unichar c1 = [_pending characterAtIndex:1];
            if (c1 == '\'') {
                [out appendString:@"ん"];
                [_pending deleteCharactersInRange:NSMakeRange(0, 2)];
                continue;
            }
            if (c1 == 'n') {
                if (len == 2) {
                    if (!final) break;
                    [out appendString:@"ん"];
                    [_pending deleteCharactersInRange:NSMakeRange(0, 2)];
                    continue;
                }
                unichar c2 = [_pending characterAtIndex:2];
                if (isVowelChar(c2) || c2 == 'y') {
                    [out appendString:@"ん"];
                    [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
                    continue;
                }
                [out appendString:@"ん"];
                [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
                continue;
            }
            if (!isVowelChar(c1) && c1 != 'y') {
                [out appendString:@"ん"];
                [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
                continue;
            }
            // n + vowel / y falls through to the kana table (na, ni, nya...)
        }

        if (len >= 2) {
            unichar c1 = [_pending characterAtIndex:1];
            if (c0 == c1 && isConsonantChar(c0) && c0 != 'n') {
                [out appendString:@"っ"];
                [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
                continue;
            }
        }

        NSString *exact = gRomajiTable[_pending];
        if (exact != nil) {
            [out appendString:exact];
            [_pending setString:@""];
            continue;
        }

        if (!final && [gRomajiPrefixes containsObject:_pending]) {
            break;
        }

        BOOL matched = NO;
        for (NSUInteger subLen = len - 1; subLen >= 1; subLen--) {
            NSString *sub = [_pending substringToIndex:subLen];
            NSString *value = gRomajiTable[sub];
            if (value != nil) {
                [out appendString:value];
                [_pending deleteCharactersInRange:NSMakeRange(0, subLen)];
                matched = YES;
                break;
            }
        }
        if (matched) continue;

        // Unconvertible input: pass the character through unchanged.
        if (c0 == 'n') {
            [out appendString:@"ん"];
        } else {
            [out appendString:[NSString stringWithCharacters:&c0 length:1]];
        }
        [_pending deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    return _katakana ? katakanaFromHiragana(out) : out;
}

- (NSString *)inputKey:(NSString *)key {
    if (key.length == 0) return @"";
    if ([key isEqualToString:@"-"]) {
        NSString *flushed = [self flushPending];
        return [flushed stringByAppendingString:@"ー"];
    }
    if ([key isEqualToString:@"'"]) {
        if (_pending.length == 0) return @"";
        [_pending appendString:@"'"];
    } else {
        NSString *lower = key.lowercaseString;
        unichar c = [lower characterAtIndex:0];
        if (!((c >= 'a' && c <= 'z') || c == '\'')) {
            return key;
        }
        [_pending appendString:lower];
    }
    return [self resolveFinal:NO];
}

- (NSString *)flushPending {
    return [self resolveFinal:YES];
}

- (BOOL)deleteBackward {
    if (_pending.length == 0) return NO;
    [_pending deleteCharactersInRange:NSMakeRange(_pending.length - 1, 1)];
    return YES;
}

@end
