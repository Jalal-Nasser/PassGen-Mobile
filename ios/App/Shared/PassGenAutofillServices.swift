import AuthenticationServices
import Foundation
import LocalAuthentication
import os
import Security

private let autofillLog = Logger(subsystem: "com.mdeploy.passgen", category: "AutoFill")

// MARK: - Files shared through the App Group

enum PassGenAutofillContainer {
    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PassGenAutofillConstants.appGroupIdentifier)
    }

    static var encryptedVaultURL: URL? {
        url?.appendingPathComponent(PassGenAutofillConstants.encryptedVaultFileName)
    }

    private static var metadataURL: URL? {
        url?.appendingPathComponent(PassGenAutofillConstants.metadataFileName)
    }

    static func loadMetadata() -> AutofillMetadataPayload? {
        guard let metadataURL, FileManager.default.fileExists(atPath: metadataURL.path) else { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AutofillMetadataPayload.self, from: Data(contentsOf: metadataURL))
        } catch {
            autofillLog.error("AutoFill metadata unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func saveMetadata(_ payload: AutofillMetadataPayload) throws {
        guard let metadataURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        // The file lists account names, so it stays unreadable while the device is locked.
        try encoder.encode(payload).write(to: metadataURL, options: [.atomic, .completeFileProtection])
    }

    static func removeAll() {
        for fileURL in [metadataURL, encryptedVaultURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }
}

// MARK: - Suggestions above the keyboard

enum PassGenAutofillIdentityStore {
    /// iOS ignores identities while PassGen is off in Settings, so call this again whenever it may have been turned on.
    static func register(_ metadata: [AutofillCredentialMetadata], completion: (() -> Void)? = nil) {
        let store = ASCredentialIdentityStore.shared
        store.getState { state in
            guard state.isEnabled else {
                autofillLog.info("AutoFill identities skipped: PassGen is off in iOS AutoFill settings")
                completion?()
                return
            }

            let finish: (Bool, Error?) -> Void = { success, error in
                if let error {
                    autofillLog.error("AutoFill identity update failed: \(error.localizedDescription, privacy: .public)")
                } else {
                    autofillLog.info("AutoFill identities updated success=\(success, privacy: .public)")
                }
                completion?()
            }

            if #available(iOS 17.0, *) {
                store.replaceCredentialIdentities(identities(for: metadata), completion: finish)
            } else {
                store.replaceCredentialIdentities(with: passwordIdentities(for: metadata), completion: finish)
            }
        }
    }

    static func removeAll() {
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, error in
            if let error {
                autofillLog.error("AutoFill identity removal failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @available(iOS 17.0, *)
    private static func identities(for metadata: [AutofillCredentialMetadata]) -> [any ASCredentialIdentity] {
        var result: [any ASCredentialIdentity] = passwordIdentities(for: metadata)
        if #available(iOS 18.0, *) {
            for item in metadata where item.hasOneTimeCode {
                for service in serviceIdentifiers(for: item) {
                    result.append(ASOneTimeCodeCredentialIdentity(
                        serviceIdentifier: service,
                        label: item.oneTimeCodeLabel,
                        recordIdentifier: item.oneTimeCodeRecordIdentifier
                    ))
                }
            }
        }
        return result
    }

    private static func passwordIdentities(for metadata: [AutofillCredentialMetadata]) -> [ASPasswordCredentialIdentity] {
        metadata
            .filter { $0.hasPassword && !$0.username.isEmpty }
            .flatMap { item in
                serviceIdentifiers(for: item).map { service in
                    ASPasswordCredentialIdentity(serviceIdentifier: service, user: item.username, recordIdentifier: item.id)
                }
            }
    }

    /// A registered domain also covers its subdomains. Registering both would list the account twice.
    private static func serviceIdentifiers(for item: AutofillCredentialMetadata) -> [ASCredentialServiceIdentifier] {
        Set(item.hosts.map { PassGenDomain.registrableDomain(of: $0) ?? $0 })
            .sorted()
            .map { ASCredentialServiceIdentifier(identifier: $0, type: .domain) }
    }
}

// MARK: - Face ID

enum BiometricUnlockError: LocalizedError {
    case notAvailable(String)
    case cancelled
    case useMasterPassword
    case verificationFailed
    case noStoredSecret

    var errorDescription: String? {
        switch self {
        case .notAvailable(let reason):
            return "Face ID is unavailable: \(reason)"
        case .cancelled, .useMasterPassword:
            return nil
        case .verificationFailed:
            return "Face ID verification failed."
        case .noStoredSecret:
            return "Face ID needs your master password once. Unlock with it now and Face ID will work from the next time."
        }
    }
}

/// The master password, readable only after a successful Face ID or Touch ID check on this device.
enum PassGenVaultKeychain {
    private static let service = "com.passgen.native.ios"
    private static let account = "vault-master-password"
    private static let accessGroupInfoKey = "PassGenKeychainAccessGroup"
    private static let foregroundRetryDelay = 0.3

    private static var sharedAccessGroup: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: accessGroupInfoKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// The shared item first, then one saved by an early version without an access group.
    private static var lookupQueries: [[String: Any]] {
        guard let sharedAccessGroup else { return [baseQuery] }
        var sharedQuery = baseQuery
        sharedQuery[kSecAttrAccessGroup as String] = sharedAccessGroup
        return [sharedQuery, baseQuery]
    }

    static var isBiometryAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// Any other status, such as "interaction not allowed", means that the item is there but locked.
    static var hasMasterPassword: Bool {
        lookupQueries.contains { query in
            let context = LAContext()
            context.interactionNotAllowed = true
            var query = query
            query[kSecReturnAttributes as String] = true
            query[kSecUseAuthenticationContext as String] = context
            return SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound
        }
    }

    @discardableResult
    static func saveMasterPassword(_ password: String) -> OSStatus {
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .biometryCurrentSet,
            nil
        ) else { return errSecParam }

        deleteMasterPassword()

        var query = lookupQueries[0]
        query[kSecAttrAccessControl as String] = accessControl
        query[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            autofillLog.error("Saving the Face ID unlock item failed status=\(status, privacy: .public)")
        }
        return status
    }

    static func deleteMasterPassword() {
        for query in lookupQueries {
            SecItemDelete(query as CFDictionary)
        }
    }

    /// Calls completion on an arbitrary queue.
    static func readMasterPasswordWithBiometrics(
        prompt: String,
        fallbackTitle: String,
        foregroundRetries: Int = 3,
        completion: @escaping (Result<String, BiometricUnlockError>) -> Void
    ) {
        let context = LAContext()
        context.localizedFallbackTitle = fallbackTitle

        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
            autofillLog.error("Biometrics unavailable code=\(policyError?.code ?? 0, privacy: .public)")
            completion(.failure(.notAvailable(policyError?.localizedDescription ?? "Biometric authentication is not set up.")))
            return
        }

        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: prompt) { success, error in
            if success {
                if let password = readMasterPassword(using: context) {
                    completion(.success(password))
                } else {
                    completion(.failure(.noStoredSecret))
                }
                return
            }

            let code = (error as? LAError)?.code
            autofillLog.error("Biometric check ended code=\(code?.rawValue ?? 0, privacy: .public)")
            switch code {
            case .notInteractive where foregroundRetries > 0:
                // An extension that is still sliding in doesn't count as foreground yet.
                DispatchQueue.main.asyncAfter(deadline: .now() + foregroundRetryDelay) {
                    readMasterPasswordWithBiometrics(
                        prompt: prompt,
                        fallbackTitle: fallbackTitle,
                        foregroundRetries: foregroundRetries - 1,
                        completion: completion
                    )
                }
            case .userCancel, .appCancel, .systemCancel:
                completion(.failure(.cancelled))
            case .userFallback:
                completion(.failure(.useMasterPassword))
            case .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                completion(.failure(.notAvailable(error?.localizedDescription ?? "Biometric authentication is not set up.")))
            default:
                completion(.failure(.verificationFailed))
            }
        }
    }

    private static func readMasterPassword(using context: LAContext) -> String? {
        for query in lookupQueries {
            var query = query
            query[kSecReturnData as String] = true
            query[kSecUseAuthenticationContext as String] = context
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecSuccess, let data = item as? Data, let password = String(data: data, encoding: .utf8) {
                return password
            }
            autofillLog.error("Reading the Face ID unlock item failed status=\(status, privacy: .public)")
        }
        return nil
    }
}
