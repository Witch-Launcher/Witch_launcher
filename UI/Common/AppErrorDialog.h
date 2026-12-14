#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, AppErrorKind) {
    AppErrorKindError = 0,
    AppErrorKindWarning,
    AppErrorKindInfo,
    AppErrorKindSuccess
};

// Frosted-glass global dialog. SF Symbols template icons only (tintable via
// ThemeManager) — no sticker images, no emoji glyphs, no SVG dependency.
@interface AppErrorDialog : NSObject

+ (void)presentWithKind:(AppErrorKind)kind
                 title:(nullable NSString *)title
               message:(nullable NSString *)message;

+ (void)presentWithKind:(AppErrorKind)kind
                 title:(nullable NSString *)title
               message:(nullable NSString *)message
          primaryTitle:(nullable NSString *)primaryTitle
        secondaryTitle:(nullable NSString *)secondaryTitle
             onPrimary:(nullable void(^)(void))onPrimary
           onSecondary:(nullable void(^)(void))onSecondary;

// Full form: optional accessory view pinned between the message and the
// buttons (the caller keeps its own references to read state at tap time),
// onDismiss for dim-tap dismissal (no button callback fires), and an
// optional tag so dismissPresentationsWithTag: can retract exactly this
// dialog when its presenting context goes away.
+ (void)presentWithKind:(AppErrorKind)kind
                  title:(nullable NSString *)title
                message:(nullable NSString *)message
           primaryTitle:(nullable NSString *)primaryTitle
         secondaryTitle:(nullable NSString *)secondaryTitle
          accessoryView:(nullable UIView *)accessoryView
              onPrimary:(nullable void(^)(void))onPrimary
            onSecondary:(nullable void(^)(void))onSecondary
              onDismiss:(nullable void(^)(void))onDismiss
                    tag:(nullable id)tag;

// Dismiss (without firing any callback) every live presentation whose tag
// matches (nil tag = all live presentations). Main-thread/any-thread safe:
// work is marshalled to the main queue.
+ (void)dismissPresentationsWithTag:(nullable id)tag;

// Back-compat shim: old showDialog(title, message) routes here.
+ (void)presentLegacyTitle:(nullable NSString *)title message:(nullable NSString *)message;

+ (AppErrorKind)kindForLegacyTitle:(nullable NSString *)title;

@end

NS_ASSUME_NONNULL_END
