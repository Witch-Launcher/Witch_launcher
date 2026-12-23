//
//  LiquidGlassRenderView.swift
//  LiquidGlassKit
//

import UIKit

protocol LiquidGlassRenderView: UIView {
    var preferredFramesPerSecond: Int { get set }
    var isPaused: Bool { get set }
    var autoCapture: Bool { get set }
    var touchPoint: CGPoint? { get set }
    var frames: [CGRect] { get set }
    var glassTintColor: UIColor? { get set }
    var isInteractive: Bool { get set }
    func captureBackground()
}

extension LiquidGlassView: LiquidGlassRenderView {}

enum LiquidGlassRendererMode {

    static let defaultsKey = "general.liquid_glass_use_cpu"

    /// The launcher stores preferences in its own plist, not in
    /// `UserDefaults.standard`. The app pushes the current value here after
    /// loading preferences and whenever the setting changes.
    static var overrideUseCPU: Bool?

    /// The CPU renderer is the original MTKView/Metal implementation and is
    /// only selectable on iOS 14–18. iOS 26+ always uses Apple's native
    /// `UIGlassEffect` for regular glass (and the GPU render-server fallback
    /// for thumb/lens), regardless of this preference.
    static var useCPU: Bool {
        let enabled = overrideUseCPU ?? UserDefaults.standard.bool(forKey: defaultsKey)
        guard enabled else {
            return false
        }
        if #available(iOS 26.0, *) {
            #if targetEnvironment(macCatalyst)
            return true
            #else
            return false
            #endif
        }
        return true
    }
}

enum LiquidGlassViewFactory {

    static func make(
        _ glass: LiquidGlass,
        magnification: Double = 1,
        tintColor: UIColor? = nil,
        isInteractive: Bool = false
    ) -> LiquidGlassRenderView {
        if LiquidGlassRendererMode.useCPU {
            let cpuGlass: LiquidGlassCPU
            switch glass.kind {
            case .regular:
                cpuGlass = .regular
            case .thumb:
                cpuGlass = .thumb(magnification: magnification)
            case .lens:
                cpuGlass = .lens
            }
            var configured = cpuGlass
            configured.tintColor = tintColor ?? glass.tintColor
            configured.shadowOverlay = glass.shadowOverlay
            return LiquidGlassCPUView(configured)
        }

        return LiquidGlassView(
            glass,
            tintColor: tintColor,
            isInteractive: isInteractive
        )
    }
}
