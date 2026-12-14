import CryptoKit
import LocalAuthentication
import Security
import XCTest
#if os(iOS)
@testable import ReadPaperiPad
#else
@testable import ReadPaper
#endif

@MainActor
final class SecureAPIKeyVaultTests: XCTestCase {
#if os(macOS)
    // The Secure Enclave vault is the fallback for ad-hoc macOS builds.
    // iPad credentials use the data-protection keychain directly.
    func testSaveContainsAndDeleteEnvelopeWithoutKeychainEntitlements() throws {
        guard SecureEnclave.isAvailable else {
            throw XCTSkip("Secure Enclave is unavailable on this Mac.")
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SecureAPIKeyVaultTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let vault = SecureAPIKeyVault(
            service: "SecureAPIKeyVaultTests",
            applicationSupportDirectory: directory
        )
        let account = "provider-key"

        XCTAssertFalse(try vault.contains(account: account))
        try vault.save("temporary-secret", account: account)
        XCTAssertTrue(try vault.contains(account: account))

        let noninteractiveContext = LAContext()
        noninteractiveContext.interactionNotAllowed = true
        XCTAssertThrowsError(try vault.load(
            account: account,
            authenticationReason: "Test protected key operation",
            authenticationContext: noninteractiveContext
        )) { error in
            let error = error as NSError
            XCTAssertEqual(error.domain, LAError.errorDomain)
            XCTAssertEqual(error.code, LAError.Code.notInteractive.rawValue)
        }

        try vault.delete(account: account)
        XCTAssertFalse(try vault.contains(account: account))
    }

    func testVaultWithoutUserPresenceReadsWithoutInteraction() throws {
        guard SecureEnclave.isAvailable else {
            throw XCTSkip("Secure Enclave is unavailable on this Mac.")
        }
        let directory = temporaryVaultDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = SecureAPIKeyVault(
            service: "SecureAPIKeyVaultTests.sync",
            requiresUserPresence: false,
            applicationSupportDirectory: directory
        )

        XCTAssertNil(try vault.loadWithoutAuthentication(account: "device"))
        try vault.save("sync-token", account: "device")
        XCTAssertEqual(try vault.loadWithoutAuthentication(account: "device"), "sync-token")
        XCTAssertNil(try vault.loadWithoutAuthentication(account: "other-device"))
    }

    func testSyncCredentialsMigrateFromLegacyKeychainOnce() throws {
        guard SecureEnclave.isAvailable else {
            throw XCTSkip("Secure Enclave is unavailable on this Mac.")
        }
        let directory = temporaryVaultDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = InMemorySyncCredentials()
        legacy.values["device"] = "old-token"
        let store = LibrarySyncEnclaveCredentialStore(
            vault: SecureAPIKeyVault(
                service: "SecureAPIKeyVaultTests.sync",
                requiresUserPresence: false,
                applicationSupportDirectory: directory
            ),
            legacy: legacy
        )

        XCTAssertEqual(try store.load(account: "device"), "old-token")
        XCTAssertEqual(legacy.loadCount, 1)
        // Older app versions keep reading the legacy item, so it stays.
        XCTAssertEqual(legacy.values["device"], "old-token")

        XCTAssertEqual(try store.load(account: "device"), "old-token")
        XCTAssertEqual(legacy.loadCount, 1, "Migrated tokens must not touch the legacy keychain again")

        try store.save("new-token", account: "device")
        XCTAssertEqual(try store.load(account: "device"), "new-token")
        XCTAssertEqual(legacy.values["device"], "old-token")
        XCTAssertEqual(legacy.loadCount, 1)
    }

    func testSyncCredentialsFallBackToLegacyWhenEnvelopeCannotBeOpened() throws {
        guard SecureEnclave.isAvailable else {
            throw XCTSkip("Secure Enclave is unavailable on this Mac.")
        }
        let directory = temporaryVaultDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = SecureAPIKeyVault(
            service: "SecureAPIKeyVaultTests.sync",
            requiresUserPresence: false,
            applicationSupportDirectory: directory
        )
        try vault.save("token", account: "device")
        // Simulate an envelope restored from another Mac.
        let envelope = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("SecureSecrets", isDirectory: true),
            includingPropertiesForKeys: nil
        ).first)
        try Data("not a plist".utf8).write(to: envelope)

        let legacy = InMemorySyncCredentials()
        let store = LibrarySyncEnclaveCredentialStore(vault: vault, legacy: legacy)
        XCTAssertThrowsError(try store.load(account: "device"))

        legacy.values["device"] = "legacy-token"
        XCTAssertEqual(try store.load(account: "device"), "legacy-token")
        XCTAssertEqual(try vault.loadWithoutAuthentication(account: "device"), "legacy-token")
    }

    func testSyncCredentialsUseLegacyKeychainWithoutSecureEnclave() throws {
        let directory = temporaryVaultDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = InMemorySyncCredentials()
        let store = LibrarySyncEnclaveCredentialStore(
            vault: SecureAPIKeyVault(
                service: "SecureAPIKeyVaultTests.sync",
                requiresUserPresence: false,
                applicationSupportDirectory: directory
            ),
            legacy: legacy,
            isSecureEnclaveAvailable: false
        )

        try store.save("token", account: "device")
        XCTAssertEqual(legacy.values["device"], "token")
        XCTAssertEqual(try store.load(account: "device"), "token")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("SecureSecrets", isDirectory: true).path
        ))
    }

    private func temporaryVaultDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SecureAPIKeyVaultTests-\(UUID().uuidString)", isDirectory: true)
    }
#endif

    func testAuthenticationContextIsReusedUntilInvalidated() {
        let session = APIKeyAuthenticationSession()
        let first = session.context(
            service: "service",
            account: "account",
            localizedReason: "First reason"
        )
        let second = session.context(
            service: "service",
            account: "account",
            localizedReason: "Second reason"
        )

        XCTAssertTrue(first === second)
        XCTAssertEqual(second.localizedReason, "Second reason")

        session.invalidate(service: "service", account: "account")
        let replacement = session.context(
            service: "service",
            account: "account",
            localizedReason: "Replacement reason"
        )
        XCTAssertFalse(first === replacement)
    }

    func testServiceAuthenticationIsSharedAcrossProvidersAndIsolatedFromOtherServices() {
        let session = APIKeyAuthenticationSession(scope: .service)
        let first = session.context(service: "app", account: "provider-a", localizedReason: "Unlock")
        let second = session.context(service: "app", account: "provider-b", localizedReason: "Reuse")
        let other = session.context(service: "other-app", account: "provider-a", localizedReason: "Other")

        XCTAssertTrue(first === second)
        XCTAssertFalse(first === other)
        session.invalidate(service: "app", account: "provider-b")
        XCTAssertFalse(first === session.context(service: "app", account: "provider-a", localizedReason: "Retry"))
        XCTAssertTrue(other === session.context(service: "other-app", account: "provider-a", localizedReason: "Reuse"))
    }

#if os(iOS)
    func testPlatformSessionSharesAuthenticationAcrossProviders() {
        let session = APIKeyAuthenticationSession()
        XCTAssertTrue(
            session.context(service: "app", account: "provider-a", localizedReason: "Unlock")
                === session.context(service: "app", account: "provider-b", localizedReason: "Reuse")
        )
    }

    func testSavingProviderKeepsOtherProviderAuthenticationAndGrantsImmediateAccess() throws {
        let service = "APIKeySharedAuthenticationTests.\(UUID().uuidString)"
        let store = KeychainStore(service: service)
        defer { try? store.delete(account: "provider-b") }
        let context = APIKeyAuthenticationSession.shared.context(
            service: service, account: "provider-a", localizedReason: "Unlock"
        )

        try store.save("temporary-secret", account: "provider-b")

        XCTAssertTrue(context === APIKeyAuthenticationSession.shared.context(
            service: service, account: "provider-a", localizedReason: "Reuse"
        ))
        XCTAssertEqual(try store.loadInstallGrant(account: "provider-b"), "temporary-secret")
        XCTAssertEqual(try KeychainStore(service: service).load(account: "provider-b"), "temporary-secret")
        // The unprotected grant copy must not leave the device through backups.
        let grantQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var grantItems: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(grantQuery as CFDictionary, &grantItems), errSecSuccess)
        let grants = (grantItems as? [[String: Any]] ?? []).filter {
            ($0[kSecAttrAccount as String] as? String)?.hasPrefix("freddie-install-grant:") == true
        }
        XCTAssertFalse(grants.isEmpty)
        for grant in grants {
            XCTAssertEqual(
                grant[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
            )
        }

        try store.delete(account: "provider-b")
        XCTAssertFalse(try store.contains(account: "provider-b"))
        XCTAssertNil(try store.loadInstallGrant(account: "provider-b"))
        XCTAssertTrue(context === APIKeyAuthenticationSession.shared.context(
            service: service, account: "provider-a", localizedReason: "Reuse after deletion"
        ))
    }

    func testLoadingExistingProviderPreparesOtherProvidersForFutureLaunches() throws {
        let service = "APIKeySharedGrantTests.\(UUID().uuidString)"
        let store = KeychainStore(service: service)
        let accounts = ["provider-a", "provider-b"]
        defer { for account in accounts { try? store.delete(account: account) } }

        // The production marker drives the legacy-item path; omit user-presence
        // ACLs in these fixtures so this test never requests biometric interaction.
        for account in accounts {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrComment as String: "Freddie.user-presence.v1",
                kSecUseDataProtectionKeychain as String: true,
                kSecValueData as String: Data("test-\(account)".utf8)
            ]
            XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)
        }

        XCTAssertEqual(try store.load(account: "provider-a"), "test-provider-a")
        XCTAssertEqual(try store.loadInstallGrant(account: "provider-b"), "test-provider-b")

        APIKeyAuthenticationSession.shared.invalidate(service: service, account: "provider-a")
        let relaunchedStore = KeychainStore(service: service)
        for account in accounts {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecUseDataProtectionKeychain as String: true
            ]
            XCTAssertEqual(SecItemDelete(query as CFDictionary), errSecSuccess)
            XCTAssertEqual(try relaunchedStore.load(account: account), "test-\(account)")
        }
    }
#endif

    func testInstallGrantGenerationPersistsAndRotates() throws {
        let suiteName = "APIKeyInstallGrantIdentityStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = APIKeyInstallGrantIdentityStore(userDefaults: defaults)

        let initial = store.generation(service: "service", account: "account")
        XCTAssertEqual(
            store.generation(service: "service", account: "account"),
            initial
        )

        store.rotate(service: "service", account: "account")
        XCTAssertNotEqual(
            store.generation(service: "service", account: "account"),
            initial
        )
    }

    func testInstallGrantCanBeReadWithoutInteraction() throws {
        let keychainStore = KeychainStore(
            service: "APIKeyInstallGrantTests.\(UUID().uuidString)"
        )
        let account = "provider-key"
        defer { try? keychainStore.delete(account: account) }

        XCTAssertFalse(try keychainStore.installGrantExists(account: account))
        try keychainStore.saveInstallGrant("temporary-secret", account: account)

        XCTAssertTrue(try keychainStore.installGrantExists(account: account))
        XCTAssertEqual(
            try keychainStore.loadInstallGrant(account: account),
            "temporary-secret"
        )
    }
}

#if os(macOS)
@MainActor
private final class InMemorySyncCredentials: LibrarySyncCredentialStorage {
    var values: [String: String] = [:]
    var loadCount = 0
    func save(_ token: String, account: String) throws { values[account] = token }
    func delete(account: String) throws { values.removeValue(forKey: account) }
    func load(account: String) throws -> String? {
        loadCount += 1
        return values[account]
    }
}
#endif
