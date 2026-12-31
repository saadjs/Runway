import CryptoKit
import Foundation

/// Only the fingerprint is persisted with usage. A token rotation safely causes a cache miss.
struct UsageIdentity: Codable, Equatable, Sendable {
    private let fingerprint: Data

    init(token: String, accountID: String? = nil) {
        var hash = SHA256()
        hash.update(data: Data((accountID ?? "").utf8))
        hash.update(data: Data([0]))
        hash.update(data: Data(token.utf8))
        fingerprint = Data(hash.finalize())
    }
}

typealias CredentialHandler = @Sendable (UsageIdentity) async -> Void

protocol UsageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var shortCode: String { get }
    var logoResource: String { get }

    /// Identify each credential before using it, including retries and fallback accounts.
    func fetchUsage(onCredential: CredentialHandler) async throws -> ProviderUsage
}
