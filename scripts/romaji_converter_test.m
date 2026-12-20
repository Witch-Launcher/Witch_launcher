/*
 * Standalone check of the romaji -> kana converter
 * (Natives/input/RomajiConverter.m).
 */
#import <Foundation/Foundation.h>
#import "RomajiConverter.h"

static int gFailures;

static void check(NSString *what, NSString *expected, NSString *actual) {
    if ([expected isEqualToString:actual]) {
        printf("  ok   %-34s -> '%s'\n", what.UTF8String, actual.UTF8String);
    } else {
        gFailures++;
        printf("  FAIL %-34s -> '%s' (expected '%s')\n", what.UTF8String, actual.UTF8String, expected.UTF8String);
    }
}

static NSString *runKeys(RomajiConverter *c, NSString *keys) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < keys.length; i++) {
        NSString *k = [keys substringWithRange:NSMakeRange(i, 1)];
        [out appendString:[c inputKey:k]];
    }
    return out;
}

int main(void) {
    @autoreleasepool {
        printf("== Romaji -> hiragana ==\n");
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"nihongo", @"にほんご", runKeys(c, @"nihongo"));
            check(@"pending empty", @"", c.pendingText);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"kanji", @"かんじ", runKeys(c, @"kanji"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"gakkou (small tsu)", @"がっこう", runKeys(c, @"gakkou"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"matcha (tcha)", @"まっちゃ", runKeys(c, @"matcha"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"konnichiha", @"こんにちは", runKeys(c, @"konnichiha"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"shinjuku", @"しんじゅく", runKeys(c, @"shinjuku"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"tsukue", @"つくえ", runKeys(c, @"tsukue"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"kya", @"きゃ", runKeys(c, @"kya"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"xtsu small tsu", @"っ", runKeys(c, @"xtsu"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"ltsu small tsu", @"っ", runKeys(c, @"ltsu"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            NSString *out = runKeys(c, @"ra-menn");
            out = [out stringByAppendingString:[c flushPending]];
            check(@"long vowel mark", @"らーめん", out);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            [c inputKey:@"k"];
            check(@"pending k", @"k", c.pendingText);
            BOOL consumed = [c deleteBackward];
            check(@"backspace pending consumed", @"1", consumed ? @"1" : @"0");
            check(@"pending cleared", @"", c.pendingText);
            check(@"then a -> a", @"あ", runKeys(c, @"a"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            [c inputKey:@"k"];
            [c inputKey:@"y"];
            check(@"pending ky", @"ky", c.pendingText);
            BOOL consumed = [c deleteBackward];
            check(@"delete consumed", @"1", consumed ? @"1" : @"0");
            check(@"pending after delete", @"k", c.pendingText);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            [c inputKey:@"n"];
            check(@"n flushed", @"ん", [c flushPending]);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            [c inputKey:@"n"];
            [c inputKey:@"n"];
            check(@"nn flushed", @"ん", [c flushPending]);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"nna", @"んな", runKeys(c, @"nna"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            NSString *out = runKeys(c, @"hon");
            out = [out stringByAppendingString:[c flushPending]];
            check(@"hon + flush", @"ほん", out);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            NSString *out = runKeys(c, @"ka");
            [c inputKey:@"k"];
            out = [out stringByAppendingString:[c flushPending]];
            check(@"ka + pending k flush", @"かk", out);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            [c inputKey:@"n"];
            NSString *out = runKeys(c, @"'");
            check(@"n' -> n", @"ん", out);
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"du / di", @"づぢ", runKeys(c, @"dudi"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"fa / va", @"ふぁゔぁ", runKeys(c, @"fava"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            check(@"xtsuxtsu", @"っっ", runKeys(c, @"xtsuxtsu"));
        }

        printf("== Romaji -> katakana ==\n");
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            c.katakana = YES;
            check(@"nihongo katakana", @"ニホンゴ", runKeys(c, @"nihongo"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            c.katakana = YES;
            check(@"gakkou katakana", @"ガッコウ", runKeys(c, @"gakkou"));
        }
        {
            RomajiConverter *c = [[RomajiConverter alloc] init];
            c.katakana = YES;
            check(@"matcha katakana", @"マッチャ", runKeys(c, @"matcha"));
        }

        if (gFailures == 0) {
            printf("All romaji converter tests passed.\n");
            return 0;
        }
        printf("%d test(s) failed.\n", gFailures);
        return 1;
    }
}
