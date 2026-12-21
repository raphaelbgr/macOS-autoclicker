//
//  DesignTokens.swift
//  macOS AutoClicker
//
//  Semantic colors used across the app. Everything resolves against the
//  system palette so we get light/dark/vibrant/contrast for free.
//

import SwiftUI

enum DesignTokens {
    /// One product name for window, About, onboarding and Info.plist (D24).
    enum Brand {
        static let name = "OCR AutoClicker"
        /// Where support requests go (Help menu, Help window, About panel).
        static let supportEmail = "autoclicker@fastsoftware.uk"
    }

    // Status colors. These stay constant across themes; semantic meaning.
    enum Status {
        static let success = Color.green
        static let warning = Color.orange
        static let error   = Color.red
        static let info    = Color.accentColor
        /// Start / running fill. Light value keeps a white label at >=4.5:1.
        static let go      = DesignTokens.dynamic(light: 0x1A7F37, dark: 0x1F7A35)
    }

    // Text colors measured for >=4.5:1 on the app's light and dark surfaces.
    // Use these for text; the Status colors are for fills, icons and marks.
    enum Text {
        static let secondary = Color.primary.opacity(0.62)
        static let warning   = DesignTokens.dynamic(light: 0xA84E00, dark: 0xFFB340)
        static let error     = DesignTokens.dynamic(light: 0xC4381F, dark: 0xFF6961)
        /// "Granted" / success text. Light 0x1A7F37 is the same green as `Status.go`.
        static let success   = DesignTokens.dynamic(light: 0x1A7F37, dark: 0x4ADE6B)
    }

    // Type ramp (macOS point sizes).
    enum TypeRamp {
        static let pageTitle   = Font.title2.bold()
        static let section     = Font.headline
        static let body        = Font.body
        static let instruction = Font.callout
        static let meta        = Font.subheadline.monospacedDigit()
    }

    // Fixed component sizes.
    enum Size {
        static let thumbnail: CGFloat = 44
        static let similarityBar: CGFloat = 160
        static let emptyIcon: CGFloat = 40
    }

    // Log category colors — mirrors the Python app's CATEGORY_COLORS.
    enum Log {
        static let match    = Color.green
        static let mismatch = Color.gray
        static let click    = Color.cyan
        static let start    = Color.green
        static let stop     = Color.orange
        static let state    = Color.purple
        static let error    = Color.red
        static let warning  = Color.yellow
        static let info     = Color.secondary
    }

    // Surface corner radii — used consistently for visual rhythm.
    enum Radius {
        static let small:  CGFloat = 8
        static let medium: CGFloat = 12
        static let large:  CGFloat = 16
        static let xl:     CGFloat = 22
    }

    // Spacing scale.
    enum Spacing {
        static let xs: CGFloat = 4
        static let s:  CGFloat = 8
        static let m:  CGFloat = 12
        static let l:  CGFloat = 16
        static let xl: CGFloat = 24
    }

    /// A color that resolves per appearance (light / dark), from 0xRRGGBB values.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func ns(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }
}
