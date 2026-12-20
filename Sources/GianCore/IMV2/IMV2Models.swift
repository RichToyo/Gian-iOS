import Foundation

// MARK: - Date & JSON Coding

public enum IMV2DateCoding {
    private static let withFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let withoutFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Parses RFC 3339 timestamps emitted by Gian-IM (whole seconds, milliseconds, or nanoseconds).
    public static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? withFractional.parse(trimmed) {
            return date
        }
        if let date = try? withoutFractional.parse(trimmed) {
            return date
        }
        // Normalize >3 fractional digits (e.g., Go RFC3339Nano) to millisecond precision.
        if let normalized = normalizeFractionalSeconds(trimmed),
           let date = try? withFractional.parse(normalized) {
            return date
        }
        return nil
    }

    /// Formats a date as UTC RFC 3339 with millisecond precision ("2006-01-02T15:04:05.000Z").
    public static func format(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents(in: utc, from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        let millis = max(0, min(999, (comps.nanosecond ?? 0) / 1_000_000))
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            year, month, day, hour, minute, second, millis
        )
    }

    private static func normalizeFractionalSeconds(_ value: String) -> String? {
        guard let dotIndex = value.firstIndex(of: ".") else { return nil }
        let afterDot = value.index(after: dotIndex)
        var fracEnd = afterDot
        while fracEnd < value.endIndex, value[fracEnd].isASCII, value[fracEnd].isNumber {
            fracEnd = value.index(after: fracEnd)
        }
        guard fracEnd > afterDot else { return nil }
        let frac = String(value[afterDot..<fracEnd])
        let padded: String
        if frac.count >= 3 {
            padded = String(frac.prefix(3))
        } else {
            padded = frac + String(repeating: "0", count: 3 - frac.count)
        }
        return String(value[..<dotIndex]) + "." + padded + String(value[fracEnd...])
    }
}

public enum IMV2JSON {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = IMV2DateCoding.parse(string) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid RFC 3339 timestamp: \(string)"
                )
            }
            return date
        }
        return decoder
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(IMV2DateCoding.format(date))
        }
        return encoder
    }
}

// MARK: - Session Credentials

public struct IMV2SessionCredentials: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var serverURL: URL
    public var deviceID: String
    public var deviceLabel: String
    public var memberID: String
    public var companyID: String
    public var privateKeyRaw: Data

    public init(
        serverURL: URL,
        deviceID: String,
        deviceLabel: String,
        memberID: String,
        companyID: String,
        privateKeyRaw: Data
    ) {
        self.serverURL = serverURL
        self.deviceID = deviceID
        self.deviceLabel = deviceLabel
        self.memberID = memberID
        self.companyID = companyID
        self.privateKeyRaw = privateKeyRaw
    }

    public var description: String {
        "IMV2SessionCredentials(serverURL: \(serverURL.absoluteString), deviceID: \(deviceID), memberID: \(memberID), companyID: \(companyID), privateKeyRaw: <redacted>)"
    }

    public var debugDescription: String { description }
}

// MARK: - Actors & Directory Members

public enum IMV2ActorKind: String, Codable, Sendable, Equatable, Hashable {
    case human
    case bot
    case system
}

public struct IMV2Actor: Codable, Sendable, Equatable, Hashable {
    public var kind: IMV2ActorKind
    public var id: String
    public var hostID: String?

    enum CodingKeys: String, CodingKey {
        case kind
        case id
        case hostID = "host_id"
    }

    public init(kind: IMV2ActorKind, id: String, hostID: String? = nil) {
        self.kind = kind
        self.id = id
        self.hostID = hostID?.isEmpty == true ? nil : hostID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try container.decode(IMV2ActorKind.self, forKey: .kind)
        self.id = try container.decode(String.self, forKey: .id)
        let rawHost = try container.decodeIfPresent(String.self, forKey: .hostID)
        self.hostID = rawHost?.isEmpty == true ? nil : rawHost
    }
}

public enum IMV2MemberKind: String, Codable, Sendable, Equatable, Hashable {
    case human
    case bot
}

public enum IMV2MemberStatus: String, Codable, Sendable, Equatable, Hashable {
    case active
    case offboarded
}

public struct IMV2Member: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var kind: IMV2MemberKind
    public var handle: String
    public var displayName: String
    public var status: IMV2MemberStatus
    public var online: Bool
    public var avatarURL: String?
    public var dmVisibility: String?
    public var ownerMemberID: String?
    public var hostDeviceID: String?
    public var hostLabel: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    public var offboardedAt: Date?

    public var isBot: Bool { kind == .bot }
    public var isActive: Bool { status == .active }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case handle
        case displayName = "display_name"
        case status
        case online
        case avatarURL = "avatar_url"
        case dmVisibility = "dm_visibility"
        case ownerMemberID = "owner_member_id"
        case hostDeviceID = "host_device_id"
        case hostLabel = "host_label"
        case metadata
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case offboardedAt = "offboarded_at"
    }

    private struct MetadataEnvelope: Decodable {
        let dmVisibility: String?

        enum CodingKeys: String, CodingKey {
            case dmVisibility = "dm_visibility"
        }
    }

    public init(
        id: String,
        kind: IMV2MemberKind,
        handle: String,
        displayName: String,
        status: IMV2MemberStatus = .active,
        online: Bool = false,
        avatarURL: String? = nil,
        dmVisibility: String? = nil,
        ownerMemberID: String? = nil,
        hostDeviceID: String? = nil,
        hostLabel: String? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        offboardedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.handle = handle
        self.displayName = displayName
        self.status = status
        self.online = online
        self.avatarURL = avatarURL
        self.dmVisibility = dmVisibility
        self.ownerMemberID = ownerMemberID
        self.hostDeviceID = hostDeviceID
        self.hostLabel = hostLabel
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.offboardedAt = offboardedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.kind = try container.decode(IMV2MemberKind.self, forKey: .kind)
        self.handle = try container.decode(String.self, forKey: .handle)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.status = try container.decodeIfPresent(IMV2MemberStatus.self, forKey: .status) ?? .active
        self.online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? false
        self.avatarURL = try container.decodeIfPresent(String.self, forKey: .avatarURL)
        self.ownerMemberID = try container.decodeIfPresent(String.self, forKey: .ownerMemberID)
        self.hostDeviceID = try container.decodeIfPresent(String.self, forKey: .hostDeviceID)
        self.hostLabel = try container.decodeIfPresent(String.self, forKey: .hostLabel)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.offboardedAt = try container.decodeIfPresent(Date.self, forKey: .offboardedAt)

        if let explicitVisibility = try container.decodeIfPresent(String.self, forKey: .dmVisibility) {
            self.dmVisibility = explicitVisibility
        } else if let meta = try? container.decodeIfPresent(MetadataEnvelope.self, forKey: .metadata) {
            self.dmVisibility = meta.dmVisibility
        } else {
            self.dmVisibility = nil
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(handle, forKey: .handle)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(status, forKey: .status)
        try container.encode(online, forKey: .online)
        try container.encodeIfPresent(avatarURL, forKey: .avatarURL)
        try container.encodeIfPresent(dmVisibility, forKey: .dmVisibility)
        try container.encodeIfPresent(ownerMemberID, forKey: .ownerMemberID)
        try container.encodeIfPresent(hostDeviceID, forKey: .hostDeviceID)
        try container.encodeIfPresent(hostLabel, forKey: .hostLabel)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(offboardedAt, forKey: .offboardedAt)
    }
}

public enum IMV2ConversationRole: String, Codable, Sendable, Equatable, Hashable {
    case owner
    case admin
    case member
}

/// Conversation membership entry matching Gian-IM V2 `contract.Member`.
public struct IMV2ConversationMember: Identifiable, Codable, Sendable, Equatable {
    public var actor: IMV2Actor
    public var role: IMV2ConversationRole
    public var hostID: String?
    public var online: Bool

    public var id: String { actor.id }

    enum CodingKeys: String, CodingKey {
        case actor
        case role
        case hostID = "host_id"
        case online
    }

    public init(actor: IMV2Actor, role: IMV2ConversationRole = .member, hostID: String? = nil, online: Bool = false) {
        self.actor = actor
        self.role = role
        self.hostID = hostID?.isEmpty == true ? nil : hostID
        self.online = online
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.actor = try container.decode(IMV2Actor.self, forKey: .actor)
        self.role = try container.decodeIfPresent(IMV2ConversationRole.self, forKey: .role) ?? .member
        let rawHost = try container.decodeIfPresent(String.self, forKey: .hostID)
        self.hostID = rawHost?.isEmpty == true ? nil : rawHost
        self.online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? false
    }
}

// MARK: - Devices & Identity

public enum IMV2DevicePlatform: String, Codable, Sendable, Equatable {
    case macos
    case linux
    case windows
    case ios
    case unknown
}

public enum IMV2DeviceStatus: String, Codable, Sendable, Equatable {
    case active
    case revoked
}

public struct IMV2Device: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var memberID: String
    public var deviceLabel: String
    public var platform: IMV2DevicePlatform
    public var publicKey: String
    public var status: IMV2DeviceStatus
    public var lastSeenAt: Date?
    public var createdAt: Date?
    public var revokedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case memberID = "member_id"
        case deviceLabel = "device_label"
        case platform
        case publicKey = "public_key"
        case status
        case lastSeenAt = "last_seen_at"
        case createdAt = "created_at"
        case revokedAt = "revoked_at"
    }

    public init(
        id: String,
        memberID: String,
        deviceLabel: String,
        platform: IMV2DevicePlatform = .ios,
        publicKey: String,
        status: IMV2DeviceStatus = .active,
        lastSeenAt: Date? = nil,
        createdAt: Date? = nil,
        revokedAt: Date? = nil
    ) {
        self.id = id
        self.memberID = memberID
        self.deviceLabel = deviceLabel
        self.platform = platform
        self.publicKey = publicKey
        self.status = status
        self.lastSeenAt = lastSeenAt
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }
}

public struct IMV2MeResponse: Codable, Sendable, Equatable {
    public var companyID: String
    public var member: IMV2Member
    public var device: IMV2Device
    public var hostedBots: [IMV2Member]
    public var latestSeq: Int64
    /// The workspace (company) display name shown on Home, when the server sends one.
    public var workspaceName: String?

    enum CodingKeys: String, CodingKey {
        case companyID = "company_id"
        case member
        case device
        case hostedBots = "hosted_bots"
        case latestSeq = "latest_seq"
        case workspaceName = "company_name"
    }

    /// Other spellings of the workspace name seen across server versions.
    private enum NameKeys: String, CodingKey {
        case companyDisplayName = "company_display_name"
        case workspaceName = "workspace_name"
        case company
        case workspace
    }

    private struct NamedEntity: Decodable {
        let displayName: String?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
            case name
        }

        var resolved: String? {
            [displayName, name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
    }

    public init(
        companyID: String,
        member: IMV2Member,
        device: IMV2Device,
        hostedBots: [IMV2Member] = [],
        latestSeq: Int64 = 0,
        workspaceName: String? = nil
    ) {
        self.companyID = companyID
        self.member = member
        self.device = device
        self.hostedBots = hostedBots
        self.latestSeq = latestSeq
        self.workspaceName = workspaceName
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.companyID = try container.decodeIfPresent(String.self, forKey: .companyID) ?? ""
        self.member = try container.decode(IMV2Member.self, forKey: .member)
        self.device = try container.decode(IMV2Device.self, forKey: .device)
        self.hostedBots = try container.decodeIfPresent([IMV2Member].self, forKey: .hostedBots) ?? []
        self.latestSeq = try container.decodeIfPresent(Int64.self, forKey: .latestSeq) ?? 0

        let names = try decoder.container(keyedBy: NameKeys.self)
        let candidates: [String?] = [
            try? container.decodeIfPresent(String.self, forKey: .workspaceName),
            try? names.decodeIfPresent(String.self, forKey: .companyDisplayName),
            try? names.decodeIfPresent(String.self, forKey: .workspaceName),
            (try? names.decodeIfPresent(NamedEntity.self, forKey: .company))??.resolved,
            (try? names.decodeIfPresent(NamedEntity.self, forKey: .workspace))??.resolved,
        ]
        self.workspaceName = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

// MARK: - Conversations

public enum IMV2ConversationKind: String, Codable, Sendable, Equatable, Hashable {
    case channel
    case dm
}

public struct IMV2Conversation: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var companyID: String
    public var kind: IMV2ConversationKind
    public var name: String
    public var topic: String
    public var dmKey: String?
    public var discoverable: Bool
    public var archived: Bool
    public var archivedAt: Date?
    public var memberIDs: [String]
    public var lastMessageAt: Date?
    public var unreadCount: Int
    public var lastReadSeq: Int64
    public var createdAt: Date
    public var updatedAt: Date

    public var isArchived: Bool { archived || archivedAt != nil }

    enum CodingKeys: String, CodingKey {
        case id
        case companyID = "company_id"
        case kind
        case name
        case topic
        case dmKey = "dm_key"
        case discoverable
        case archived
        case archivedAt = "archived_at"
        case memberIDs = "member_ids"
        case lastMessageAt = "last_message_at"
        case unreadCount = "unread_count"
        case lastReadSeq = "last_read_seq"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String,
        companyID: String = "",
        kind: IMV2ConversationKind,
        name: String = "",
        topic: String = "",
        dmKey: String? = nil,
        discoverable: Bool = false,
        archived: Bool = false,
        archivedAt: Date? = nil,
        memberIDs: [String] = [],
        lastMessageAt: Date? = nil,
        unreadCount: Int = 0,
        lastReadSeq: Int64 = 0,
        createdAt: Date = Date(timeIntervalSince1970: 0),
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.id = id
        self.companyID = companyID
        self.kind = kind
        self.name = name
        self.topic = topic
        self.dmKey = dmKey?.isEmpty == true ? nil : dmKey
        self.discoverable = discoverable
        self.archived = archived || archivedAt != nil
        self.archivedAt = archivedAt
        self.memberIDs = memberIDs
        self.lastMessageAt = lastMessageAt
        self.unreadCount = unreadCount
        self.lastReadSeq = lastReadSeq
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.companyID = try container.decodeIfPresent(String.self, forKey: .companyID) ?? ""
        self.kind = try container.decode(IMV2ConversationKind.self, forKey: .kind)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.topic = try container.decodeIfPresent(String.self, forKey: .topic) ?? ""
        let rawDMKey = try container.decodeIfPresent(String.self, forKey: .dmKey)
        self.dmKey = rawDMKey?.isEmpty == true ? nil : rawDMKey
        self.discoverable = try container.decodeIfPresent(Bool.self, forKey: .discoverable) ?? false
        self.archivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt)
        self.archived = (try container.decodeIfPresent(Bool.self, forKey: .archived) ?? false) || (self.archivedAt != nil)
        self.memberIDs = try container.decodeIfPresent([String].self, forKey: .memberIDs) ?? []
        self.lastMessageAt = try container.decodeIfPresent(Date.self, forKey: .lastMessageAt)
        self.unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        self.lastReadSeq = try container.decodeIfPresent(Int64.self, forKey: .lastReadSeq) ?? 0
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    }

    /// Returns the peer member ID in a 1:1 DM when `memberIDs` or `dmKey` is populated.
    public func peerMemberID(excluding currentMemberID: String) -> String? {
        guard kind == .dm else { return nil }
        if let peer = memberIDs.first(where: { $0 != currentMemberID }) {
            return peer
        }
        if let dmKey {
            let parts = dmKey.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                if parts[0] == currentMemberID { return parts[1] }
                if parts[1] == currentMemberID { return parts[0] }
            }
        }
        return nil
    }
}

// MARK: - Messages, Attachments, Reactions

public enum IMV2DeliveryState: String, Codable, Sendable, Equatable {
    case sending
    case sent
    case failed
}

public struct IMV2Attachment: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var contentType: String
    public var size: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case contentType = "content_type"
        case size
    }

    public init(id: String, name: String, contentType: String, size: Int64) {
        self.id = id
        self.name = name
        self.contentType = contentType
        self.size = size
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.contentType = try container.decodeIfPresent(String.self, forKey: .contentType) ?? "application/octet-stream"
        self.size = try container.decodeIfPresent(Int64.self, forKey: .size) ?? 0
    }
}

public struct IMV2Reaction: Codable, Sendable, Equatable, Hashable {
    public var emoji: String
    public var memberIDs: [String]
    public var count: Int

    enum CodingKeys: String, CodingKey {
        case emoji
        case memberIDs = "member_ids"
        case count
    }

    public init(emoji: String, memberIDs: [String], count: Int? = nil) {
        self.emoji = emoji
        self.memberIDs = memberIDs
        self.count = count ?? memberIDs.count
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.emoji = try container.decode(String.self, forKey: .emoji)
        self.memberIDs = try container.decodeIfPresent([String].self, forKey: .memberIDs) ?? []
        self.count = try container.decodeIfPresent(Int.self, forKey: .count) ?? self.memberIDs.count
    }
}

public struct IMV2Message: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var conversationID: String
    public var clientMsgID: String
    public var seq: Int64
    public var sender: IMV2Actor
    public var body: String
    public var rootID: String?
    public var alsoSend: Bool
    public var mentions: [IMV2Actor]
    public var attachments: [IMV2Attachment]
    public var reactions: [IMV2Reaction]
    public var createdAt: Date
    public var editedAt: Date?
    public var deletedAt: Date?
    public var replyCount: Int
    public var lastReplyAt: Date?
    public var deliveryState: IMV2DeliveryState

    public var isDeleted: Bool { deletedAt != nil }
    public var isEdited: Bool { editedAt != nil }
    public var isThreadReply: Bool {
        guard let rootID else { return false }
        return !rootID.isEmpty
    }
    public var isVisibleInMainTimeline: Bool {
        !isThreadReply || alsoSend
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationID = "conversation_id"
        case clientMsgID = "client_msg_id"
        case seq
        case sender
        case body
        case rootID = "root_id"
        case alsoSend = "also_send"
        case mentions
        case attachments
        case reactions
        case createdAt = "created_at"
        case editedAt = "edited_at"
        case deletedAt = "deleted_at"
        case replyCount = "reply_count"
        case lastReplyAt = "last_reply_at"
        case pending
        case deliveryState = "delivery_state"
    }

    public init(
        id: String,
        conversationID: String,
        clientMsgID: String,
        seq: Int64,
        sender: IMV2Actor,
        body: String,
        rootID: String? = nil,
        alsoSend: Bool = false,
        mentions: [IMV2Actor] = [],
        attachments: [IMV2Attachment] = [],
        reactions: [IMV2Reaction] = [],
        createdAt: Date = Date(),
        editedAt: Date? = nil,
        deletedAt: Date? = nil,
        replyCount: Int = 0,
        lastReplyAt: Date? = nil,
        deliveryState: IMV2DeliveryState = .sent
    ) {
        self.id = id
        self.conversationID = conversationID
        self.clientMsgID = clientMsgID
        self.seq = seq
        self.sender = sender
        self.body = body
        self.rootID = rootID?.isEmpty == true ? nil : rootID
        self.alsoSend = alsoSend
        self.mentions = mentions
        self.attachments = attachments
        self.reactions = reactions
        self.createdAt = createdAt
        self.editedAt = editedAt
        self.deletedAt = deletedAt
        self.replyCount = replyCount
        self.lastReplyAt = lastReplyAt
        self.deliveryState = deliveryState
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.conversationID = try container.decode(String.self, forKey: .conversationID)
        self.clientMsgID = try container.decodeIfPresent(String.self, forKey: .clientMsgID) ?? ""
        self.seq = try container.decodeIfPresent(Int64.self, forKey: .seq) ?? 0
        self.sender = try container.decode(IMV2Actor.self, forKey: .sender)
        self.body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        let rawRoot = try container.decodeIfPresent(String.self, forKey: .rootID)
        self.rootID = rawRoot?.isEmpty == true ? nil : rawRoot
        self.alsoSend = try container.decodeIfPresent(Bool.self, forKey: .alsoSend) ?? false
        self.mentions = try container.decodeIfPresent([IMV2Actor].self, forKey: .mentions) ?? []
        self.attachments = try container.decodeIfPresent([IMV2Attachment].self, forKey: .attachments) ?? []
        self.reactions = try container.decodeIfPresent([IMV2Reaction].self, forKey: .reactions) ?? []
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.editedAt = try container.decodeIfPresent(Date.self, forKey: .editedAt)
        self.deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.replyCount = try container.decodeIfPresent(Int.self, forKey: .replyCount) ?? 0
        self.lastReplyAt = try container.decodeIfPresent(Date.self, forKey: .lastReplyAt)
        if let state = try container.decodeIfPresent(IMV2DeliveryState.self, forKey: .deliveryState) {
            self.deliveryState = state
        } else if (try container.decodeIfPresent(Bool.self, forKey: .pending)) == true {
            self.deliveryState = .sending
        } else {
            self.deliveryState = .sent
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(conversationID, forKey: .conversationID)
        try container.encode(clientMsgID, forKey: .clientMsgID)
        try container.encode(seq, forKey: .seq)
        try container.encode(sender, forKey: .sender)
        try container.encode(body, forKey: .body)
        try container.encodeIfPresent(rootID, forKey: .rootID)
        try container.encode(alsoSend, forKey: .alsoSend)
        if !mentions.isEmpty { try container.encode(mentions, forKey: .mentions) }
        if !attachments.isEmpty { try container.encode(attachments, forKey: .attachments) }
        if !reactions.isEmpty { try container.encode(reactions, forKey: .reactions) }
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(editedAt, forKey: .editedAt)
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
        if replyCount > 0 { try container.encode(replyCount, forKey: .replyCount) }
        try container.encodeIfPresent(lastReplyAt, forKey: .lastReplyAt)
        if deliveryState != .sent {
            try container.encode(deliveryState, forKey: .deliveryState)
        }
    }
}

// MARK: - Pins, Saved/Later, Read Cursors, Drafts

public struct IMV2Pin: Identifiable, Codable, Sendable, Equatable {
    public var conversationID: String
    public var messageID: String
    public var memberID: String
    public var createdAt: Date

    public var id: String { "\(conversationID):\(messageID)" }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case memberID = "member_id"
        case createdAt = "created_at"
    }

    public init(conversationID: String, messageID: String, memberID: String, createdAt: Date = Date()) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.memberID = memberID
        self.createdAt = createdAt
    }
}

public struct IMV2SavedItem: Identifiable, Codable, Sendable, Equatable {
    public var conversationID: String
    public var messageID: String
    public var memberID: String
    public var done: Bool
    public var createdAt: Date

    public var id: String { "\(conversationID):\(messageID)" }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case memberID = "member_id"
        case done
        case createdAt = "created_at"
    }

    public init(conversationID: String, messageID: String, memberID: String, done: Bool = false, createdAt: Date = Date()) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.memberID = memberID
        self.done = done
        self.createdAt = createdAt
    }
}

/// A thread the member follows (`GET /v2/threads/follows`): its replies show
/// in Threads and Activity even when the member never posted in it.
public struct IMV2ThreadFollow: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var conversationID: String
    public var rootID: String
    public var memberID: String
    public var following: Bool
    public var updatedAt: Date?

    public var id: String { "\(conversationID):\(rootID)" }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case rootID = "root_id"
        case memberID = "member_id"
        case following
        case updatedAt = "updated_at"
        case createdAt = "created_at"
    }

    public init(conversationID: String, rootID: String, memberID: String = "", following: Bool = true, updatedAt: Date? = nil) {
        self.conversationID = conversationID
        self.rootID = rootID
        self.memberID = memberID
        self.following = following
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID) ?? ""
        self.rootID = try container.decode(String.self, forKey: .rootID)
        self.memberID = try container.decodeIfPresent(String.self, forKey: .memberID) ?? ""
        self.following = try container.decodeIfPresent(Bool.self, forKey: .following) ?? true
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
            ?? container.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(conversationID, forKey: .conversationID)
        try container.encode(rootID, forKey: .rootID)
        try container.encode(memberID, forKey: .memberID)
        try container.encode(following, forKey: .following)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}

public struct IMV2ReadCursor: Codable, Sendable, Equatable {
    public var conversationID: String
    public var memberID: String
    public var seq: Int64

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case memberID = "member_id"
        case seq
    }

    public init(conversationID: String, memberID: String, seq: Int64) {
        self.conversationID = conversationID
        self.memberID = memberID
        self.seq = seq
    }
}

public struct IMV2ThreadReadCursor: Codable, Sendable, Equatable {
    public var conversationID: String
    public var memberID: String
    public var rootID: String
    public var seq: Int64

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case memberID = "member_id"
        case rootID = "root_id"
        case seq
    }

    public init(conversationID: String, memberID: String, rootID: String, seq: Int64) {
        self.conversationID = conversationID
        self.memberID = memberID
        self.rootID = rootID
        self.seq = seq
    }
}

public struct IMV2DraftKey: Hashable, Codable, Sendable {
    public var conversationID: String
    public var rootID: String?

    public init(conversationID: String, rootID: String? = nil) {
        self.conversationID = conversationID
        self.rootID = rootID?.isEmpty == true ? nil : rootID
    }
}

public struct IMV2Draft: Codable, Sendable, Equatable {
    public var conversationID: String
    public var rootID: String?
    public var body: String
    public var updatedAt: Date

    public var key: IMV2DraftKey { IMV2DraftKey(conversationID: conversationID, rootID: rootID) }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case rootID = "root_id"
        case body
        case updatedAt = "updated_at"
    }

    public init(conversationID: String, rootID: String? = nil, body: String, updatedAt: Date = Date()) {
        self.conversationID = conversationID
        self.rootID = rootID?.isEmpty == true ? nil : rootID
        self.body = body
        self.updatedAt = updatedAt
    }
}

// MARK: - Ephemeral Working Indicators

public enum IMV2WorkingPhase: String, Codable, Sendable, Equatable, Hashable {
    case working
    case thinking
    case idle
}

public struct IMV2WorkingIndicator: Identifiable, Codable, Sendable, Equatable {
    public var conversationID: String
    public var actorID: String
    public var rootID: String?
    public var phase: IMV2WorkingPhase
    public var label: String?
    public var updatedAt: Date
    public var expiresAt: Date?

    public var id: String { "\(conversationID)|\(actorID)|\(rootID ?? "")" }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case actorID = "actor_id"
        case rootID = "root_id"
        case phase
        case label
        case updatedAt = "updated_at"
        case expiresAt = "expires_at"
    }

    public init(
        conversationID: String = "",
        actorID: String,
        rootID: String? = nil,
        phase: IMV2WorkingPhase,
        label: String? = nil,
        updatedAt: Date = Date(),
        expiresAt: Date? = nil
    ) {
        self.conversationID = conversationID
        self.actorID = actorID
        self.rootID = rootID?.isEmpty == true ? nil : rootID
        self.phase = phase
        self.label = label?.isEmpty == true ? nil : label
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID) ?? ""
        self.actorID = try container.decode(String.self, forKey: .actorID)
        let rawRoot = try container.decodeIfPresent(String.self, forKey: .rootID)
        self.rootID = rawRoot?.isEmpty == true ? nil : rawRoot
        self.phase = try container.decode(IMV2WorkingPhase.self, forKey: .phase)
        let rawLabel = try container.decodeIfPresent(String.self, forKey: .label)
        self.label = rawLabel?.isEmpty == true ? nil : rawLabel
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
    }

    public func isActive(at now: Date) -> Bool {
        guard phase != .idle else { return false }
        if let expiresAt {
            return expiresAt > now
        }
        return true
    }
}

// MARK: - APNs Deep-Link & Push Payloads

public enum IMV2PushEnvironment: String, Codable, Sendable, Equatable {
    case sandbox
    case production
}

public struct IMV2PushRoute: Codable, Sendable, Equatable, Hashable {
    public var conversationID: String
    public var rootID: String?
    public var messageID: String?
    public var senderID: String?

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case rootID = "root_id"
        case messageID = "message_id"
        case senderID = "sender_id"
    }

    public init(conversationID: String, rootID: String? = nil, messageID: String? = nil, senderID: String? = nil) {
        self.conversationID = conversationID
        self.rootID = rootID?.isEmpty == true ? nil : rootID
        self.messageID = messageID?.isEmpty == true ? nil : messageID
        self.senderID = senderID?.isEmpty == true ? nil : senderID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.conversationID = try container.decode(String.self, forKey: .conversationID)
        let rawRoot = try container.decodeIfPresent(String.self, forKey: .rootID)
        self.rootID = rawRoot?.isEmpty == true ? nil : rawRoot
        let rawMessage = try container.decodeIfPresent(String.self, forKey: .messageID)
        self.messageID = rawMessage?.isEmpty == true ? nil : rawMessage
        let rawSender = try container.decodeIfPresent(String.self, forKey: .senderID)
        self.senderID = rawSender?.isEmpty == true ? nil : rawSender
    }

    /// Parses the `gian` dictionary from an APNs `userInfo` payload (`server/internal/push/apns.go`).
    public init?(userInfo: [AnyHashable: Any]) {
        guard let gianDict = userInfo["gian"] as? [AnyHashable: Any] else {
            return nil
        }
        guard let convID = (gianDict["conversation_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !convID.isEmpty else {
            return nil
        }
        let rawRoot = (gianDict["root_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMessage = (gianDict["message_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSender = (gianDict["sender_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            conversationID: convID,
            rootID: rawRoot?.isEmpty == true ? nil : rawRoot,
            messageID: rawMessage?.isEmpty == true ? nil : rawMessage,
            senderID: rawSender?.isEmpty == true ? nil : rawSender
        )
    }
}

public struct IMV2APNsAlert: Codable, Sendable, Equatable {
    public var title: String
    public var subtitle: String?
    public var body: String

    public init(title: String, subtitle: String? = nil, body: String) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }
}

public struct IMV2APNsAPS: Codable, Sendable, Equatable {
    public var alert: IMV2APNsAlert
    public var sound: String
    public var mutableContent: Int?
    public var threadID: String?

    enum CodingKeys: String, CodingKey {
        case alert
        case sound
        case mutableContent = "mutable-content"
        case threadID = "thread-id"
    }

    public init(alert: IMV2APNsAlert, sound: String = "default", mutableContent: Int? = 1, threadID: String? = nil) {
        self.alert = alert
        self.sound = sound
        self.mutableContent = mutableContent
        self.threadID = threadID
    }
}

public struct IMV2APNsPayload: Codable, Sendable, Equatable {
    public var aps: IMV2APNsAPS
    public var gian: IMV2PushRoute

    public init(aps: IMV2APNsAPS, gian: IMV2PushRoute) {
        self.aps = aps
        self.gian = gian
    }
}
