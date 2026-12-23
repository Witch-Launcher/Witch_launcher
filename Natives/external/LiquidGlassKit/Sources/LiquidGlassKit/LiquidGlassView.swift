//
//  LiquidGlassView.swift
//  LiquidGlass
//
//  Created by Alexey Demin on 2025-12-05.
//

import UIKit

/// GPU-only Liquid Glass renderer.
///
/// There is deliberately no CPU snapshot, no `drawHierarchy`, no
/// `CVPixelBuffer` and no per-frame Metal pass in this file.  The actual
/// backdrop capture, gaussian blur, colour matrix and edge refraction are
/// performed by Core Animation's render server (the same machinery used by
/// `UIVisualEffectView`), so the main thread only does layout.
///
/// * iOS 26+ regular glass uses Apple's real `UIGlassEffect` through the
///   private `_setGlassEffect:` entry point.
/// * iOS 14–18 (and custom thumb/lens styles on every version) use a private
///   `CABackdropLayer` with `CAFilter` blur/colour matrix and a
///   `CAMeshTransform` for the refractive rim.
/// * Mac Catalyst has no working `CABackdropLayer`, so it falls back to a
///   `UIVisualEffectView` material backdrop with the tint/sheen/rim layers on
///   top.
struct LiquidGlass {

    enum Kind {
        case regular
        case thumb
        case lens
    }

    var kind: Kind = .regular

    /// Explicit tint applied by the glass effect view / ObjC bridge.
    var tintColor: UIColor?

    /// Fallback tint used by the custom renderer (matches the old shader).
    var materialTint: SIMD4<Float> = .zero

    /// Simulated glass depth in points.  Also drives the mesh displacement.
    var glassThickness: Float = 10

    /// Refractive index of the simulated glass.
    var refractiveIndex: Float = 1.5

    /// Backdrop blur radius in points.
    var blurRadius: CGFloat = 0.25

    /// Adds the inner pill shadow used by the thumb and lens styles.
    var shadowOverlay: Bool = false

    static func thumb(magnification: Double = 1) -> Self {
        .init(
            kind: .thumb,
            materialTint: .init(x: 0.9, y: 0.95, z: 1.0, w: 0.15),
            glassThickness: 10,
            refractiveIndex: 1.11,
            blurRadius: 0,
            shadowOverlay: true
        )
    }

    static let lens = Self.init(
        kind: .lens,
        materialTint: .zero,
        glassThickness: 6,
        refractiveIndex: 1.1,
        blurRadius: 0,
        shadowOverlay: true
    )

    static let regular = Self.init(
        kind: .regular,
        tintColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? #colorLiteral(red: 0, green: 0.04958364581, blue: 0.09951775161, alpha: 0.7981493615)
                : #colorLiteral(red: 0.9023525731, green: 0.9509486998, blue: 1, alpha: 0.8002892298)
        },
        materialTint: .zero,
        glassThickness: 10,
        refractiveIndex: 1.5,
        blurRadius: 0.25,
        shadowOverlay: false
    )
}

final class ShadowView: UIView {

    init() {
        super.init(frame: .zero)

        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.compositingFilter = "multiplyBlendMode"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let shadowRadius = 3.5
        let path = UIBezierPath(roundedRect: bounds.insetBy(dx: -1, dy: -shadowRadius / 2), cornerRadius: bounds.height / 2)
        let innerPill = UIBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: shadowRadius / 2), cornerRadius: bounds.height / 2).reversing()
        path.append(innerPill)
        layer.shadowPath = path.cgPath
        layer.shadowRadius = shadowRadius
        layer.shadowOpacity = 0.2
        layer.shadowOffset = .init(width: 0, height: shadowRadius + 2)
    }
}

// MARK: - Render server primitives

private enum LiquidGlassRuntime {

    static func makeBackdropLayer() -> CALayer? {
        guard let cls = NSClassFromString("CABackdropLayer") as? NSObject.Type else {
            return nil
        }
        return cls.init() as? CALayer
    }

    static func makeFilter(_ name: String) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as AnyObject as? NSObject else {
            return nil
        }
        let selector = NSSelectorFromString("filterWithName:")
        guard cls.responds(to: selector),
              let result = cls.perform(selector, with: name) else {
            return nil
        }
        return result.takeUnretainedValue() as? NSObject
    }

    static func setValue(_ object: NSObject, _ key: String, _ value: Any) {
        object.setValue(value, forKey: key)
    }

    static func setIfSupported(_ layer: CALayer, _ key: String, _ value: Any) {
        let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
        guard layer.responds(to: NSSelectorFromString(setter)) else {
            return
        }
        layer.setValue(value, forKey: key)
    }

    static func colorMatrixValue(saturation: Float, brightness: Float) -> NSValue {
        let redLuma: Float = 0.2126
        let greenLuma: Float = 0.7152
        let blueLuma: Float = 0.0722
        let inverse = 1 - saturation
        let matrix: [Float] = [
            redLuma * inverse + saturation, greenLuma * inverse, blueLuma * inverse, 0, brightness,
            redLuma * inverse, greenLuma * inverse + saturation, blueLuma * inverse, 0, brightness,
            redLuma * inverse, greenLuma * inverse, blueLuma * inverse + saturation, 0, brightness,
            0, 0, 0, 1, 0
        ]
        return matrix.withUnsafeBytes { bytes in
            NSValue(bytes: bytes.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        }
    }

    @available(iOS 26.0, *)
    static func makeGlassEffect(tint: UIColor?, interactive: Bool) -> NSObject? {
        let effect = UIGlassEffect(style: .regular)
        effect.tintColor = tint
        effect.isInteractive = interactive
        return effect
    }

    @discardableResult
    static func setGlassEffect(_ effect: NSObject?, on view: UIView) -> Bool {
        let selector = NSSelectorFromString("_setGlassEffect:")
        guard view.responds(to: selector) else {
            return false
        }
        view.perform(selector, with: effect)
        return true
    }
}

// MARK: - Mesh transform

private enum LiquidGlassMesh {

    struct Point3D {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
    }

    struct Vertex {
        var from: CGPoint
        var to: Point3D
    }

    struct Face {
        var indices: (UInt32, UInt32, UInt32, UInt32)
        var w: (Float, Float, Float, Float)
    }

    private static let transformClass: NSObject? = {
        let name = ("CAMutable" as NSString).appendingFormat("MeshTransform")
        return NSClassFromString(name as String) as AnyObject as? NSObject
    }()

    static func make(size: CGSize, cornerRadius: CGFloat, edgeDistance: CGFloat, magnitude: CGFloat) -> NSObject? {
        guard let transformClass else {
            return nil
        }

        let width = size.width
        let height = size.height
        guard width > 1, height > 1 else {
            return nil
        }

        let xs = axisCoordinates(length: width, edge: edgeDistance, steps: 4)
        let ys = axisCoordinates(length: height, edge: edgeDistance, steps: 4)
        guard xs.count >= 2, ys.count >= 2 else {
            return nil
        }

        let magnitudeU = magnitude / width
        let magnitudeV = magnitude / height

        var vertices: [Vertex] = []
        vertices.reserveCapacity(xs.count * ys.count)

        for y in ys {
            for x in xs {
                let sdf = roundedRectSDF(x: x, y: y, width: width, height: height, cornerRadius: cornerRadius)
                let distanceToEdge = max(0, -sdf)
                let weight = max(0, min(1, 1 - distanceToEdge / max(edgeDistance, 0.001)))
                let eased = weight * weight * (3 - 2 * weight)
                let normal = roundedRectGradient(x: x, y: y, width: width, height: height, cornerRadius: cornerRadius)
                let u = x / width
                let v = y / height
                let fromX = max(0, min(1, u - normal.x * eased * magnitudeU))
                let fromY = max(0, min(1, v - normal.y * eased * magnitudeV))
                vertices.append(Vertex(from: CGPoint(x: fromX, y: fromY), to: Point3D(x: u, y: v, z: 0)))
            }
        }

        var faces: [Face] = []
        faces.reserveCapacity((xs.count - 1) * (ys.count - 1))
        for row in 0..<(ys.count - 1) {
            for column in 0..<(xs.count - 1) {
                let topLeft = UInt32(row * xs.count + column)
                let topRight = topLeft + 1
                let bottomLeft = UInt32((row + 1) * xs.count + column)
                let bottomRight = bottomLeft + 1
                faces.append(Face(indices: (topLeft, topRight, bottomRight, bottomLeft), w: (0, 0, 0, 0)))
            }
        }

        let selector = NSSelectorFromString("meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:")
        guard let method = transformClass.method(for: selector) else {
            return nil
        }
        typealias Create = @convention(c) (
            AnyObject,
            Selector,
            UInt,
            UnsafeMutableRawPointer,
            UInt,
            UnsafeMutableRawPointer,
            NSString
        ) -> NSObject?
        let create = unsafeBitCast(method, to: Create.self)

        var mutableVertices = vertices
        var mutableFaces = faces
        let result: NSObject? = mutableVertices.withUnsafeMutableBufferPointer { vertexBuffer in
            mutableFaces.withUnsafeMutableBufferPointer { faceBuffer in
                create(
                    transformClass,
                    selector,
                    UInt(vertexBuffer.count),
                    UnsafeMutableRawPointer(vertexBuffer.baseAddress!),
                    UInt(faceBuffer.count),
                    UnsafeMutableRawPointer(faceBuffer.baseAddress!),
                    "none" as NSString
                )
            }
        }
        guard let result else {
            return nil
        }

        let subdivisionSelector = NSSelectorFromString("setSubdivisionSteps:")
        if let method = result.method(for: subdivisionSelector) {
            typealias SetSubdivision = @convention(c) (AnyObject, Selector, Int) -> Void
            unsafeBitCast(method, to: SetSubdivision.self)(result, subdivisionSelector, 0)
        }
        return result
    }

    private static func axisCoordinates(length: CGFloat, edge: CGFloat, steps: Int) -> [CGFloat] {
        guard length > 0 else {
            return [0]
        }
        let edge = min(edge, length / 2)
        guard edge > 0.5 else {
            return (0...max(1, steps)).map { length * CGFloat($0) / CGFloat(max(1, steps)) }
        }

        let edgeSteps = 4
        let innerSteps = max(2, steps)
        var values: [CGFloat] = []
        values.reserveCapacity(edgeSteps * 2 + innerSteps + 1)

        for index in 0...edgeSteps {
            values.append(edge * CGFloat(index) / CGFloat(edgeSteps))
        }

        let innerStart = edge
        let innerEnd = length - edge
        if innerEnd > innerStart + 0.5 {
            for index in 1..<innerSteps {
                values.append(innerStart + (innerEnd - innerStart) * CGFloat(index) / CGFloat(innerSteps))
            }
        }

        for index in 0...edgeSteps {
            values.append(length - edge + edge * CGFloat(index) / CGFloat(edgeSteps))
        }

        var result: [CGFloat] = []
        result.reserveCapacity(values.count)
        for value in values {
            if let last = result.last, abs(last - value) <= 0.01 {
                continue
            }
            result.append(value)
        }
        return result
    }

    private static func roundedRectSDF(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> CGFloat {
        let pointX = x - width / 2
        let pointY = y - height / 2
        let halfWidth = width / 2
        let halfHeight = height / 2
        let qx = abs(pointX) - halfWidth + cornerRadius
        let qy = abs(pointY) - halfHeight + cornerRadius
        let outside = hypot(max(qx, 0), max(qy, 0))
        let inside = min(max(qx, qy), 0)
        return outside + inside - cornerRadius
    }

    private static func roundedRectGradient(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> (x: CGFloat, y: CGFloat) {
        let pointX = x - width / 2
        let pointY = y - height / 2
        let halfWidth = width / 2
        let halfHeight = height / 2
        let qx = abs(pointX) - halfWidth + cornerRadius
        let qy = abs(pointY) - halfHeight + cornerRadius

        if qx > 0 && qy > 0 {
            let length = hypot(qx, qy)
            if length > 0.0001 {
                return (pointX.sign == .minus ? -qx / length : qx / length,
                        pointY.sign == .minus ? -qy / length : qy / length)
            }
        }
        if qx > qy {
            return (pointX.sign == .minus ? -1 : 1, 0)
        }
        return (0, pointY.sign == .minus ? -1 : 1)
    }
}

// MARK: - View

final class LiquidGlassView: UIView {

    private struct MeshKey: Equatable {
        var width: CGFloat
        var height: CGFloat
        var cornerRadius: CGFloat
        var edgeDistance: CGFloat
        var magnitude: CGFloat
    }

    let liquidGlass: LiquidGlass

    /// Explicit tint supplied by `LiquidGlassEffectView` / `LGKLiquidGlassView`.
    var glassTintColor: UIColor? {
        didSet {
            if useNativeGlass {
                applyNativeGlassIfNeeded(force: true)
            } else {
                updateColors()
            }
        }
    }

    /// Native iOS 26 interactive glass flag.
    var isInteractive: Bool = false {
        didSet {
            if useNativeGlass {
                applyNativeGlassIfNeeded(force: true)
            }
        }
    }

    /// Kept for source compatibility with the old MTKView-based renderer.
    /// The render server composites at the display refresh rate, so this value
    /// has no effect anymore.
    var preferredFramesPerSecond: Int = 60

    /// Kept for source compatibility. No CPU capture exists to pause.
    var isPaused: Bool = false

    /// Kept for source compatibility with the old renderer.
    var autoCapture: Bool = true
    var touchPoint: CGPoint?
    var frames: [CGRect] = []

    private var useNativeGlass: Bool
    private var nativeGlassApplied = false
    private var nativeGlassEffect: NSObject?
    private var lastNativeCornerRadius: CGFloat = -1
    private var lastNativeTint: UIColor?
    private var lastNativeInteractive: Bool?

    private var customLayersInstalled = false
    private let contentLayer = CALayer()
    private var backdropLayer: CALayer?
    private var fallbackBlurView: UIVisualEffectView?
    private let tintLayer = CALayer()
    private let sheenLayer = CAGradientLayer()
    private let rimLayer = CAGradientLayer()
    private let rimMask = CAShapeLayer()
    private weak var shadowView: ShadowView?

    private var lastBlurRadius: CGFloat = -1
    private var lastKind: LiquidGlass.Kind?
    private var lastMeshKey: MeshKey?

    init(_ liquidGlass: LiquidGlass, tintColor: UIColor? = nil, isInteractive: Bool = false) {
        self.liquidGlass = liquidGlass
        self.glassTintColor = tintColor
        self.isInteractive = isInteractive
        self.useNativeGlass = Self.supportsNativeGlass(liquidGlass)

        super.init(frame: .zero)

        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = isInteractive && useNativeGlass
        layer.masksToBounds = false

        if useNativeGlass {
            // The real Apple glass is applied once the view has a window.
        } else {
            setupCustomLayers()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func captureBackground() {
        // Intentionally empty: there is no CPU capture in the render-server path.
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if useNativeGlass {
            applyNativeGlassIfNeeded(force: true)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if useNativeGlass {
            applyNativeGlassIfNeeded(force: true)
        } else {
            updateColors()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        if useNativeGlass {
            applyNativeGlassIfNeeded()
            return
        }

        guard customLayersInstalled else {
            return
        }

        let bounds = self.bounds
        let radius = max(0, layer.cornerRadius)

        contentLayer.frame = bounds
        contentLayer.cornerRadius = radius
        contentLayer.cornerCurve = layer.cornerCurve
        contentLayer.maskedCorners = layer.maskedCorners

        if let blur = fallbackBlurView {
            blur.frame = bounds
            blur.layer.cornerRadius = radius
            blur.layer.cornerCurve = layer.cornerCurve
            blur.layer.maskedCorners = layer.maskedCorners
            blur.clipsToBounds = true
        }
        backdropLayer?.frame = bounds
        tintLayer.frame = bounds
        sheenLayer.frame = bounds
        rimLayer.frame = bounds
        rimMask.frame = bounds

        let inset: CGFloat = 0.5
        let rimRect = bounds.insetBy(dx: inset, dy: inset)
        let rimRadius = max(0, radius - inset)
        rimMask.path = UIBezierPath(roundedRect: rimRect, cornerRadius: rimRadius).cgPath
        rimMask.lineWidth = liquidGlass.kind == .regular ? 1.0 : 0.8

        shadowView?.frame = bounds

        updateColors()
        updateBackdropStyle()
        updateMeshIfNeeded()
    }

    // MARK: - Custom render-server path

    private static func supportsNativeGlass(_ liquidGlass: LiquidGlass) -> Bool {
        guard liquidGlass.kind == .regular else {
            return false
        }
        if #available(iOS 26.0, *) {
            #if targetEnvironment(macCatalyst)
            return false
            #else
            return NSClassFromString("UIGlassEffect") != nil
            #endif
        }
        return false
    }

    private func setupCustomLayers() {
        guard !customLayersInstalled else {
            return
        }
        customLayersInstalled = true

        #if targetEnvironment(macCatalyst)
        // CABackdropLayer is inert on Mac Catalyst (it renders nothing), so
        // use UIKit's supported blur material as the render-server backdrop.
        let useBackdropLayer = false
        #else
        let useBackdropLayer = true
        #endif

        if useBackdropLayer, let backdrop = LiquidGlassRuntime.makeBackdropLayer() {
            backdropLayer = backdrop
            LiquidGlassRuntime.setIfSupported(backdrop, "layerUsesCoreImageFilters", NSNumber(value: false))
            LiquidGlassRuntime.setIfSupported(backdrop, "windowServerAware", NSNumber(value: true))
            LiquidGlassRuntime.setIfSupported(backdrop, "groupName", UUID().uuidString)
            LiquidGlassRuntime.setIfSupported(backdrop, "scale", NSNumber(value: liquidGlass.kind == .regular ? 0.5 : 1.0))
            LiquidGlassRuntime.setIfSupported(backdrop, "marginWidth", NSNumber(value: max(8, liquidGlass.blurRadius * 2)))
        } else {
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            blur.isUserInteractionEnabled = false
            addSubview(blur)
            fallbackBlurView = blur
        }

        layer.addSublayer(contentLayer)
        contentLayer.masksToBounds = true
        contentLayer.backgroundColor = UIColor.clear.cgColor
        contentLayer.cornerCurve = layer.cornerCurve
        contentLayer.maskedCorners = layer.maskedCorners

        if let backdropLayer {
            contentLayer.addSublayer(backdropLayer)
        }

        contentLayer.addSublayer(tintLayer)
        contentLayer.addSublayer(sheenLayer)
        contentLayer.addSublayer(rimLayer)

        rimLayer.mask = rimMask
        rimMask.fillColor = UIColor.clear.cgColor
        rimMask.strokeColor = UIColor.white.cgColor
        rimMask.lineWidth = 1
        rimLayer.isHidden = liquidGlass.kind == .regular

        configureOverlayStyles()

        if liquidGlass.shadowOverlay {
            let shadow = ShadowView()
            addSubview(shadow)
            shadowView = shadow
        }
    }

    private func configureOverlayStyles() {
        let isSmall = liquidGlass.kind != .regular

        sheenLayer.colors = [
            UIColor.white.withAlphaComponent(isSmall ? 0.14 : 0.0).cgColor,
            UIColor.white.withAlphaComponent(isSmall ? 0.03 : 0.0).cgColor,
            UIColor.clear.cgColor
        ]
        sheenLayer.locations = [0, 0.35, 1]
        sheenLayer.startPoint = CGPoint(x: 0, y: 0)
        sheenLayer.endPoint = CGPoint(x: 1, y: 1)

        rimLayer.colors = [
            UIColor.white.withAlphaComponent(isSmall ? 0.30 : 0.08).cgColor,
            UIColor.white.withAlphaComponent(isSmall ? 0.08 : 0.02).cgColor,
            UIColor.clear.cgColor
        ]
        rimLayer.locations = [0, 0.4, 1]
        rimLayer.startPoint = CGPoint(x: 0, y: 0)
        rimLayer.endPoint = CGPoint(x: 1, y: 1)
    }

    private func updateColors() {
        let traits = traitCollection
        let explicit = glassTintColor?.resolvedColor(with: traits)
        let fallback = liquidGlass.tintColor?.resolvedColor(with: traits)

        let color: UIColor?
        if let explicit {
            color = explicit.withAlphaComponent(explicit.cgColor.alpha * 0.8)
        } else if let fallback {
            color = fallback.withAlphaComponent(fallback.cgColor.alpha * 0.8)
        } else if liquidGlass.materialTint.w > 0 {
            color = UIColor(
                red: CGFloat(liquidGlass.materialTint.x),
                green: CGFloat(liquidGlass.materialTint.y),
                blue: CGFloat(liquidGlass.materialTint.z),
                alpha: CGFloat(liquidGlass.materialTint.w) * 0.8
            )
        } else {
            color = nil
        }

        tintLayer.backgroundColor = color?.cgColor
        tintLayer.isHidden = color == nil || (color?.cgColor.alpha ?? 0) <= 0.001
    }

    private func updateBackdropStyle() {
        guard let backdropLayer else {
            return
        }
        guard lastBlurRadius != liquidGlass.blurRadius || lastKind != liquidGlass.kind else {
            return
        }

        let blur = LiquidGlassRuntime.makeFilter("gaussianBlur")
        if let blur {
            LiquidGlassRuntime.setValue(blur, "inputRadius", NSNumber(value: Double(liquidGlass.blurRadius)))
            LiquidGlassRuntime.setValue(blur, "inputNormalizeEdges", NSNumber(value: true))
        }

        let colorMatrix: NSObject?
        if liquidGlass.kind != .regular {
            let filter = LiquidGlassRuntime.makeFilter("colorMatrix")
            if let filter {
                let value = LiquidGlassRuntime.colorMatrixValue(saturation: 1.05, brightness: 0.0)
                LiquidGlassRuntime.setValue(filter, "inputColorMatrix", value)
                LiquidGlassRuntime.setValue(filter, "inputBackdropAware", NSNumber(value: true))
            }
            colorMatrix = filter
        } else {
            colorMatrix = nil
        }

        backdropLayer.filters = [colorMatrix, blur].compactMap { $0 }
        LiquidGlassRuntime.setIfSupported(backdropLayer, "marginWidth", NSNumber(value: max(8, liquidGlass.blurRadius * 2)))

        lastBlurRadius = liquidGlass.blurRadius
        lastKind = liquidGlass.kind
    }

    private func updateMeshIfNeeded() {
        guard let backdropLayer else {
            return
        }

        let size = bounds.size
        let cornerRadius = min(max(0, layer.cornerRadius), min(size.width, size.height) / 2)
        guard size.width > 1, size.height > 1, cornerRadius > 0.5 else {
            if lastMeshKey != nil {
                if backdropLayer.responds(to: NSSelectorFromString("setMeshTransform:")) {
                    backdropLayer.setValue(nil, forKey: "meshTransform")
                }
                lastMeshKey = nil
            }
            return
        }

        let edgeDistance = min(12, cornerRadius)
        let magnitude = max(6, CGFloat(liquidGlass.glassThickness) * 1.8)
        let key = MeshKey(
            width: size.width,
            height: size.height,
            cornerRadius: cornerRadius,
            edgeDistance: edgeDistance,
            magnitude: magnitude
        )
        guard key != lastMeshKey else {
            return
        }
        lastMeshKey = key

        guard backdropLayer.responds(to: NSSelectorFromString("setMeshTransform:")) else {
            return
        }
        if let mesh = LiquidGlassMesh.make(
            size: size,
            cornerRadius: cornerRadius,
            edgeDistance: edgeDistance,
            magnitude: magnitude
        ) {
            backdropLayer.setValue(mesh, forKey: "meshTransform")
        }
    }

    // MARK: - Native iOS 26 path

    private var nativeTintColor: UIColor? {
        glassTintColor?.resolvedColor(with: traitCollection)
    }

    private func applyNativeGlassIfNeeded(force: Bool = false) {
        guard useNativeGlass else {
            return
        }
        guard window != nil else {
            return
        }

        let radius = layer.cornerRadius
        let tint = nativeTintColor
        if nativeGlassApplied, !force,
           lastNativeCornerRadius == radius,
           lastNativeTint == tint,
           lastNativeInteractive == isInteractive {
            return
        }

        guard #available(iOS 26.0, *) else {
            fallbackToCustomLayers()
            return
        }
        guard let effect = LiquidGlassRuntime.makeGlassEffect(tint: tint, interactive: isInteractive) else {
            fallbackToCustomLayers()
            return
        }
        guard LiquidGlassRuntime.setGlassEffect(effect, on: self) else {
            fallbackToCustomLayers()
            return
        }

        nativeGlassEffect = effect
        nativeGlassApplied = true
        lastNativeCornerRadius = radius
        lastNativeTint = tint
        lastNativeInteractive = isInteractive
        contentLayer.isHidden = true
    }

    private func fallbackToCustomLayers() {
        guard useNativeGlass else {
            return
        }
        useNativeGlass = false
        nativeGlassApplied = false
        if #available(iOS 26.0, *) {
            LiquidGlassRuntime.setGlassEffect(nil, on: self)
        }
        nativeGlassEffect = nil
        setupCustomLayers()
        setNeedsLayout()
    }
}
