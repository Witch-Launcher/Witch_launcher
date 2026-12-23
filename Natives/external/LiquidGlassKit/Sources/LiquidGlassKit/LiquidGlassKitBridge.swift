import UIKit

/// Objective-C bridge for the legacy UIKit surface category. It creates either
/// the custom LiquidGlassKit renderer or the native iOS 26 implementation and
/// keeps size, corner mask, tint and render cadence in sync.
@objc(LGKLiquidGlassView)
public final class LGKLiquidGlassView: UIView {

    private var effectView: LiquidGlassEffectView?
    private var lastTintColor: UIColor?
    private static let adaptiveTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.08)
            : UIColor(white: 0.0, alpha: 0.05)
    }
    private var lastCornerRadius: CGFloat = 14.0
    private var lastMaskedCorners: UInt = UInt(CACornerMask.layerMinXMinYCorner.rawValue
        | CACornerMask.layerMaxXMinYCorner.rawValue
        | CACornerMask.layerMinXMaxYCorner.rawValue
        | CACornerMask.layerMaxXMaxYCorner.rawValue)
    private var lastUsesCPU: Bool = false

    @objc public static var usesCPURenderer: Bool {
        LiquidGlassRendererMode.useCPU
    }

    /// The launcher stores preferences in its own plist. This pushes the
    /// current value into the renderer before surfaces are rebuilt.
    @objc public static func setUsesCPURenderer(_ useCPU: Bool) {
        LiquidGlassRendererMode.overrideUseCPU = useCPU
    }

    @objc(initWithTintColor:cornerRadius:maskedCorners:)
    public init(tintColor: UIColor?, cornerRadius: CGFloat, maskedCorners: UInt) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        lastTintColor = tintColor
        lastCornerRadius = cornerRadius
        lastMaskedCorners = maskedCorners
        lastUsesCPU = LiquidGlassRendererMode.useCPU
        rebuildEffectView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc public var preferredFramesPerSecond: Int = 30 {
        didSet {
            effectView?.preferredFramesPerSecond = max(1, preferredFramesPerSecond)
        }
    }

    @objc public func update(tintColor: UIColor?, cornerRadius: CGFloat, maskedCorners: UInt) {
        let tintChanged = lastTintColor != tintColor
        let usesCPU = LiquidGlassRendererMode.useCPU
        let rendererChanged = usesCPU != lastUsesCPU
        lastTintColor = tintColor
        lastCornerRadius = cornerRadius
        lastMaskedCorners = maskedCorners
        lastUsesCPU = usesCPU
        if tintChanged || effectView == nil || rendererChanged {
            rebuildEffectView()
        } else {
            applyGeometry()
        }
    }

    private func rebuildEffectView() {
        effectView?.removeFromSuperview()

        let effect = LiquidGlassEffect(style: .regular, isNative: false)
        effect.tintColor = lastTintColor ?? Self.adaptiveTint
        let view = LiquidGlassEffectView(effect: effect)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = false
        view.preferredFramesPerSecond = max(1, preferredFramesPerSecond)
        view.liquidGlassView?.isPaused = isHidden || window == nil
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        effectView = view
        applyGeometry()
    }

    private func applyGeometry() {
        let mask = CACornerMask(rawValue: lastMaskedCorners)
        layer.cornerRadius = max(0.0, lastCornerRadius)
        layer.maskedCorners = mask
        layer.masksToBounds = true
        effectView?.layer.cornerRadius = max(0.0, lastCornerRadius)
        effectView?.layer.maskedCorners = mask
        effectView?.layer.masksToBounds = true
        effectView?.liquidGlassView?.layer.cornerRadius = max(0.0, lastCornerRadius)
        effectView?.liquidGlassView?.layer.maskedCorners = mask
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        effectView?.liquidGlassView?.isPaused = isHidden || window == nil
    }

    public override var isHidden: Bool {
        didSet {
            effectView?.liquidGlassView?.isPaused = isHidden || window == nil
        }
    }
}
