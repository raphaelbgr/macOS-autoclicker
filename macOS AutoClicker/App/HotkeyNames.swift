//
//  HotkeyNames.swift
//  macOS AutoClicker
//
//  Global KeyboardShortcuts.Name declarations. The toggle ships with a
//  default (⌃⌥⌘S) so an emergency stop works out of the box while another
//  app has focus (U03); it stays rebindable in Settings → Hotkey.
//

import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Toggle the automation loop on/off from anywhere. Control+Option+Command+S
    /// is a four-modifier chord that common apps do not claim. The default is
    /// only written when the user has no stored value, so a rebind or an
    /// explicit "clear" is never overwritten.
    static let toggleAutomation = Self(
        "toggleAutomation",
        default: .init(.s, modifiers: [.control, .option, .command])
    )
}
