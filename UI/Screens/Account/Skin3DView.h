#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, Skin3DModel) {
    // Steve: 4 px arms
    Skin3DModelClassic = 0,
    // Alex: 3 px arms
    Skin3DModelSlim = 1,
    // Detect the model from the skin texture (skinview-utils algorithm).
    Skin3DModelAuto = 2,
};

typedef NS_ENUM(NSInteger, Skin3DAnimation) {
    Skin3DAnimationNone = 0,
    Skin3DAnimationIdle,
    Skin3DAnimationWalk,
    Skin3DAnimationRun,
};

/// True 3D Minecraft skin renderer (SceneKit). Builds the humanoid out of
/// boxes UV-mapped to the 64x64 skin texture, including the outer
/// (hat/jacket/sleeves/pants) layer. Ports the rendering rules from
/// skinview3d/skinview-utils (MIT): HD skins, legacy 64x32 conversion,
/// automatic slim detection, opaque-skin overlay fixing, capes and the
/// idle/walk/run player animations. Drag to rotate, pinch to zoom,
/// double-tap to reset. Used by the account panel for every account type.
@interface Skin3DView : UIView

// Auto-rotates the model. Default NO.
@property (nonatomic, assign) BOOL autoRotate;

// Player preview animation. Default Skin3DAnimationIdle.
@property (nonatomic, assign) Skin3DAnimation animation;

// Controls how large the model appears in the viewport. 96 is the neutral
// value; smaller values zoom out and larger values zoom in. Default 96.
@property (nonatomic, assign) CGFloat previewSize;

/// Rebuilds the humanoid from `image`. Pass Skin3DModelAuto to let the
/// renderer detect classic vs. slim from the texture's unused arm pixels.
- (void)setSkinImage:(nullable UIImage *)image model:(Skin3DModel)model;

/// Attaches a cape texture (64x32, 22x17 or 46x22; HD multiples allowed).
/// Pass nil to remove the cape.
- (void)setCapeImage:(nullable UIImage *)image;

@end

NS_ASSUME_NONNULL_END
