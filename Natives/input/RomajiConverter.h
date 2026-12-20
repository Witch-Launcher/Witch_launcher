#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/*
 * Incremental romaji -> kana converter used by the floating keyboard.
 * Foundation-only so it can be unit tested on the build host
 * (scripts/test_romaji_conversion.sh).
 */
@interface RomajiConverter : NSObject

/* YES emits katakana instead of hiragana. */
@property(nonatomic) BOOL katakana;

/* Unfinished romaji waiting for the next key (shown in the composition bar). */
@property(nonatomic, readonly) NSString *pendingText;

/* Feeds one lowercase ASCII key (a-z or '-') and returns newly completed kana. */
- (NSString *)inputKey:(NSString *)key;

/* Flushes pending input at a word boundary (space / return). */
- (NSString *)flushPending;

/*
 * Removes the last pending key. Returns YES when the backspace was consumed
 * by the pending buffer; NO means the caller should delete in the text field.
 */
- (BOOL)deleteBackward;

- (void)reset;

@end

NS_ASSUME_NONNULL_END
