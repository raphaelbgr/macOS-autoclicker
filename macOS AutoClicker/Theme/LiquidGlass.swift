//
//  LiquidGlass.swift
//  macOS AutoClicker
//
//  Liquid Glass design system with graceful degradation.
//
//  macOS 26 (Tahoe) and later → real `.glassEffect()` material.
//  macOS 13–25 → elegant `.regularMaterial` fallback so the app still
//  looks polished on older systems.
//
//  All custom glass UI in this app goes through these helpers so the
//  availability gate lives in exactly one place.
//

import SwiftUI

/// Availability flag for the Liquid Glass material system (macOS 26 / Tahoe).
enum LiquidGlass {
    static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

// MARK: - Glass card container

/// A floating card surface.
///
/// On macOS 26+ this renders as a real Liquid Glass panel with the given
/// shape; on earlier macOS it falls back to a vibrant regular material with
/// matching corner radius. Use this for every grouped surface in the app so
/// the visual language stays consistent across OS versions.
struct GlassCard<Content: View>: View {
    let cornerRadius: CGFloat
    let tint: Color?
    @ViewBuilder let content: () -> Content

    init(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            content()
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(opaqueBacking)
                .glassEffect(tintedGlass, in: .rect(cornerRadius: cornerRadius))
        } else {
            content()
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(opaqueBacking)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(fallbackBorderOpacity), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .overlay(tintOverlay)
        }
    }

    @available(macOS 26.0, *)
    private var tintedGlass: Glass {
        if let tint { return Glass.regular.tint(tint) }
        return Glass.regular
    }

    /// Opaque window-colored base so the card keeps rounded corners and legible
    /// text over the dimmed backdrop (D02: it used a square `.background(.background)`).
    private var opaqueBacking: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor))
    }

    private var fallbackBorderOpacity: Double { tint == nil ? 0.08 : 0.12 }

    @ViewBuilder
    private var tintOverlay: some View {
        if let tint {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.opacity(0.10))
        }
    }
}

// MARK: - View extensions

extension View {
    /// Apply the app's standard glass card container to this view.
    func glassCard(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil
    ) -> some View {
        GlassCard(cornerRadius: cornerRadius, tint: tint) { self }
    }
}
