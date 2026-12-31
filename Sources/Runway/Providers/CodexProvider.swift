import Foundation

struct CodexProvider: UsageProvider {
    let id = "codex"
    let displayName = "Codex"
    let shortCode = "CX"
    let logoResource = "codex"

    func fetchUsage(onCredential: CredentialHandler) async throws -> ProviderUsage {
        var creds = try CodexAuth.load()
        await onCredential(UsageIdentity(token: creds.accessToken, accountID: creds.accountId))
        do {
            return try await Self.fetch(with: creds)
        } catch ProviderError.tokenExpired {
            creds = try await CodexAuth.refresh(creds)
            await onCredential(UsageIdentity(token: creds.accessToken, accountID: creds.accountId))
            return try await Self.fetch(with: creds)
        }
    }

    private static func fetch(with creds: CodexAuth.Credentials) async throws -> ProviderUsage {
        let usage = try await CodexUsageAPI.fetch(
            accessToken: creds.accessToken,
            accountId: creds.accountId)
        return usage.providerUsage
    }
}

// MARK: - auth.json

enum CodexAuth {
    struct Credentials: Sendable {
        var accessToken: String
        var refreshToken: String
        var accountId: String?
    }

    static func homeURL() -> URL {
        if let dir = ProcessInfo.processInfo.environment["CODEX_HOME"],
           !dir.trimmingCharacters(in: .whitespaces).isEmpty {
            return URL(fileURLWithPath: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    static func authURL() -> URL { homeURL().appendingPathComponent("auth.json") }

    private static let cache = CredentialFileCache<Credentials>()

    static func load() throws -> Credentials {
        guard let creds = cache.load(at: authURL(), parse: parse) else {
            throw ProviderError.notSignedIn(cli: "codex")
        }
        return creds
    }

    private static func parse(_ data: Data) -> Credentials? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty
        else { return nil }

        let refresh = tokens["refresh_token"] as? String ?? ""
        let accountId = (tokens["account_id"] as? String) ?? accountIdFromIDToken(tokens["id_token"] as? String)
        return Credentials(accessToken: access, refreshToken: refresh, accountId: accountId)
    }

    static func refresh(_ creds: Credentials) async throws -> Credentials {
        // The CLI may have refreshed or switched accounts during the usage request.
        let latest = try load()
        if latest.accessToken != creds.accessToken || latest.accountId != creds.accountId {
            return latest
        }
        guard !latest.refreshToken.isEmpty else { throw ProviderError.tokenExpired(cli: "codex") }

        var request = URLRequest(url: URL(string: "https://auth.openai.com/oauth/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_id": "app_EMoamEEZ73f0CkXaXp7hrann",
            "grant_type": "refresh_token",
            "refresh_token": latest.refreshToken,
            "scope": "openid profile email",
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ProviderError.tokenExpired(cli: "codex") }

        var updated = latest
        updated.accessToken = json["access_token"] as? String ?? creds.accessToken
        updated.refreshToken = json["refresh_token"] as? String ?? latest.refreshToken
        return try writeBack(updated, replacing: latest, newIDToken: json["id_token"] as? String)
    }

    static func writeBack(_ creds: Credentials, replacing old: Credentials,
                          newIDToken: String?, to url: URL = authURL()) throws -> Credentials {
        let data = try Data(contentsOf: url)
        guard let current = parse(data),
              var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var tokens = root["tokens"] as? [String: Any] else {
            throw ProviderError.notSignedIn(cli: "codex")
        }
        guard current.accessToken == old.accessToken, current.refreshToken == old.refreshToken,
              current.accountId == old.accountId else { return current }
        tokens["access_token"] = creds.accessToken
        tokens["refresh_token"] = creds.refreshToken
        if let newIDToken { tokens["id_token"] = newIDToken }
        if let accountId = creds.accountId { tokens["account_id"] = accountId }
        root["tokens"] = tokens
        root["last_refresh"] = ISO8601DateFormatter().string(from: Date())

        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
        try out.write(to: url, options: .atomic)
        return creds
    }

    private static func accountIdFromIDToken(_ idToken: String?) -> String? {
        guard let idToken else { return nil }
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let auth = json["https://api.openai.com/auth"] as? [String: Any]
        else { return nil }
        return auth["chatgpt_account_id"] as? String
    }
}

// MARK: - wham/usage endpoint

enum CodexUsageAPI {
    private static let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    struct Response: Decodable {
        let planType: String?
        let rateLimit: RateLimit?

        enum CodingKeys: String, CodingKey {
            case planType = "plan_type"
            case rateLimit = "rate_limit"
        }

        var providerUsage: ProviderUsage {
            let primary = rateLimit?.primaryWindow
            let secondary = rateLimit?.secondaryWindow
            let windows = [primary, secondary].compactMap { $0 }
            // A lone limit can be promoted to `primary_window`, so classify by duration when present.
            let hasDurationMetadata = windows.contains { $0.limitWindowSeconds != nil }

            let fiveHour: UsageWindow?
            let weekly: UsageWindow?
            if hasDurationMetadata {
                fiveHour = windows.first { $0.kind == .fiveHour }?.usageWindow
                weekly = windows.first { $0.kind == .weekly }?.usageWindow
            } else {
                fiveHour = primary?.usageWindow
                weekly = secondary?.usageWindow
            }

            return ProviderUsage(
                fiveHour: fiveHour,
                weekly: weekly,
                planLabel: planType?.capitalized)
        }

        struct RateLimit: Decodable {
            let primaryWindow: Window?
            let secondaryWindow: Window?

            enum CodingKeys: String, CodingKey {
                case primaryWindow = "primary_window"
                case secondaryWindow = "secondary_window"
            }
        }

        struct Window: Decodable {
            let usedPercent: Double?
            let resetAt: Double?
            let limitWindowSeconds: Double?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case resetAt = "reset_at"
                case limitWindowSeconds = "limit_window_seconds"
            }

            enum Kind {
                case fiveHour
                case weekly
            }

            var kind: Kind? {
                switch limitWindowSeconds {
                case 5 * 60 * 60:
                    return .fiveHour
                case 7 * 24 * 60 * 60:
                    return .weekly
                default:
                    return nil
                }
            }

            var usageWindow: UsageWindow? {
                guard let used = usedPercent else { return nil }
                return UsageWindow(usedPercent: used, resetsAt: resetAt.map { Date(timeIntervalSince1970: $0) })
            }
        }
    }

    static func fetch(accessToken: String, accountId: String?) async throws -> Response {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("Runway", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299:
            return try JSONDecoder().decode(Response.self, from: data)
        case 401, 403:
            throw ProviderError.tokenExpired(cli: "codex")
        default:
            throw ProviderError.message("Codex usage error: HTTP \(code)")
        }
    }
}
