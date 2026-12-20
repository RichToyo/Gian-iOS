import CryptoKit
import Foundation
import Security

// MARK: - Wire Auth Constants

public enum IMV2AuthHeaders {
    public static let deviceID = "X-Gian-Device-Id"
    public static let timestamp = "X-Gian-Timestamp"
    public static let nonce = "X-Gian-Nonce"
    public static let signature = "X-Gian-Signature"
}

public enum IMV2AuthConstants {
    public static let signingDomain = "gian-im-v1"
    public static let emptyBodySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    public static let timestampSkewSeconds: TimeInterval = 60
}

// MARK: - Unpadded Base64URL Helpers (RFC 4648 §5, matches Go base64.RawURLEncoding)

public extension Data {
    func imv2Base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(imv2Base64URL encoded: String) {
        var standard = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        self.init(base64Encoded: standard)
    }
}

// MARK: - Ed25519 Signing Key

public enum IMV2AuthError: Error, Sendable, Equatable {
    case invalidPrivateKey
    case invalidPublicKey
    case invalidRequestURL
    case signingFailed
    case keychainFailure(OSStatus)
    case credentialEncodingFailed
}

public struct IMV2SigningKey: Sendable {
    private let privateKey: Curve25519.Signing.PrivateKey

    public init() {
        self.privateKey = Curve25519.Signing.PrivateKey()
    }

    public init(rawRepresentation: Data) throws {
        do {
            self.privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
        } catch {
            throw IMV2AuthError.invalidPrivateKey
        }
    }

    public var rawRepresentation: Data {
        privateKey.rawRepresentation
    }

    /// 43-character unpadded Base64url encoding of the raw 32-byte Ed25519 public key.
    public var publicKeyBase64URL: String {
        privateKey.publicKey.rawRepresentation.imv2Base64URLEncodedString()
    }

    public func sign(_ message: Data) throws -> Data {
        do {
            return try privateKey.signature(for: message)
        } catch {
            throw IMV2AuthError.signingFailed
        }
    }

    public static func verify(signature: Data, for message: Data, publicKeyBase64URL: String) -> Bool {
        guard publicKeyBase64URL.count == 43,
              let pubRaw = Data(imv2Base64URL: publicKeyBase64URL),
              pubRaw.count == 32,
              signature.count == 64,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: message)
    }
}

// MARK: - Canonical Request Signer (matches Gian-IM server/internal/auth byte-for-byte)

public enum IMV2RequestSigner {
    public static func bodySHA256Hex(_ body: Data?) -> String {
        guard let body, !body.isEmpty else {
            return IMV2AuthConstants.emptyBodySHA256
        }
        let digest = SHA256.hash(data: body)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Mirrors Go's `url.URL.RequestURI()`: escaped path (defaulting to "/") plus optional `?rawQuery`.
    public static func canonicalRequestURI(for url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw IMV2AuthError.invalidRequestURL
        }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty {
            return "\(path)?\(query)"
        }
        return path
    }

    /// Constructs the exact 6-line Ed25519 canonical signing string (`server/internal/auth/auth.go`).
    public static func buildCanonicalString(
        method: String,
        requestURI: String,
        timestamp: String,
        nonce: String,
        bodySHA256Hex: String
    ) -> String {
        [
            IMV2AuthConstants.signingDomain,
            method.uppercased(),
            requestURI,
            timestamp,
            nonce,
            bodySHA256Hex,
        ].joined(separator: "\n")
    }

    /// Generates a 16-byte cryptographically random nonce encoded as 22-char unpadded Base64url.
    public static func generateNonce() -> String {
        let key = SymmetricKey(size: .bits128)
        let bytes = key.withUnsafeBytes { Data($0) }
        return bytes.imv2Base64URLEncodedString()
    }

    /// Signs a `URLRequest` in-place, setting the 4 `X-Gian-*` Ed25519 headers.
    public static func sign(
        request: inout URLRequest,
        deviceID: String,
        privateKeyRaw: Data,
        body: Data? = nil,
        timestamp: Date = Date(),
        nonce: String? = nil
    ) throws {
        guard let url = request.url else {
            throw IMV2AuthError.invalidRequestURL
        }
        let signingKey = try IMV2SigningKey(rawRepresentation: privateKeyRaw)
        let method = (request.httpMethod ?? "GET").uppercased()
        let requestURI = try canonicalRequestURI(for: url)
        let tsString = String(Int64(timestamp.timeIntervalSince1970.rounded(.down)))
        let resolvedNonce = nonce ?? generateNonce()
        let payloadBody = body ?? request.httpBody
        let canonical = buildCanonicalString(
            method: method,
            requestURI: requestURI,
            timestamp: tsString,
            nonce: resolvedNonce,
            bodySHA256Hex: bodySHA256Hex(payloadBody)
        )
        let signature = try signingKey.sign(Data(canonical.utf8))
        let signatureB64 = signature.imv2Base64URLEncodedString()

        request.setValue(deviceID, forHTTPHeaderField: IMV2AuthHeaders.deviceID)
        request.setValue(tsString, forHTTPHeaderField: IMV2AuthHeaders.timestamp)
        request.setValue(resolvedNonce, forHTTPHeaderField: IMV2AuthHeaders.nonce)
        request.setValue(signatureB64, forHTTPHeaderField: IMV2AuthHeaders.signature)
    }

    public static func sign(
        request: inout URLRequest,
        credentials: IMV2SessionCredentials,
        body: Data? = nil,
        timestamp: Date = Date(),
        nonce: String? = nil
    ) throws {
        try sign(
            request: &request,
            deviceID: credentials.deviceID,
            privateKeyRaw: credentials.privateKeyRaw,
            body: body,
            timestamp: timestamp,
            nonce: nonce
        )
    }

    /// Verifies signed headers against a 43-char unpadded Base64url Ed25519 public key.
    public static func verify(
        method: String,
        requestURI: String,
        headers: [String: String],
        body: Data?,
        publicKeyBase64URL: String
    ) -> Bool {
        func header(_ name: String) -> String? {
            if let exact = headers[name] { return exact }
            return headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard let ts = header(IMV2AuthHeaders.timestamp),
              let nonce = header(IMV2AuthHeaders.nonce),
              let sigB64 = header(IMV2AuthHeaders.signature),
              sigB64.count == 86,
              let sigBytes = Data(imv2Base64URL: sigB64) else {
            return false
        }
        let canonical = buildCanonicalString(
            method: method,
            requestURI: requestURI,
            timestamp: ts,
            nonce: nonce,
            bodySHA256Hex: bodySHA256Hex(body)
        )
        return IMV2SigningKey.verify(signature: sigBytes, for: Data(canonical.utf8), publicKeyBase64URL: publicKeyBase64URL)
    }
}

// MARK: - Enrollment Result

public struct IMV2EnrollmentResult: Codable, Sendable, Equatable {
    public var deviceID: String
    public var memberID: String
    public var member: IMV2Member
    public var device: IMV2Device

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case memberID = "member_id"
        case member
        case device
    }

    public init(deviceID: String, memberID: String, member: IMV2Member, device: IMV2Device) {
        self.deviceID = deviceID
        self.memberID = memberID
        self.member = member
        self.device = device
    }
}

// MARK: - Injectable Credential Store

public protocol IMV2CredentialStore: Sendable {
    func loadCredentials() throws -> IMV2SessionCredentials?
    func saveCredentials(_ credentials: IMV2SessionCredentials) throws
    func deleteCredentials() throws
}

/// Device-only, non-synchronizing Keychain store for Gian-IM V2 credentials.
/// Secrets are never written to UserDefaults or logged.
public final class KeychainIMV2CredentialStore: IMV2CredentialStore {
    private let service: String
    private let account: String

    public init(
        service: String = "com.richlogic.gian.ios.imv2.v1",
        account: String = "session_credentials"
    ) {
        self.service = service
        self.account = account
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func loadCredentials() throws -> IMV2SessionCredentials? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw IMV2AuthError.keychainFailure(status)
        }
        do {
            return try IMV2JSON.makeDecoder().decode(IMV2SessionCredentials.self, from: data)
        } catch {
            throw IMV2AuthError.credentialEncodingFailed
        }
    }

    public func saveCredentials(_ credentials: IMV2SessionCredentials) throws {
        let data: Data
        do {
            data = try IMV2JSON.makeEncoder().encode(credentials)
        } catch {
            throw IMV2AuthError.credentialEncodingFailed
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            let addQuery = baseQuery().merging(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw IMV2AuthError.keychainFailure(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw IMV2AuthError.keychainFailure(updateStatus)
        }
    }

    public func deleteCredentials() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw IMV2AuthError.keychainFailure(status)
        }
    }
}

/// Deterministic thread-safe in-memory credential store for unit tests and previews.
public final class InMemoryIMV2CredentialStore: IMV2CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: IMV2SessionCredentials?

    public init(initial: IMV2SessionCredentials? = nil) {
        self.stored = initial
    }

    public func loadCredentials() throws -> IMV2SessionCredentials? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    public func saveCredentials(_ credentials: IMV2SessionCredentials) throws {
        lock.lock()
        defer { lock.unlock() }
        stored = credentials
    }

    public func deleteCredentials() throws {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
    }
}
