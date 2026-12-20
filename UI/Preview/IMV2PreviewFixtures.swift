import Foundation
import UIKit
import GianCore

/// Fictional offline preview fixtures and mock HTTP transport for Gian iOS v2.
/// All workspace data, names, and messages are 100% fictional and safe for public builds.
enum IMV2PreviewScreen: String, Sendable {
    case enroll
    case home
    case dms
    case activity
    case later
    case search
    case channel
    case dm
    case thread
    case drawer
    case you
    case lightbox
    case mention
    case threads
}

struct IMV2PreviewLaunchConfig: Sendable, Equatable {
    let enabled: Bool
    let screen: IMV2PreviewScreen

    static func fromProcessArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> IMV2PreviewLaunchConfig {
        let enabled = arguments.contains("-imv2Preview")
        guard enabled else {
            return IMV2PreviewLaunchConfig(enabled: false, screen: .home)
        }
        if let idx = arguments.firstIndex(of: "-imv2PreviewScreen"),
           arguments.indices.contains(idx + 1),
           let parsed = IMV2PreviewScreen(rawValue: arguments[idx + 1]) {
            return IMV2PreviewLaunchConfig(enabled: true, screen: parsed)
        }
        return IMV2PreviewLaunchConfig(enabled: true, screen: .home)
    }

    /// `-imv2InjectPush '{"gian":{"conversation_id":…,"root_id":…}}'`: an APNs
    /// payload handled like a notification tap (simulator routing tests).
    static func injectedPushUserInfo(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> [AnyHashable: Any]? {
        guard let idx = arguments.firstIndex(of: "-imv2InjectPush"),
              arguments.indices.contains(idx + 1),
              let data = arguments[idx + 1].data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}

enum IMV2PreviewFixtures {
    static let companyID = "cmp_harborlabs"
    /// Fictional workspace name, served by the preview `/v1/me`.
    static let workspaceName = "Harbor Labs"
    static let serverURL = URL(string: "https://im.harborlabs.example")!

    // Fictional reference instant: 2026-12-19 09:42:00 UTC.
    static let referenceNow = Date(timeIntervalSince1970: 1_797_673_320)

    // Member IDs
    static let meID = "mem_alex"
    static let mayaID = "mem_maya"
    static let devBotID = "bot_dev"
    static let reviewBotID = "bot_review"
    static let scribeBotID = "bot_scribe"
    static let patchBotID = "bot_patch"
    static let opsBotID = "bot_ops"
    static let atlasBotID = "bot_atlas"

    // Conversation IDs
    static let releaseChannelID = "conv_ch_release"
    static let buildChannelID = "conv_ch_build"
    static let designReviewChannelID = "conv_ch_design_review"
    static let generalChannelID = "conv_ch_general"
    static let ideasChannelID = "conv_ch_ideas"

    static let dmDevBotID = "conv_dm_dev"
    static let dmReviewBotID = "conv_dm_review"
    static let dmScribeBotID = "conv_dm_scribe"
    static let dmPatchBotID = "conv_dm_patch"
    static let dmOpsBotID = "conv_dm_ops"
    static let dmAtlasBotID = "conv_dm_atlas"
    static let dmMayaID = "conv_dm_maya"

    // Key message IDs
    static let releaseThreadRootID = "msg_rel_04"
    static let buildThreadRootID = "msg_bld_02"
    static let generalThreadRootID = "msg_gen_01"

    /// Composer text for the `mention` preview: the trailing "@" opens the bot picker.
    static let mentionDraft = "Can one of you look at the flaky upload test? @"

    /// Live "working…" indicators: Dev Bot in its DM, and in the #release thread.
    static func workingIndicators() -> [IMV2WorkingIndicator] {
        [
            IMV2WorkingIndicator(
                conversationID: dmDevBotID,
                actorID: devBotID,
                phase: .working,
                updatedAt: referenceNow.addingTimeInterval(-20)
            ),
            IMV2WorkingIndicator(
                conversationID: releaseChannelID,
                actorID: devBotID,
                rootID: releaseThreadRootID,
                phase: .working,
                label: "Tagging v0.8.2",
                updatedAt: referenceNow.addingTimeInterval(-15)
            ),
        ]
    }

    static func credentials() -> IMV2SessionCredentials {
        let key = IMV2SigningKey()
        return IMV2SessionCredentials(
            serverURL: serverURL,
            deviceID: "dev_ios_duo_preview",
            deviceLabel: "iPhone Duo",
            memberID: meID,
            companyID: companyID,
            privateKeyRaw: key.rawRepresentation
        )
    }

    static func members() -> [IMV2Member] {
        [
            IMV2Member(id: meID, kind: .human, handle: "alex", displayName: "Alex", status: .active, online: true),
            IMV2Member(id: mayaID, kind: .human, handle: "maya", displayName: "Maya", status: .active, online: true),
            IMV2Member(id: devBotID, kind: .bot, handle: "dev-bot", displayName: "Dev Bot", status: .active, online: true),
            IMV2Member(id: reviewBotID, kind: .bot, handle: "review", displayName: "Review", status: .active, online: true),
            IMV2Member(id: scribeBotID, kind: .bot, handle: "scribe", displayName: "Scribe", status: .active, online: true),
            IMV2Member(id: patchBotID, kind: .bot, handle: "patch", displayName: "Patch", status: .active, online: false),
            IMV2Member(id: opsBotID, kind: .bot, handle: "ops", displayName: "Ops", status: .active, online: false),
            IMV2Member(id: atlasBotID, kind: .bot, handle: "atlas", displayName: "Atlas", status: .active, online: false),
        ]
    }

    static func conversations() -> [IMV2Conversation] {
        let now = referenceNow
        let allIDs = [meID, mayaID, devBotID, reviewBotID, scribeBotID, patchBotID]
        return [
            // Channels
            IMV2Conversation(
                id: releaseChannelID,
                companyID: companyID,
                kind: .channel,
                name: "release",
                topic: "Release readiness, staging verification, and changelog sign-off",
                discoverable: true,
                memberIDs: allIDs,
                lastMessageAt: now.addingTimeInterval(-60),
                unreadCount: 1,
                lastReadSeq: 7,
                createdAt: now.addingTimeInterval(-86_400 * 30),
                updatedAt: now.addingTimeInterval(-60)
            ),
            IMV2Conversation(
                id: buildChannelID,
                companyID: companyID,
                kind: .channel,
                name: "build",
                topic: "CI pipelines, build timing, and artifact cache health",
                discoverable: true,
                memberIDs: [meID, devBotID, opsBotID, patchBotID],
                lastMessageAt: now.addingTimeInterval(-22 * 60),
                unreadCount: 1,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 25),
                updatedAt: now.addingTimeInterval(-22 * 60)
            ),
            IMV2Conversation(
                id: designReviewChannelID,
                companyID: companyID,
                kind: .channel,
                name: "design-review",
                topic: "Adaptive layouts, typography, and component craft",
                discoverable: true,
                memberIDs: [meID, mayaID, reviewBotID, scribeBotID],
                lastMessageAt: now.addingTimeInterval(-3600 * 14),
                unreadCount: 0,
                lastReadSeq: 2,
                createdAt: now.addingTimeInterval(-86_400 * 20),
                updatedAt: now.addingTimeInterval(-3600 * 14)
            ),
            IMV2Conversation(
                id: generalChannelID,
                companyID: companyID,
                kind: .channel,
                name: "general",
                topic: "Workspace updates and quick team check-ins",
                discoverable: true,
                memberIDs: allIDs,
                lastMessageAt: now.addingTimeInterval(-47 * 60),
                unreadCount: 0,
                lastReadSeq: 2,
                createdAt: now.addingTimeInterval(-86_400 * 40),
                updatedAt: now.addingTimeInterval(-47 * 60)
            ),
            IMV2Conversation(
                id: ideasChannelID,
                companyID: companyID,
                kind: .channel,
                name: "ideas",
                topic: "Rough sketches and future experiments",
                discoverable: true,
                memberIDs: [meID, devBotID, scribeBotID],
                lastMessageAt: nil,
                unreadCount: 0,
                lastReadSeq: 0,
                createdAt: now.addingTimeInterval(-3600 * 2),
                updatedAt: now.addingTimeInterval(-3600 * 2)
            ),

            // Direct Messages
            IMV2Conversation(
                id: dmDevBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(devBotID)",
                memberIDs: [meID, devBotID],
                lastMessageAt: now.addingTimeInterval(-36 * 60),
                unreadCount: 2,
                lastReadSeq: 2,
                createdAt: now.addingTimeInterval(-86_400 * 10),
                updatedAt: now.addingTimeInterval(-36 * 60)
            ),
            IMV2Conversation(
                id: dmReviewBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(reviewBotID)",
                memberIDs: [meID, reviewBotID],
                lastMessageAt: now.addingTimeInterval(-27 * 60),
                unreadCount: 0,
                lastReadSeq: 2,
                createdAt: now.addingTimeInterval(-86_400 * 9),
                updatedAt: now.addingTimeInterval(-27 * 60)
            ),
            IMV2Conversation(
                id: dmScribeBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(scribeBotID)",
                memberIDs: [meID, scribeBotID],
                lastMessageAt: now.addingTimeInterval(-62 * 60),
                unreadCount: 0,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 8),
                updatedAt: now.addingTimeInterval(-62 * 60)
            ),
            IMV2Conversation(
                id: dmMayaID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(mayaID)",
                memberIDs: [meID, mayaID],
                lastMessageAt: now.addingTimeInterval(-3600 * 5),
                unreadCount: 0,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 12),
                updatedAt: now.addingTimeInterval(-3600 * 5)
            ),
            IMV2Conversation(
                id: dmPatchBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(patchBotID)",
                memberIDs: [meID, patchBotID],
                lastMessageAt: now.addingTimeInterval(-86_400),
                unreadCount: 0,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 7),
                updatedAt: now.addingTimeInterval(-86_400)
            ),
            IMV2Conversation(
                id: dmOpsBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(opsBotID)",
                memberIDs: [meID, opsBotID],
                lastMessageAt: now.addingTimeInterval(-86_400 * 3),
                unreadCount: 0,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 6),
                updatedAt: now.addingTimeInterval(-86_400 * 3)
            ),
            IMV2Conversation(
                id: dmAtlasBotID,
                companyID: companyID,
                kind: .dm,
                name: "",
                dmKey: "\(meID):\(atlasBotID)",
                memberIDs: [meID, atlasBotID],
                lastMessageAt: now.addingTimeInterval(-86_400 * 5),
                unreadCount: 0,
                lastReadSeq: 1,
                createdAt: now.addingTimeInterval(-86_400 * 5),
                updatedAt: now.addingTimeInterval(-86_400 * 5)
            ),
        ]
    }

    static func messages() -> [IMV2Message] {
        let now = referenceNow
        let meActor = IMV2Actor(kind: .human, id: meID)
        let devActor = IMV2Actor(kind: .bot, id: devBotID)
        let reviewActor = IMV2Actor(kind: .bot, id: reviewBotID)
        let scribeActor = IMV2Actor(kind: .bot, id: scribeBotID)
        let patchActor = IMV2Actor(kind: .bot, id: patchBotID)
        let opsActor = IMV2Actor(kind: .bot, id: opsBotID)
        let atlasActor = IMV2Actor(kind: .bot, id: atlasBotID)
        let mayaActor = IMV2Actor(kind: .human, id: mayaID)

        return [
            // #release main timeline
            IMV2Message(
                id: "msg_rel_01",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_01",
                seq: 1,
                sender: opsActor,
                body: "Nightly build is green. Artifacts are attached to the run.",
                createdAt: now.addingTimeInterval(-15 * 3600 - 40 * 60)
            ),
            IMV2Message(
                id: "msg_rel_02",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_02",
                seq: 2,
                sender: meActor,
                body: "Thanks. @Review can you check the staging screenshots in the morning?",
                mentions: [reviewActor],
                reactions: [
                    IMV2Reaction(emoji: "👍", memberIDs: [reviewBotID], count: 1),
                ],
                createdAt: now.addingTimeInterval(-15 * 3600 - 32 * 60)
            ),
            IMV2Message(
                id: "msg_rel_03",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_03",
                seq: 3,
                sender: reviewActor,
                body: "Will do, first thing.",
                createdAt: now.addingTimeInterval(-15 * 3600 - 31 * 60)
            ),
            // Deleted message: rendered as a tombstone.
            IMV2Message(
                id: "msg_rel_03b",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_03b",
                seq: 4,
                sender: opsActor,
                body: "",
                createdAt: now.addingTimeInterval(-15 * 3600 - 20 * 60),
                deletedAt: now.addingTimeInterval(-15 * 3600 - 19 * 60)
            ),
            IMV2Message(
                id: releaseThreadRootID,
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_04",
                seq: 5,
                sender: reviewActor,
                body: "Staging run finished. Screenshots from the new build:",
                attachments: [
                    IMV2Attachment(id: "att_rel_img1", name: "staging-home.png", contentType: "image/png", size: 248_900),
                    IMV2Attachment(id: "att_rel_img2", name: "staging-thread.png", contentType: "image/png", size: 231_400),
                    IMV2Attachment(id: "att_rel_img3", name: "staging-dark.png", contentType: "image/png", size: 219_300),
                    IMV2Attachment(id: "att_rel_img4", name: "staging-landscape.png", contentType: "image/png", size: 301_800),
                ],
                reactions: [
                    IMV2Reaction(emoji: "👀", memberIDs: [devBotID, mayaID], count: 2),
                    IMV2Reaction(emoji: "✅", memberIDs: [meID], count: 1),
                ],
                createdAt: now.addingTimeInterval(-30 * 60),
                replyCount: 3,
                lastReplyAt: now.addingTimeInterval(-2 * 60)
            ),
            IMV2Message(
                id: "msg_rel_05",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_05",
                seq: 6,
                sender: devActor,
                body: "Release notes draft is ready for review.",
                attachments: [
                    IMV2Attachment(id: "att_rel_notes", name: "release-notes-0.8.2.md", contentType: "text/markdown", size: 4_096),
                ],
                createdAt: now.addingTimeInterval(-22 * 60),
                editedAt: now.addingTimeInterval(-21 * 60 - 30)
            ),
            // Grouped follow-up from the same sender within five minutes.
            IMV2Message(
                id: "msg_rel_05b",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_05b",
                seq: 7,
                sender: devActor,
                body: "Smoke tests pass on all three targets. Tag `v0.8.2` when you're happy.",
                createdAt: now.addingTimeInterval(-21 * 60)
            ),

            // #release thread replies on releaseThreadRootID
            IMV2Message(
                id: "msg_rel_th_01",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_th_01",
                seq: 8,
                sender: devActor,
                body: "Two screenshots still showed the old empty state. Fixed in `a1f3c9e`.",
                rootID: releaseThreadRootID,
                createdAt: now.addingTimeInterval(-12 * 60)
            ),
            IMV2Message(
                id: "msg_rel_th_02",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_th_02",
                seq: 9,
                sender: patchActor,
                body: "Re-ran the visual diff: 0 changes left ✅",
                rootID: releaseThreadRootID,
                createdAt: now.addingTimeInterval(-4 * 60)
            ),
            // Thread reply also sent to the channel (shows in both places).
            IMV2Message(
                id: "msg_rel_th_03",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_th_03",
                seq: 10,
                sender: meActor,
                body: "Great. @Dev Bot tag it after the smoke test.",
                rootID: releaseThreadRootID,
                alsoSend: true,
                mentions: [devActor],
                createdAt: now.addingTimeInterval(-2 * 60)
            ),

            IMV2Message(
                id: "msg_rel_06",
                conversationID: releaseChannelID,
                clientMsgID: "c_rel_06",
                seq: 11,
                sender: scribeActor,
                body: "@Alex can you approve the changelog wording? It ships at **11:00**.",
                mentions: [meActor],
                createdAt: now.addingTimeInterval(-60)
            ),

            // #build messages (1 unread mention)
            IMV2Message(
                id: "msg_bld_01",
                conversationID: buildChannelID,
                clientMsgID: "c_bld_01",
                seq: 1,
                sender: opsActor,
                body: "Cache hit ratio dropped after the toolchain bump.",
                createdAt: now.addingTimeInterval(-95 * 60)
            ),
            IMV2Message(
                id: "msg_bld_02",
                conversationID: buildChannelID,
                clientMsgID: "c_bld_02",
                seq: 2,
                sender: devActor,
                body: "@Alex CI is 40% slower since Tuesday. I traced it to the dependency cache key.",
                mentions: [meActor],
                createdAt: now.addingTimeInterval(-22 * 60),
                replyCount: 2,
                lastReplyAt: now.addingTimeInterval(-6 * 60)
            ),
            // #build thread on msg_bld_02: Alex replied; Dev Bot's answer was also sent to the channel.
            IMV2Message(
                id: "msg_bld_th_01",
                conversationID: buildChannelID,
                clientMsgID: "c_bld_th_01",
                seq: 3,
                sender: meActor,
                body: "Can you key the cache on the lockfile hash instead?",
                rootID: buildThreadRootID,
                createdAt: now.addingTimeInterval(-10 * 60)
            ),
            IMV2Message(
                id: "msg_bld_th_02",
                conversationID: buildChannelID,
                clientMsgID: "c_bld_th_02",
                seq: 4,
                sender: devActor,
                body: "Done. The cache hit ratio is back to 94% on the last three runs.",
                rootID: buildThreadRootID,
                alsoSend: true,
                createdAt: now.addingTimeInterval(-6 * 60)
            ),

            // #design-review messages
            IMV2Message(
                id: "msg_des_01",
                conversationID: designReviewChannelID,
                clientMsgID: "c_des_01",
                seq: 1,
                sender: mayaActor,
                body: "Updated the Duo spacing tokens: 16pt side margins, 36pt message avatars, and 44pt sidebar rows.",
                createdAt: now.addingTimeInterval(-16 * 3600)
            ),
            IMV2Message(
                id: "msg_des_02",
                conversationID: designReviewChannelID,
                clientMsgID: "c_des_02",
                seq: 2,
                sender: scribeActor,
                body: "@Alex notes from Thursday are in the doc. Two open questions for you at the end.",
                mentions: [meActor],
                createdAt: now.addingTimeInterval(-14 * 3600)
            ),

            // #general messages
            IMV2Message(
                id: "msg_gen_01",
                conversationID: generalChannelID,
                clientMsgID: "c_gen_01",
                seq: 1,
                sender: meActor,
                body: "Thanks all for the quick turnaround on the M1 checks!",
                reactions: [
                    IMV2Reaction(emoji: "✅", memberIDs: [reviewBotID, mayaID], count: 2),
                ],
                createdAt: now.addingTimeInterval(-50 * 60),
                replyCount: 1,
                lastReplyAt: now.addingTimeInterval(-45 * 60)
            ),
            IMV2Message(
                id: "msg_gen_02",
                conversationID: generalChannelID,
                clientMsgID: "c_gen_02",
                seq: 2,
                sender: mayaActor,
                body: "Anytime! Let us know when the draft PR is ready for review.",
                createdAt: now.addingTimeInterval(-47 * 60)
            ),
            // #general thread started by Alex.
            IMV2Message(
                id: "msg_gen_th_01",
                conversationID: generalChannelID,
                clientMsgID: "c_gen_th_01",
                seq: 3,
                sender: reviewActor,
                body: "M1 checklist is archived in the release doc.",
                rootID: generalThreadRootID,
                createdAt: now.addingTimeInterval(-45 * 60)
            ),

            // DM with Dev Bot (2 unread)
            IMV2Message(
                id: "msg_dm_dev_01",
                conversationID: dmDevBotID,
                clientMsgID: "c_dm_dev_01",
                seq: 1,
                sender: meActor,
                body: "Why is CI slower since Tuesday?",
                createdAt: now.addingTimeInterval(-40 * 60)
            ),
            IMV2Message(
                id: "msg_dm_dev_02",
                conversationID: dmDevBotID,
                clientMsgID: "c_dm_dev_02",
                seq: 2,
                sender: devActor,
                body: """
                Two causes:

                1. **Cache misses** on `node_modules` after the lockfile bump
                2. The e2e suite now runs serially

                ```yaml
                # restore the dependency cache
                - uses: actions/cache@v4
                  with:
                    path: node_modules
                    key: deps-${{ hashFiles('pnpm-lock.yaml') }}
                ```

                Want me to open a PR with the cache fix?
                """,
                createdAt: now.addingTimeInterval(-39 * 60)
            ),
            IMV2Message(
                id: "msg_dm_dev_03",
                conversationID: dmDevBotID,
                clientMsgID: "c_dm_dev_03",
                seq: 3,
                sender: meActor,
                body: "Yes please!",
                createdAt: now.addingTimeInterval(-37 * 60)
            ),
            IMV2Message(
                id: "msg_dm_dev_04",
                conversationID: dmDevBotID,
                clientMsgID: "c_dm_dev_04",
                seq: 4,
                sender: devActor,
                body: "Done: [PR #212 · ci: restore dependency cache](https://git.harborlabs.example/app/pull/212)",
                reactions: [
                    IMV2Reaction(emoji: "🚀", memberIDs: [meID], count: 1),
                ],
                createdAt: now.addingTimeInterval(-36 * 60)
            ),
            IMV2Message(
                id: "msg_dm_dev_05",
                conversationID: dmDevBotID,
                clientMsgID: "c_dm_dev_05",
                seq: 5,
                sender: devActor,
                body: "Build time dropped back from 6m 40s to 3m 55s on the test branch.",
                createdAt: now.addingTimeInterval(-35 * 60)
            ),

            // DM with Review
            IMV2Message(
                id: "msg_dm_rev_01",
                conversationID: dmReviewBotID,
                clientMsgID: "c_dm_rev_01",
                seq: 1,
                sender: reviewActor,
                body: "Uploaded the light and dark comparison snapshots.",
                createdAt: now.addingTimeInterval(-29 * 60)
            ),
            IMV2Message(
                id: "msg_dm_rev_02",
                conversationID: dmReviewBotID,
                clientMsgID: "c_dm_rev_02",
                seq: 2,
                sender: meActor,
                body: "Screenshots look good to me.",
                createdAt: now.addingTimeInterval(-27 * 60)
            ),

            // DM with Scribe
            IMV2Message(
                id: "msg_dm_scr_01",
                conversationID: dmScribeBotID,
                clientMsgID: "c_dm_scr_01",
                seq: 1,
                sender: scribeActor,
                body: "Changelog draft v2 is in the doc.",
                createdAt: now.addingTimeInterval(-62 * 60)
            ),

            // DM with Maya
            IMV2Message(
                id: "msg_dm_maya_01",
                conversationID: dmMayaID,
                clientMsgID: "c_dm_maya_01",
                seq: 1,
                sender: mayaActor,
                body: "Fold/unfold transitions feel super smooth on Duo.",
                createdAt: now.addingTimeInterval(-3600 * 5)
            ),

            // DM with Patch
            IMV2Message(
                id: "msg_dm_pat_01",
                conversationID: dmPatchBotID,
                clientMsgID: "c_dm_pat_01",
                seq: 1,
                sender: patchActor,
                body: "Queue is empty 🎉",
                createdAt: now.addingTimeInterval(-86_400)
            ),

            // DM with Ops
            IMV2Message(
                id: "msg_dm_ops_01",
                conversationID: dmOpsBotID,
                clientMsgID: "c_dm_ops_01",
                seq: 1,
                sender: opsActor,
                body: "Disk usage is back under 70%.",
                createdAt: now.addingTimeInterval(-86_400 * 3)
            ),

            // DM with Atlas
            IMV2Message(
                id: "msg_dm_atl_01",
                conversationID: dmAtlasBotID,
                clientMsgID: "c_dm_atl_01",
                seq: 1,
                sender: atlasActor,
                body: "Weekly summary is ready.",
                createdAt: now.addingTimeInterval(-86_400 * 5)
            ),
        ]
    }

    static func readCursors() -> [IMV2ReadCursor] {
        [
            IMV2ReadCursor(conversationID: releaseChannelID, memberID: meID, seq: 7),
            IMV2ReadCursor(conversationID: buildChannelID, memberID: meID, seq: 1),
            IMV2ReadCursor(conversationID: designReviewChannelID, memberID: meID, seq: 2),
            IMV2ReadCursor(conversationID: generalChannelID, memberID: meID, seq: 2),
            IMV2ReadCursor(conversationID: dmDevBotID, memberID: meID, seq: 2),
            IMV2ReadCursor(conversationID: dmReviewBotID, memberID: meID, seq: 2),
            IMV2ReadCursor(conversationID: dmScribeBotID, memberID: meID, seq: 1),
            IMV2ReadCursor(conversationID: dmMayaID, memberID: meID, seq: 1),
            IMV2ReadCursor(conversationID: dmPatchBotID, memberID: meID, seq: 1),
            IMV2ReadCursor(conversationID: dmOpsBotID, memberID: meID, seq: 1),
            IMV2ReadCursor(conversationID: dmAtlasBotID, memberID: meID, seq: 1),
        ]
    }

    static func threadReadCursors() -> [IMV2ThreadReadCursor] {
        [
            IMV2ThreadReadCursor(conversationID: releaseChannelID, memberID: meID, rootID: releaseThreadRootID, seq: 8),
            IMV2ThreadReadCursor(conversationID: buildChannelID, memberID: meID, rootID: buildThreadRootID, seq: 3),
            IMV2ThreadReadCursor(conversationID: generalChannelID, memberID: meID, rootID: generalThreadRootID, seq: 3),
        ]
    }

    /// Threads Alex follows (served by the preview `/v2/threads/follows`).
    static func threadFollows() -> [IMV2ThreadFollow] {
        [
            IMV2ThreadFollow(
                conversationID: releaseChannelID,
                rootID: releaseThreadRootID,
                memberID: meID,
                updatedAt: referenceNow.addingTimeInterval(-25 * 60)
            ),
        ]
    }

    static func savedItems() -> [IMV2SavedItem] {
        let now = referenceNow
        return [
            IMV2SavedItem(
                conversationID: releaseChannelID,
                messageID: "msg_rel_06",
                memberID: meID,
                done: false,
                createdAt: now.addingTimeInterval(-50)
            ),
            IMV2SavedItem(
                conversationID: dmDevBotID,
                messageID: "msg_dm_dev_04",
                memberID: meID,
                done: false,
                createdAt: now.addingTimeInterval(-1800)
            ),
            IMV2SavedItem(
                conversationID: designReviewChannelID,
                messageID: "msg_des_02",
                memberID: meID,
                done: false,
                createdAt: now.addingTimeInterval(-3600 * 12)
            ),
        ]
    }

    /// Creates a preview `IMV2Store` backed by an isolated temp SQLite cache
    /// and an offline `IMV2PreviewTransport`, ready immediately with no network.
    @MainActor
    static func makeStore(authenticated: Bool = true, screen: IMV2PreviewScreen? = nil) async -> IMV2Store {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gian-imv2-preview-\(UUID().uuidString)", isDirectory: true)
        let cache = try? IMV2SQLiteCache(databaseURL: tempDir.appendingPathComponent("preview.sqlite3"))

        let creds = credentials()
        let credStore = InMemoryIMV2CredentialStore(initial: authenticated ? creds : nil)
        let transport = IMV2PreviewTransport(credentials: creds)

        if authenticated, let cache {
            try? await cache.upsertMembers(members())
            try? await cache.upsertConversations(conversations())
            try? await cache.upsertMessages(messages())
            for cursor in readCursors() {
                try? await cache.upsertReadCursor(cursor)
            }
            for cursor in threadReadCursors() {
                try? await cache.upsertThreadReadCursor(cursor)
            }
            try? await cache.replaceSavedItems(savedItems())
            try? await cache.saveDraft(
                conversationID: releaseChannelID,
                rootID: releaseThreadRootID,
                body: "Thanks both, merging after lunch",
                updatedAt: referenceNow.addingTimeInterval(-30)
            )
            if screen == .mention {
                // A half-typed "@" so the mention picker is open on launch.
                try? await cache.saveDraft(
                    conversationID: generalChannelID,
                    rootID: nil,
                    body: mentionDraft,
                    updatedAt: referenceNow.addingTimeInterval(-5)
                )
            }
            try? await cache.setLastEventSeq(42)
            try? await cache.setMetadata(key: IMV2Store.workspaceNameKey, value: workspaceName)
        }

        let store = IMV2Store(
            credentialStore: credStore,
            cache: cache,
            transport: transport,
            now: { referenceNow }
        )
        await store.bootstrapFromCache()
        return store
    }
}

/// Offline in-memory HTTP transport so enrollment, sending messages, reactions,
/// DMs, channel creation, and search all work interactively in Simulator previews.
final class IMV2PreviewTransport: IMV2HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let credentials: IMV2SessionCredentials
    private var nextSeq: Int64 = 100
    private var members: [IMV2Member]
    private var conversations: [IMV2Conversation]
    private var messages: [IMV2Message]
    private var savedItems: [IMV2SavedItem]
    private var follows: [IMV2ThreadFollow]

    init(credentials: IMV2SessionCredentials) {
        self.credentials = credentials
        self.members = IMV2PreviewFixtures.members()
        self.conversations = IMV2PreviewFixtures.conversations()
        self.messages = IMV2PreviewFixtures.messages()
        self.savedItems = IMV2PreviewFixtures.savedItems()
        self.follows = IMV2PreviewFixtures.threadFollows()
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else {
            throw IMV2APIError.invalidURL("Missing request URL.")
        }
        let path = url.path
        let method = (request.httpMethod ?? "GET").uppercased()
        let encoder = IMV2JSON.makeEncoder()
        let decoder = IMV2JSON.makeDecoder()

        func jsonResponse<T: Encodable>(_ value: T, status: Int = 200) throws -> (Data, HTTPURLResponse) {
            let body = try encoder.encode(value)
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (body, response)
        }

        func emptyOK() -> (Data, HTTPURLResponse) {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data("{}".utf8), response)
        }

        return try lock.withLock {
            switch (method, path) {
            case ("POST", "/v1/enroll"):
                let me = members.first(where: { $0.id == IMV2PreviewFixtures.meID }) ?? members[0]
                let device = IMV2Device(
                    id: credentials.deviceID,
                    memberID: me.id,
                    deviceLabel: credentials.deviceLabel,
                    platform: .ios,
                    publicKey: IMV2SigningKey().publicKeyBase64URL,
                    status: .active
                )
                return try jsonResponse(IMV2EnrollmentResult(
                    deviceID: device.id,
                    memberID: me.id,
                    member: me,
                    device: device
                ))

            case ("GET", "/v1/me"):
                let me = members.first(where: { $0.id == IMV2PreviewFixtures.meID }) ?? members[0]
                let device = IMV2Device(
                    id: credentials.deviceID,
                    memberID: me.id,
                    deviceLabel: credentials.deviceLabel,
                    platform: .ios,
                    publicKey: IMV2SigningKey().publicKeyBase64URL,
                    status: .active
                )
                return try jsonResponse(IMV2MeResponse(
                    companyID: IMV2PreviewFixtures.companyID,
                    member: me,
                    device: device,
                    hostedBots: [],
                    latestSeq: nextSeq,
                    workspaceName: IMV2PreviewFixtures.workspaceName
                ))

            case ("GET", "/v1/members"):
                struct Wrapper: Encodable { let members: [IMV2Member] }
                return try jsonResponse(Wrapper(members: members))

            case ("GET", "/v2/conversations"):
                return try jsonResponse(conversations)

            case ("GET", "/v2/messages"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                let rootID = items.first(where: { $0.name == "root_id" })?.value ?? ""
                // Like the server: a root_id page holds the root plus its replies.
                let filtered = messages.filter { msg in
                    guard msg.conversationID == convID else { return false }
                    if rootID.isEmpty {
                        return msg.isVisibleInMainTimeline
                    }
                    return msg.id == rootID || msg.rootID == rootID
                }
                return try jsonResponse(filtered)

            case ("GET", "/v2/message"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                let messageID = items.first(where: { $0.name == "message_id" })?.value ?? ""
                guard let found = messages.first(where: { $0.conversationID == convID && $0.id == messageID }) else {
                    let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"error":"not_found"}"#.utf8), response)
                }
                return try jsonResponse(found)

            case ("GET", "/v2/members"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                let ids = conversations.first(where: { $0.id == convID })?.memberIDs ?? []
                let list = ids.compactMap { id -> IMV2ConversationMember? in
                    guard let member = members.first(where: { $0.id == id }) else { return nil }
                    return IMV2ConversationMember(actor: IMV2Actor(kind: member.kind == .bot ? .bot : .human, id: id))
                }
                return try jsonResponse(list)

            case ("GET", "/v2/later"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                return try jsonResponse(savedItems.filter { $0.conversationID == convID })

            case ("POST", "/v2/later/done"):
                struct DonePayload: Decodable { let conversation_id: String; let message_id: String; let done: Bool }
                let payload = try decoder.decode(DonePayload.self, from: request.httpBody ?? Data())
                if let idx = savedItems.firstIndex(where: { $0.conversationID == payload.conversation_id && $0.messageID == payload.message_id }) {
                    savedItems[idx].done = payload.done
                }
                return emptyOK()

            case ("POST", "/v2/later/set"):
                struct SetPayload: Decodable { let conversation_id: String; let message_id: String; let saved: Bool }
                let payload = try decoder.decode(SetPayload.self, from: request.httpBody ?? Data())
                savedItems.removeAll { $0.conversationID == payload.conversation_id && $0.messageID == payload.message_id }
                if payload.saved {
                    savedItems.insert(IMV2SavedItem(
                        conversationID: payload.conversation_id,
                        messageID: payload.message_id,
                        memberID: IMV2PreviewFixtures.meID,
                        createdAt: Date()
                    ), at: 0)
                }
                return emptyOK()

            case ("GET", "/v2/threads/follows"):
                struct FollowList: Encodable { let follows: [IMV2ThreadFollow] }
                return try jsonResponse(FollowList(follows: follows.filter(\.following)))

            case ("POST", "/v2/threads/follow"):
                struct FollowPayload: Decodable { let conversation_id: String; let root_id: String; let following: Bool }
                let payload = try decoder.decode(FollowPayload.self, from: request.httpBody ?? Data())
                follows.removeAll { $0.rootID == payload.root_id }
                follows.append(IMV2ThreadFollow(
                    conversationID: payload.conversation_id,
                    rootID: payload.root_id,
                    memberID: IMV2PreviewFixtures.meID,
                    following: payload.following,
                    updatedAt: Date()
                ))
                return emptyOK()

            case ("GET", "/v2/events/latest"):
                struct Latest: Encodable { let seq: Int64 }
                return try jsonResponse(Latest(seq: 42))

            case ("POST", "/v2/attachments/upload"):
                nextSeq += 1
                let body = request.httpBody ?? Data()
                let header = String(decoding: body.prefix(512), as: UTF8.self)
                let filename = header.range(of: #"filename="([^"]*)""#, options: .regularExpression)
                    .map { String(header[$0].dropFirst(10).dropLast()) } ?? "upload.bin"
                let contentType = header.range(of: #"Content-Type: [^\r\n]+"#, options: .regularExpression)
                    .map { String(header[$0].dropFirst(14)) } ?? "application/octet-stream"
                return try jsonResponse(IMV2Attachment(
                    id: "att_preview_\(nextSeq)",
                    name: filename,
                    contentType: contentType,
                    size: Int64(body.count)
                ))

            case ("POST", "/v2/messages/send"):
                struct SendPayload: Decodable {
                    let client_msg_id: String
                    let conversation_id: String
                    let body: String
                    let root_id: String?
                    let also_send: Bool?
                    let mentions: [IMV2Actor]?
                }
                let payload = try decoder.decode(SendPayload.self, from: request.httpBody ?? Data())
                nextSeq += 1
                let created = IMV2Message(
                    id: "msg_preview_\(nextSeq)",
                    conversationID: payload.conversation_id,
                    clientMsgID: payload.client_msg_id,
                    seq: nextSeq,
                    sender: IMV2Actor(kind: .human, id: IMV2PreviewFixtures.meID),
                    body: payload.body,
                    rootID: payload.root_id,
                    alsoSend: payload.also_send ?? false,
                    mentions: payload.mentions ?? [],
                    createdAt: Date()
                )
                messages.append(created)
                return try jsonResponse(created)

            case ("POST", "/v2/conversations/dm"):
                struct DMPayload: Decodable { let peer_member_id: String }
                let payload = try decoder.decode(DMPayload.self, from: request.httpBody ?? Data())
                if let existing = conversations.first(where: { $0.kind == .dm && $0.memberIDs.contains(payload.peer_member_id) }) {
                    return try jsonResponse(existing)
                }
                let created = IMV2Conversation(
                    id: "conv_dm_\(payload.peer_member_id)",
                    companyID: IMV2PreviewFixtures.companyID,
                    kind: .dm,
                    dmKey: "\(IMV2PreviewFixtures.meID):\(payload.peer_member_id)",
                    memberIDs: [IMV2PreviewFixtures.meID, payload.peer_member_id],
                    lastMessageAt: Date(),
                    createdAt: Date(),
                    updatedAt: Date()
                )
                conversations.append(created)
                return try jsonResponse(created)

            case ("POST", "/v2/conversations/create"):
                struct CreatePayload: Decodable {
                    let name: String
                    let topic: String?
                    let discoverable: Bool?
                }
                let payload = try decoder.decode(CreatePayload.self, from: request.httpBody ?? Data())
                let slug = payload.name.lowercased().replacingOccurrences(of: " ", with: "-")
                let created = IMV2Conversation(
                    id: "conv_ch_\(UUID().uuidString.prefix(8))",
                    companyID: IMV2PreviewFixtures.companyID,
                    kind: .channel,
                    name: slug,
                    topic: payload.topic ?? "",
                    discoverable: payload.discoverable ?? true,
                    memberIDs: [IMV2PreviewFixtures.meID],
                    createdAt: Date(),
                    updatedAt: Date()
                )
                conversations.append(created)
                return try jsonResponse(created)

            case ("GET", "/v2/search"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let q = (items.first(where: { $0.name == "q" })?.value ?? "").lowercased()
                let hits = q.isEmpty ? [] : messages.filter { $0.body.lowercased().contains(q) }
                return try jsonResponse(hits)

            case ("GET", "/v2/read"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                let cursor = IMV2PreviewFixtures.readCursors().first(where: { $0.conversationID == convID })
                    ?? IMV2ReadCursor(conversationID: convID, memberID: IMV2PreviewFixtures.meID, seq: 0)
                return try jsonResponse(cursor)

            case ("GET", "/v2/threads/read"):
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let convID = items.first(where: { $0.name == "conversation_id" })?.value ?? ""
                let rootID = items.first(where: { $0.name == "root_id" })?.value ?? ""
                let cursor = IMV2PreviewFixtures.threadReadCursors().first(where: { $0.rootID == rootID })
                    ?? IMV2ThreadReadCursor(conversationID: convID, memberID: IMV2PreviewFixtures.meID, rootID: rootID, seq: 0)
                return try jsonResponse(cursor)

            case ("GET", _) where path.hasPrefix("/v2/conversations/") && path.hasSuffix("/working"):
                struct WorkingList: Encodable { let items: [IMV2WorkingIndicator] }
                let convID = path
                    .replacingOccurrences(of: "/v2/conversations/", with: "")
                    .replacingOccurrences(of: "/working", with: "")
                    .removingPercentEncoding ?? ""
                return try jsonResponse(WorkingList(items: IMV2PreviewFixtures.workingIndicators().filter { $0.conversationID == convID }))

            default:
                return emptyOK()
            }
        }
    }
}

// MARK: - Offline Attachment Art

/// Draws fictional "app screenshot" images for preview attachments, and a
/// short Markdown file for file chips, so the image grid, lightbox and share
/// sheet all work offline.
struct IMV2PreviewAttachmentLoader: IMV2AttachmentLoading {
    func data(for attachment: IMV2Attachment, conversationID: String) async throws -> Data {
        if IMV2AttachmentKind.isImage(attachment) {
            return IMV2PreviewArt.png(variant: IMV2PreviewArt.variant(for: attachment.id))
        }
        return Data(IMV2PreviewArt.text(for: attachment).utf8)
    }
}

enum IMV2PreviewArt {
    static func variant(for id: String) -> Int {
        if let last = id.last, let digit = last.wholeNumberValue { return max(0, digit - 1) % 4 }
        return id.utf8.reduce(0) { ($0 &+ Int($1)) % 4 }
    }

    static func text(for attachment: IMV2Attachment) -> String {
        """
        # Release notes 0.8.2

        - Threads open beside the conversation on the inner display.
        - Faster dependency cache restore in CI.
        - Fixed the empty state shown before the first message.

        (Fictional preview file: \(attachment.name))
        """
    }

    static func png(variant: Int) -> Data {
        let size = CGSize(width: 800, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            func fill(_ hex: UInt32, _ rect: CGRect, radius: CGFloat = 0) {
                color(hex).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
            }
            func polyline(_ hex: UInt32, _ points: [CGPoint], width: CGFloat) {
                color(hex).setStroke()
                let path = UIBezierPath()
                path.move(to: points[0])
                points.dropFirst().forEach { path.addLine(to: $0) }
                path.lineWidth = width
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                path.stroke()
            }

            switch variant {
            case 0:
                fill(0xF6F2EC, CGRect(origin: .zero, size: size))
                fill(0x289F9F, CGRect(x: 0, y: 0, width: 800, height: 92))
                fill(0xFFFFFF, CGRect(x: 40, y: 132, width: 330, height: 200), radius: 28)
                fill(0x78726C, CGRect(x: 80, y: 172, width: 150, height: 22), radius: 11)
                fill(0x3BB37A, CGRect(x: 80, y: 222, width: 220, height: 64), radius: 18)
                fill(0xFFFFFF, CGRect(x: 410, y: 132, width: 350, height: 200), radius: 28)
                polyline(0xCC6349, [CGPoint(x: 450, y: 292), CGPoint(x: 530, y: 222), CGPoint(x: 590, y: 252), CGPoint(x: 660, y: 172), CGPoint(x: 730, y: 192)], width: 14)
                fill(0xFFFFFF, CGRect(x: 40, y: 372, width: 720, height: 190), radius: 28)
                fill(0x78726C, CGRect(x: 80, y: 418, width: 460, height: 24), radius: 12)
                fill(0xB0AAA4, CGRect(x: 80, y: 478, width: 600, height: 22), radius: 11)
            case 1:
                fill(0xA99DA8, CGRect(origin: .zero, size: size))
                fill(0xBEB9BC, CGRect(x: 290, y: 40, width: 220, height: 600), radius: 40)
                fill(0x8A6390, CGRect(x: 320, y: 100, width: 160, height: 80), radius: 16)
                fill(0x6E6A6C, CGRect(x: 320, y: 214, width: 160, height: 18), radius: 9)
                fill(0x6E6A6C, CGRect(x: 320, y: 250, width: 120, height: 18), radius: 9)
                fill(0x8B3527, CGRect(x: 320, y: 300, width: 160, height: 46), radius: 23)
            case 2:
                fill(0x15171B, CGRect(origin: .zero, size: size))
                fill(0x621E16, CGRect(x: 0, y: 0, width: 800, height: 120))
                fill(0x242528, CGRect(x: 40, y: 160, width: 720, height: 120), radius: 26)
                fill(0xEE8266, CGRect(x: 76, y: 192, width: 56, height: 56), radius: 14)
                fill(0x97989B, CGRect(x: 156, y: 196, width: 260, height: 20), radius: 10)
                fill(0x5C5E63, CGRect(x: 156, y: 232, width: 420, height: 16), radius: 8)
                fill(0x242528, CGRect(x: 40, y: 310, width: 720, height: 120), radius: 26)
                fill(0x35C177, CGRect(x: 76, y: 342, width: 56, height: 56), radius: 14)
                fill(0x97989B, CGRect(x: 156, y: 346, width: 200, height: 20), radius: 10)
                fill(0x5C5E63, CGRect(x: 156, y: 382, width: 360, height: 16), radius: 8)
                fill(0x2C2D31, CGRect(x: 40, y: 470, width: 720, height: 84), radius: 42)
            default:
                fill(0xFEFDFB, CGRect(origin: .zero, size: size))
                fill(0xF2B8A1, CGRect(x: 0, y: 0, width: 260, height: 600))
                for row in 0..<6 {
                    fill(row == 1 ? 0xB8492E : 0xFFFFFF, CGRect(x: 24, y: 60 + CGFloat(row) * 72, width: 212, height: 48), radius: 14)
                }
                fill(0x627ACE, CGRect(x: 300, y: 60, width: 56, height: 56), radius: 14)
                fill(0x1C1410, CGRect(x: 376, y: 66, width: 200, height: 20), radius: 10)
                fill(0x78726C, CGRect(x: 376, y: 100, width: 360, height: 16), radius: 8)
                fill(0xF7F4F0, CGRect(x: 376, y: 140, width: 380, height: 180), radius: 20)
                polyline(0x3B834E, [CGPoint(x: 400, y: 290), CGPoint(x: 480, y: 240), CGPoint(x: 560, y: 266), CGPoint(x: 640, y: 190), CGPoint(x: 730, y: 210)], width: 12)
                fill(0xFFFFFF, CGRect(x: 300, y: 500, width: 460, height: 64), radius: 32)
                cg.setStrokeColor(color(0x1C1410).withAlphaComponent(0.2).cgColor)
                cg.setLineWidth(2)
                cg.addPath(UIBezierPath(roundedRect: CGRect(x: 300, y: 500, width: 460, height: 64), cornerRadius: 32).cgPath)
                cg.strokePath()
            }
        }
        return image.pngData() ?? Data()
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
