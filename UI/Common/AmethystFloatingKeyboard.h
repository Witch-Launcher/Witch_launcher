#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted when the "Floating keyboard" setting changes so a live keyboard
/// session can switch between the floating panel and the system keyboard.
extern NSNotificationName const AmethystFloatingKeyboardSettingDidChangeNotification;

@interface AmethystFloatingKeyboard : NSObject

@property (class, readonly) AmethystFloatingKeyboard *shared;

/// Backed by `control.floating_keyboard` (default OFF).
+ (BOOL)isEnabled;

/// Replaces the responder's inputView with an empty view so the system
/// keyboard stays hidden while the responder remains first responder.
/// Returns NO when floating input is disabled or the responder cannot host it
/// (e.g. a custom inputView picker).
- (BOOL)prepareResponder:(UIResponder *)responder;

/// Restores the responder's original inputView / inputAccessoryView.
- (void)restoreResponder:(UIResponder *)responder;

- (BOOL)isPreparedResponder:(UIResponder *)responder;

/// Adds a Done accessory to the system keyboard of launcher text fields.
+ (void)attachDoneAccessoryToResponder:(UIResponder *)responder;

- (void)presentForResponder:(UIResponder *)responder;
- (void)responderDidResign:(UIResponder *)responder;
- (void)reloadEnabledState;
- (void)dismissKeyboard;

@end

NS_ASSUME_NONNULL_END
