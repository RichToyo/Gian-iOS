import SwiftUI
import UIKit

/// Gian iOS v2 design tokens: Slack iOS 27 layout geometry with Gian's warm
/// light/dark canvas, cocoa labels, and ember default accent.
enum IMV2Color {
    /// Warm canvas: #FEFDFB light / #15171B dark.
    static let background = Color(light: 0xFEFDFB, dark: 0x15171B)
    /// Elevated surface (cards, composer, sheets): #FFFFFF light / #1D1E21 dark.
    static let surface = Color(light: 0xFFFFFF, dark: 0x1D1E21)
    /// Secondary surface (code blocks, reaction pills, segmented track): #F7F4F0 / #242528.
    static let surface2 = Color(light: 0xF7F4F0, dark: 0x242528)
    /// Subtle fill (search field, pressed row).
    static let fill = Color(light: 0x1C1410, lightOpacity: 0.06, dark: 0xFFFFFF, darkOpacity: 0.08)

    /// Primary cocoa ink: #1C1410 light / #E7E8EB dark.
    static let label = Color(light: 0x1C1410, dark: 0xE7E8EB)
    /// Secondary label: #5C534D light / #B6B7BB dark.
    static let label2 = Color(light: 0x5C534D, dark: 0xB6B7BB)
    /// Tertiary label (timestamps, placeholders, >=4.5:1): #78726C light / #97989B dark.
    static let label3 = Color(light: 0x78726C, dark: 0x97989B)

    /// Hairline dividers.
    static let hairline = Color(light: 0x1C1410, lightOpacity: 0.11, dark: 0xFFFFFF, darkOpacity: 0.10)
    /// Stronger borders (cards, code blocks, composer).
    static let hairline2 = Color(light: 0x1C1410, lightOpacity: 0.22, dark: 0xFFFFFF, darkOpacity: 0.20)

    /// Default ember accent tokens (can be overridden by `GianAccent` from environment).
    static let emberAccent = Color(light: 0xB8492E, dark: 0xEE8266)
    static let emberAccentText = Color(light: 0x932E14, dark: 0xFFA282)
    static let emberAccentSoft = Color(light: 0xB8492E, lightOpacity: 0.12, dark: 0xEE8266, darkOpacity: 0.18)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x16100E)

    /// Selected sidebar row (ember fill).
    static let selection = Color(light: 0xB8492E, dark: 0x9F422B)
    static let onSelection = Color.white

    /// Soft top gradient wash behind workspace header.
    static let workspaceWash = Color(light: 0xF2B8A1, dark: 0x621E16)

    /// @you mention highlight (warmed amber).
    static let youSoft = Color(light: 0xF8CA65, lightOpacity: 0.40, dark: 0xE1B75C, darkOpacity: 0.22)
    static let youText = Color(light: 0x6C4302, dark: 0xF6D480)

    /// Unread / mention count badge and "New" divider.
    static let badge = Color(light: 0xD02A3A, dark: 0xEC5258)
    static let onBadge = Color.white

    /// Active presence dot (bots and people).
    static let presence = Color(light: 0x0FA05C, dark: 0x35C177)

    /// Later due reminders.
    static let reminder = Color(light: 0x9D5300, dark: 0xEBB353)
    static let reminderSoft = Color(light: 0xD58D25, lightOpacity: 0.16, dark: 0xEBB353, darkOpacity: 0.16)

    /// Subtle monochrome BOT tag.
    static let tagBackground = Color(light: 0x1C1410, lightOpacity: 0.08, dark: 0xFFFFFF, darkOpacity: 0.12)
    static let tagText = Color(light: 0x5C534D, dark: 0xBCBEC1)

    /// Owner avatar warm clay tone.
    static let ownerAvatar = Color(light: 0xBB8D6F, dark: 0x95694C)

    /// Six deterministic avatar tile tints (keyed by member ID, never by host/machine).
    static let avatarPalette: [Color] = [
        Color(light: 0xCC6349, dark: 0xDA6F54), // ember
        Color(light: 0x008E8E, dark: 0x289F9F), // teal
        Color(light: 0x9553A4, dark: 0xAB68BA), // plum
        Color(light: 0x3B834E, dark: 0x519962), // moss
        Color(light: 0x4C62B3, dark: 0x627ACE), // ink
        Color(light: 0xAB9017, dark: 0xB89D2B), // citron
    ]

    static func avatarTint(for memberID: String, isSelf: Bool = false) -> Color {
        if isSelf { return ownerAvatar }
        var hash: UInt64 = 14695981039346656037
        for byte in memberID.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return avatarPalette[Int(hash % UInt64(avatarPalette.count))]
    }

    static func accent(for preset: GianAccent) -> Color {
        preset == .ember ? emberAccent : preset.color
    }

    static func accentText(for preset: GianAccent) -> Color {
        preset == .ember ? emberAccentText : preset.text
    }

    static func accentSoft(for preset: GianAccent) -> Color {
        preset == .ember ? emberAccentSoft : preset.soft
    }

    static func selectionFill(for preset: GianAccent) -> Color {
        preset == .ember ? selection : preset.color
    }
}

enum IMV2Space {
    static let xs: CGFloat = 2
    static let sm: CGFloat = 4
    static let pillPad: CGFloat = 6
    static let md: CGFloat = 8
    static let gap: CGFloat = 12
    static let margin: CGFloat = 16
    static let cardPad: CGFloat = 20
    static let sectionGap: CGFloat = 24
    static let emptyRhythm: CGFloat = 32

    static let rowHeight: CGFloat = 44
    static let pillHeight: CGFloat = 44
    static let fabSize: CGFloat = 56
    static let avatarRow: CGFloat = 24
    static let avatarMessage: CGFloat = 36
    static let avatarList: CGFloat = 40
    static let avatarMini: CGFloat = 20
    static let readableMeasure: CGFloat = 680
}

enum IMV2Radius {
    static let tag: CGFloat = 4
    static let small: CGFloat = 6
    static let medium: CGFloat = 8
    static let card: CGFloat = 14
    static let sheet: CGFloat = 22
}

/// Default accent for IM v2 is ember (per v2 design spec), while preserving
/// user selection across all 8 GianAccent presets.
enum IMV2Preferences {
    static let accentStorageKey = "gian.imv2.accent"
    static let appearanceStorageKey = "gian.appearance"
    static let defaultAccent: GianAccent = .ember
    /// Shown until `GET /v1/me` has told us the workspace's name.
    static let fallbackWorkspaceName = "Workspace"
}
