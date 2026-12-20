import Foundation

/// Parsed fields from an enrollment QR payload or pasted invite link.
struct IMV2EnrollmentPayload: Sendable, Equatable {
    var serverURLString: String?
    var inviteCode: String?
}

/// Parses Gian-IM enrollment QR codes:
/// 1. JSON objects (`server_url`/`server`/`url` + `enrollment_code`/`invite_code`/`code`)
/// 2. Deep-link or web URLs (`gian://enroll?server=...&code=...` or `https://host/enroll?code=...`)
/// 3. Raw invite codes (single non-whitespace token)
enum IMV2EnrollmentQRParser {
    static func parse(_ raw: String) -> IMV2EnrollmentPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let server = firstNonEmptyString(json, keys: ["server_url", "serverURL", "server", "url", "base_url"])
            let code = firstNonEmptyString(json, keys: ["enrollment_code", "enrollmentCode", "invite_code", "inviteCode", "code", "token"])
            if server != nil || code != nil {
                return IMV2EnrollmentPayload(serverURLString: server, inviteCode: code)
            }
            return nil
        }

        if let components = URLComponents(string: trimmed),
           let scheme = components.scheme?.lowercased() {
            let queryItems = components.queryItems ?? []
            func query(_ names: [String]) -> String? {
                for name in names {
                    if let val = queryItems.first(where: { $0.name.lowercased() == name })?.value?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !val.isEmpty {
                        return val
                    }
                }
                return nil
            }

            if scheme == "gian" || scheme == "gian-im" {
                let server = query(["server", "server_url", "url", "base_url"])
                let code = query(["code", "invite_code", "enrollment_code", "token"])
                if server != nil || code != nil {
                    return IMV2EnrollmentPayload(serverURLString: server, inviteCode: code)
                }
                return nil
            }

            if (scheme == "https" || scheme == "http"), let host = components.host, !host.isEmpty {
                let explicitServer = query(["server", "server_url", "base_url"])
                let code = query(["code", "invite_code", "enrollment_code", "token"])
                var base = URLComponents()
                base.scheme = scheme
                base.host = host
                base.port = components.port
                let derivedServer = explicitServer ?? base.string
                return IMV2EnrollmentPayload(serverURLString: derivedServer, inviteCode: code)
            }
        }

        // Plain invite code without whitespace.
        if !trimmed.contains(where: \.isWhitespace) {
            return IMV2EnrollmentPayload(serverURLString: nil, inviteCode: trimmed)
        }
        return nil
    }

    /// Normalizes a user-typed server string into a valid `http`/`https` URL.
    static func normalizeServerURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        if components.path == "/" {
            components.path = ""
        }
        return components.url
    }

    private static func firstNonEmptyString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}
