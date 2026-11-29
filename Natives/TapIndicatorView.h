#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface TapIndicatorView : UIView

@property (nonatomic, copy) NSString *styleIdentifier;

+ (NSArray<NSString *> *)styleIdentifiers;
+ (NSString *)normalizedStyleIdentifier:(nullable NSString *)style;

- (void)beginTouch:(UITouch *)touch atPoint:(CGPoint)point;
- (void)moveTouch:(UITouch *)touch toPoint:(CGPoint)point;
- (void)endTouch:(UITouch *)touch atPoint:(CGPoint)point;
- (void)cancelTouch:(UITouch *)touch;
- (void)endAllTouches;

@end

@interface TapObserverGestureRecognizer : UIGestureRecognizer

@property (nonatomic, weak, nullable) TapIndicatorView *overlay;

@end

NS_ASSUME_NONNULL_END
