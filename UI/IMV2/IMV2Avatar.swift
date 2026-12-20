import SwiftUI
import GianCore

/// Rounded-square Slack-style member avatar with optional presence dot.
/// Reuses `AgentLogoArt.initial(of:)` for consistent initial extraction.
struct IMV2MemberAvatar: View {
    let member: IMV2Member?
    var fallbackName: String = "?"
    var isSelf: Bool = false
    var size: CGFloat = IMV2Space.avatarMessage
    var showsPresence: Bool = false
    var presenceCutoutColor: Color = IMV2Color.background

    @ScaledMetric(relativeTo: .body) private var scaleFactor: CGFloat = 1.0

    private var scaledSize: CGFloat {
        // Cap scaling modestly so avatars stay crisp in dense sidebar rows.
        size * min(max(scaleFactor, 1.0), 1.35)
    }

    private var cornerRadius: CGFloat {
        size <= 26 ? IMV2Radius.small : IMV2Radius.medium
    }

    private var displayName: String {
        if let name = member?.displayName, !name.isEmpty { return name }
        return fallbackName
    }

    private var tint: Color {
        IMV2Color.avatarTint(for: member?.id ?? fallbackName, isSelf: isSelf)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            tile
            if showsPresence, let member {
                presenceBadge(online: member.online)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var tile: some View {
        Text(AgentLogoArt.initial(of: displayName))
            .font(.system(size: max(10, scaledSize * 0.48), weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: scaledSize, height: scaledSize)
            .background(
                tint,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
    }

    private func presenceBadge(online: Bool) -> some View {
        let dotSize: CGFloat = size >= 36 ? 11 : 8
        let borderWidth: CGFloat = size >= 36 ? 2.5 : 1.75
        return ZStack {
            Circle()
                .fill(presenceCutoutColor)
                .frame(width: dotSize + borderWidth * 2, height: dotSize + borderWidth * 2)
            if online {
                Circle()
                    .fill(IMV2Color.presence)
                    .frame(width: dotSize, height: dotSize)
            } else {
                Circle()
                    .stroke(IMV2Color.label3, lineWidth: 1.5)
                    .background(Circle().fill(presenceCutoutColor))
                    .frame(width: dotSize, height: dotSize)
            }
        }
        .offset(x: borderWidth, y: borderWidth)
    }

    private var accessibilityText: String {
        guard showsPresence, let member else { return displayName }
        return "\(displayName), \(member.online ? "active" : "away")"
    }
}

/// Subtle monochrome BOT tag (same neutral tone as timestamps, never colored).
struct IMV2BotTag: View {
    var text: String = "BOT"

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(IMV2Color.tagText)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                IMV2Color.tagBackground,
                in: RoundedRectangle(cornerRadius: IMV2Radius.tag, style: .continuous)
            )
            .accessibilityLabel("bot")
    }
}

/// Ember unread / mention count badge pill.
struct IMV2UnreadBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(IMV2Color.onBadge)
                .padding(.horizontal, count < 10 ? 6 : 7)
                .frame(minWidth: 20, minHeight: 20)
                .background(IMV2Color.badge, in: Capsule())
                .accessibilityLabel("\(count) unread")
        }
    }
}

/// Workspace logo tile for the Home header.
struct IMV2WorkspaceMark: View {
    var name: String = IMV2Preferences.fallbackWorkspaceName
    var size: CGFloat = 34
    @Environment(\.gianAccent) private var accent

    var body: some View {
        Text(AgentLogoArt.initial(of: name))
            .font(.system(size: size * 0.52, weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(IMV2Color.accent(for: accent), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Pre-rendered original-color avatar for iOS 27 Liquid Glass toolbar buttons
/// so the green presence dot and warm tile color are never template-tinted.
struct IMV2ToolbarAvatar: View {
    let member: IMV2Member?
    var fallbackName: String = "You"
    var size: CGFloat = 26

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(uiImage: render())
            .renderingMode(.original)
            .frame(width: size + 4, height: size + 4)
            .accessibilityLabel("\(member?.displayName ?? fallbackName), active")
    }

    private func render() -> UIImage {
        let total = size + 4
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = displayScale
        let tileRect = CGRect(x: 1, y: 1, width: size, height: size)
        let initial = AgentLogoArt.initial(of: member?.displayName ?? fallbackName) as NSString
        let bgColor = UIColor(IMV2Color.ownerAvatar).resolvedColor(with: traits)
        let dotColor = UIColor(IMV2Color.presence).resolvedColor(with: traits)
        let ringColor = UIColor(IMV2Color.background).resolvedColor(with: traits)

        return UIGraphicsImageRenderer(size: CGSize(width: total, height: total), format: format).image { _ in
            bgColor.setFill()
            UIBezierPath(roundedRect: tileRect, cornerRadius: IMV2Radius.small).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size * 0.48, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            let textSize = initial.size(withAttributes: attrs)
            initial.draw(
                at: CGPoint(
                    x: tileRect.midX - textSize.width / 2,
                    y: tileRect.midY - textSize.height / 2
                ),
                withAttributes: attrs
            )

            let dotSize: CGFloat = 8.5
            let ringPad: CGFloat = 1.75
            let dotOrigin = CGPoint(x: tileRect.maxX - dotSize + 2, y: tileRect.maxY - dotSize + 2)
            let ringRect = CGRect(
                x: dotOrigin.x - ringPad,
                y: dotOrigin.y - ringPad,
                width: dotSize + ringPad * 2,
                height: dotSize + ringPad * 2
            )
            ringColor.setFill()
            UIBezierPath(ovalIn: ringRect).fill()

            dotColor.setFill()
            UIBezierPath(ovalIn: CGRect(origin: dotOrigin, size: CGSize(width: dotSize, height: dotSize))).fill()
        }
        .withRenderingMode(.alwaysOriginal)
    }
}
