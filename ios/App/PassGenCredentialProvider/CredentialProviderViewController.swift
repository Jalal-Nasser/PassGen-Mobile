import AuthenticationServices
import CommonCrypto
import CryptoKit
import os
import UIKit

private let passgenAutofillLog = Logger(subsystem: "com.mdeploy.passgen", category: "AutoFill")

private struct AutofillVaultEntry: Codable, Hashable {
    var id: String
    var name: String
    var username: String
    var password: String
    var url: String
    var notes: String
    var websitePresetId: String?
    var websiteDomain: String?
    var websiteDescription: String?
    var totpSecret: String?
    var totpIssuer: String?
    var totpAccountName: String?
    var totpDigits: Int?
    var totpPeriod: Int?
    var totpAlgorithm: String?
    var createdAt: Date
    var updatedAt: Date
}

private struct VaultPayload: Codable {
    var entries: [AutofillVaultEntry]
    var createdAt: Date
    var updatedAt: Date
}

private struct VaultFileHeader: Codable {
    var magic: String
    var version: Int
    var salt: String
    var iterations: Int
}

private struct VaultFile: Codable {
    var header: VaultFileHeader
    var nonce: String
    var tag: String
    var ciphertext: String
}

private enum AutofillVaultError: LocalizedError {
    case missingSharedVault
    case invalidVault
    case invalidPassword
    case encryptionFailure
    case missingCredential
    case oneTimeCodeUnavailable

    var errorDescription: String? {
        switch self {
        case .missingSharedVault:
            return "Open PassGen Vault, unlock the vault once, then try AutoFill again."
        case .invalidVault:
            return "PassGen Vault data is invalid."
        case .invalidPassword:
            return "Incorrect master password."
        case .encryptionFailure:
            return "Unable to decrypt PassGen Vault."
        case .missingCredential:
            return "This credential is no longer available."
        case .oneTimeCodeUnavailable:
            return "This entry does not have a valid verification code."
        }
    }
}

private final class PassGenAutofillVaultReader {
    private static let vaultMagic = "PASSGEN-NATIVE-IOS"
    private static let vaultVersion = 1
    private static let keyLength = 32

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func unlock(password: String) throws -> [AutofillVaultEntry] {
        guard let vaultURL = PassGenAutofillContainer.encryptedVaultURL,
              FileManager.default.fileExists(atPath: vaultURL.path) else {
            throw AutofillVaultError.missingSharedVault
        }

        let data = try Data(contentsOf: vaultURL)
        let vaultFile: VaultFile
        do {
            vaultFile = try Self.decoder.decode(VaultFile.self, from: data)
        } catch {
            throw AutofillVaultError.invalidVault
        }

        guard vaultFile.header.magic == Self.vaultMagic, vaultFile.header.version == Self.vaultVersion else {
            throw AutofillVaultError.invalidVault
        }
        guard let salt = Data(base64Encoded: vaultFile.header.salt),
              let nonceData = Data(base64Encoded: vaultFile.nonce),
              let tagData = Data(base64Encoded: vaultFile.tag),
              let cipherData = Data(base64Encoded: vaultFile.ciphertext) else {
            throw AutofillVaultError.invalidVault
        }

        let key = try deriveKey(password: password, salt: salt, iterations: vaultFile.header.iterations)
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipherData, tag: tagData)
            let decrypted = try AES.GCM.open(box, using: key)
            let payload = try Self.decoder.decode(VaultPayload.self, from: decrypted)
            return payload.entries
        } catch {
            throw AutofillVaultError.invalidPassword
        }
    }

    private func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var derived = Data(repeating: 0, count: Self.keyLength)

        let status = derived.withUnsafeMutableBytes { derivedBytes in
            passwordData.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    guard let passwordBase = passwordBytes.bindMemory(to: Int8.self).baseAddress,
                          let saltBase = saltBytes.bindMemory(to: UInt8.self).baseAddress,
                          let derivedBase = derivedBytes.bindMemory(to: UInt8.self).baseAddress else {
                        return Int32(kCCParamError)
                    }

                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBase,
                        passwordData.count,
                        saltBase,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBase,
                        Self.keyLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw AutofillVaultError.encryptionFailure
        }
        return SymmetricKey(data: derived)
    }
}

final class CredentialProviderViewController: ASCredentialProviderViewController {
    private struct Selection {
        var item: AutofillCredentialMetadata
        var kind: AutofillCredentialKind
        /// False when iOS asked for this account directly, so there is no list to go back to.
        var cameFromList: Bool
    }

    private let reader = PassGenAutofillVaultReader()
    private let vaultQueue = DispatchQueue(label: "com.mdeploy.passgen.autofill-vault", qos: .userInitiated)
    private var isOnScreen = false
    private var pendingSelection: Selection?
    private var content: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        passgenAutofillLog.notice("TRACE didAppear")
        isOnScreen = true
        startPendingSelection()
    }

    // MARK: Requests from iOS

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        showList(kind: .password, serviceIdentifiers: serviceIdentifiers)
    }

    @available(iOS 18.0, *)
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        showList(kind: .oneTimeCode, serviceIdentifiers: serviceIdentifiers)
    }

    // Every fill needs Face ID or the master password, so iOS always has to show the interface.
    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        cancelRequest(.userInteractionRequired)
    }

    @available(iOS 17.0, *)
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        cancelRequest(.userInteractionRequired)
    }

    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        prepareDirectFill(
            recordIdentifier: credentialIdentity.recordIdentifier,
            serviceIdentifier: credentialIdentity.serviceIdentifier,
            kind: .password
        )
    }

    @available(iOS 17.0, *)
    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        let kind: AutofillCredentialKind
        switch credentialRequest.type {
        case .password:
            kind = .password
        case .oneTimeCode:
            kind = .oneTimeCode
        default:
            cancelRequest(.credentialIdentityNotFound)
            return
        }
        prepareDirectFill(
            recordIdentifier: credentialRequest.credentialIdentity.recordIdentifier,
            serviceIdentifier: credentialRequest.credentialIdentity.serviceIdentifier,
            kind: kind
        )
    }

    override func prepareInterfaceForExtensionConfiguration() {
        passgenAutofillLog.notice("TRACE config begin")
        let payload = PassGenAutofillContainer.loadMetadata()
        passgenAutofillLog.notice("TRACE metadata loaded")
        // PassGen was just turned on in Settings, so iOS has no suggestions from it yet.
        if let payload {
            PassGenAutofillIdentityStore.register(payload.credentials)
        }

        let message: String
        if let payload {
            message = payload.biometricUnlockEnabled == true
                ? "AutoFill is on. PassGen will fill your \(payload.credentials.count) saved accounts with Face ID."
                : "AutoFill is on. To fill with Face ID instead of your master password, open PassGen, go to Settings, and turn on Biometric Unlock."
        } else {
            message = "Open PassGen and unlock your vault once so that AutoFill can find your accounts."
        }
        let status = AutofillStatusViewController(message: message, isWorking: false)
        status.title = "PassGen AutoFill"
        status.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.extensionContext.completeExtensionConfigurationRequest()
        })
        show(status)
    }

    // MARK: Screens

    private func showList(kind: AutofillCredentialKind, serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        passgenAutofillLog.notice("TRACE showList")
        let list = AutofillCredentialListViewController(
            metadata: PassGenAutofillContainer.loadMetadata()?.credentials ?? [],
            kind: kind,
            requestedHosts: serviceIdentifiers.map { PassGenDomain.host(from: $0.identifier) ?? $0.identifier }
        )
        list.onSelect = { [weak self] item in
            self?.unlock(Selection(item: item, kind: kind, cameFromList: true))
        }
        list.navigationItem.leftBarButtonItem = makeCancelButton()
        show(list)
    }

    private func prepareDirectFill(
        recordIdentifier: String?,
        serviceIdentifier: ASCredentialServiceIdentifier,
        kind: AutofillCredentialKind
    ) {
        let entryID = AutofillCredentialMetadata.entryID(fromRecordIdentifier: recordIdentifier ?? "")
        guard let item = PassGenAutofillContainer.loadMetadata()?.credentials.first(where: {
            $0.id == entryID && $0.supports(kind)
        }) else {
            // The suggestion is older than the vault. The list still lets the person pick an account.
            showList(kind: kind, serviceIdentifiers: [serviceIdentifier])
            return
        }

        let status = AutofillStatusViewController(message: "Unlocking \(item.serviceName)…", isWorking: true)
        status.title = "PassGen"
        status.navigationItem.leftBarButtonItem = makeCancelButton()
        show(status)
        pendingSelection = Selection(item: item, kind: kind, cameFromList: false)
        startPendingSelection()
    }

    /// Face ID and alerts both fail before the extension is on screen, so a direct fill waits for that.
    private func startPendingSelection() {
        guard isOnScreen, let selection = pendingSelection else { return }
        pendingSelection = nil
        unlock(selection)
    }

    private func show(_ screen: UIViewController) {
        if let content {
            content.willMove(toParent: nil)
            content.view.removeFromSuperview()
            content.removeFromParent()
        }
        let navigation = UINavigationController(rootViewController: screen)
        addChild(navigation)
        navigation.view.frame = view.bounds
        navigation.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigation.view)
        navigation.didMove(toParent: self)
        content = navigation
        passgenAutofillLog.notice("TRACE show end")
    }

    private func makeCancelButton() -> UIBarButtonItem {
        UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.cancelRequest(.userCanceled)
        })
    }

    // MARK: Unlocking

    private func unlock(_ selection: Selection) {
        passgenAutofillLog.notice("TRACE unlock")
        let isTurnedOff = PassGenAutofillContainer.loadMetadata()?.biometricUnlockEnabled == false
        guard !isTurnedOff, PassGenVaultKeychain.hasMasterPassword else {
            askForMasterPassword(selection, message: messageForMissingFaceIDItem())
            return
        }

        PassGenVaultKeychain.readMasterPasswordWithBiometrics(
            prompt: "Fill your \(selection.item.serviceName) account",
            fallbackTitle: "Use Master Password"
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                passgenAutofillLog.notice("TRACE biometric \(String(describing: result.map { _ in 0 }), privacy: .public)")
                switch result {
                case .success(let password):
                    self.fill(selection, masterPassword: password, wasTyped: false)
                case .failure(.cancelled):
                    self.stop(selection)
                case .failure(.useMasterPassword):
                    self.askForMasterPassword(selection, message: "Enter your master password to fill this account.")
                case .failure(let error):
                    self.askForMasterPassword(selection, message: error.localizedDescription)
                }
            }
        }
    }

    private func messageForMissingFaceIDItem() -> String {
        if PassGenAutofillContainer.loadMetadata()?.biometricUnlockEnabled == true {
            return BiometricUnlockError.noStoredSecret.localizedDescription
        }
        return "To fill with Face ID instead, open PassGen, go to Settings, and turn on Biometric Unlock."
    }

    private func askForMasterPassword(_ selection: Selection, message: String) {
        let alert = UIAlertController(title: "Enter Master Password", message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Master password"
            field.isSecureTextEntry = true
            field.textContentType = .password
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.stop(selection)
        })
        alert.addAction(UIAlertAction(title: "Unlock", style: .default) { [weak self, weak alert] _ in
            let password = alert?.textFields?.first?.text ?? ""
            if password.isEmpty {
                self?.askForMasterPassword(selection, message: message)
            } else {
                self?.fill(selection, masterPassword: password, wasTyped: true)
            }
        })
        present(alert, animated: true)
    }

    private func fill(_ selection: Selection, masterPassword: String, wasTyped: Bool) {
        view.isUserInteractionEnabled = false
        vaultQueue.async { [weak self, reader] in
            let result = Result { try reader.unlock(password: masterPassword) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.view.isUserInteractionEnabled = true
                do {
                    let entries = try result.get()
                    if wasTyped {
                        self.restoreFaceIDItem(masterPassword)
                    }
                    guard let entry = entries.first(where: { $0.id == selection.item.id }) else {
                        throw AutofillVaultError.missingCredential
                    }
                    try self.complete(with: entry, kind: selection.kind)
                } catch AutofillVaultError.invalidPassword {
                    self.askForMasterPassword(
                        selection,
                        message: wasTyped
                            ? "That master password is incorrect. Try again."
                            : "Your master password has changed. Enter the new one once and Face ID will use it from the next time."
                    )
                } catch {
                    passgenAutofillLog.error("Credential completion failed: \(error.localizedDescription, privacy: .public)")
                    self.showError(error, selection: selection)
                }
            }
        }
    }

    /// iOS drops the Face ID item when the enrolled face changes. The correct master password puts it back,
    /// but only for someone who has Face ID turned on in PassGen.
    private func restoreFaceIDItem(_ masterPassword: String) {
        guard PassGenAutofillContainer.loadMetadata()?.biometricUnlockEnabled == true,
              PassGenVaultKeychain.isBiometryAvailable else { return }
        PassGenVaultKeychain.saveMasterPassword(masterPassword)
    }

    private func complete(with entry: AutofillVaultEntry, kind: AutofillCredentialKind) throws {
        passgenAutofillLog.notice("TRACE completing")
        switch kind {
        case .password:
            let credential = ASPasswordCredential(user: entry.username, password: entry.password)
            extensionContext.completeRequest(withSelectedCredential: credential, completionHandler: nil)
        case .oneTimeCode:
            guard #available(iOS 18.0, *),
                  let secret = entry.totpSecret,
                  let code = PassGenAutofillTOTP.currentCode(
                    secret: secret,
                    digits: entry.totpDigits ?? 6,
                    period: entry.totpPeriod ?? 30,
                    algorithm: entry.totpAlgorithm ?? "SHA1",
                    date: Date()
                  ) else {
                throw AutofillVaultError.oneTimeCodeUnavailable
            }
            extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code), completionHandler: nil)
        }
    }

    private func showError(_ error: Error, selection: Selection) {
        let alert = UIAlertController(title: "PassGen AutoFill", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.stop(selection)
        })
        present(alert, animated: true)
    }

    private func stop(_ selection: Selection) {
        if !selection.cameFromList {
            cancelRequest(.userCanceled)
        }
    }

    private func cancelRequest(_ code: ASExtensionError.Code) {
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
    }
}

/// Accounts for the current site, then all others, with search over both.
private final class AutofillCredentialListViewController: UITableViewController, UISearchResultsUpdating {
    var onSelect: ((AutofillCredentialMetadata) -> Void)?

    private let metadata: [AutofillCredentialMetadata]
    private let kind: AutofillCredentialKind
    private let requestedHosts: [String]
    private var sections = AutofillCredentialSections(suggested: [], others: [])
    private var query = ""

    init(metadata: [AutofillCredentialMetadata], kind: AutofillCredentialKind, requestedHosts: [String]) {
        self.metadata = metadata
        self.kind = kind
        self.requestedHosts = requestedHosts
        super.init(style: .insetGrouped)
        title = kind == .password ? "Passwords" : "Verification Codes"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Search accounts"
        search.searchBar.autocapitalizationType = .none
        search.searchBar.autocorrectionType = .no
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        reload()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        reload()
    }

    private func reload() {
        sections = AutofillCredentialCatalog.sections(from: metadata, kind: kind, requestedHosts: requestedHosts, query: query)
        tableView.backgroundView = sections.isEmpty ? makeEmptyLabel() : nil
        tableView.reloadData()
    }

    private func makeEmptyLabel() -> UILabel {
        let label = UILabel()
        if !query.isEmpty {
            label.text = "No accounts match “\(query)”."
        } else if metadata.isEmpty {
            label.text = "Open PassGen and unlock your vault once so that AutoFill can find your accounts."
        } else {
            label.text = kind == .password ? "No saved passwords." : "No saved verification codes."
        }
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .secondaryLabel
        return label
    }

    private func items(in section: Int) -> [AutofillCredentialMetadata] {
        section == 0 ? sections.suggested : sections.others
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items(in: section).count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !items(in: section).isEmpty else { return nil }
        guard let site = requestedHosts.first else { return "All accounts" }
        if section == 0 { return "For \(site)" }
        return sections.suggested.isEmpty && query.isEmpty ? "Nothing saved for \(site). All accounts" : "Other accounts"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "account")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "account")
        let item = items(in: indexPath.section)[indexPath.row]
        cell.textLabel?.text = item.serviceName
        cell.detailTextLabel?.text = ([item.username] + item.hosts.prefix(1)).filter { !$0.isEmpty }.joined(separator: " · ")
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = items(in: indexPath.section)[indexPath.row]
        if indexPath.section == 1, let site = requestedHosts.first {
            confirmFilling(item, on: site)
        } else {
            onSelect?(item)
        }
    }

    /// Look-alike sites are how passwords get stolen, so filling one site's account on another takes a second tap.
    private func confirmFilling(_ item: AutofillCredentialMetadata, on site: String) {
        let message = item.hosts.first.map { "This account is saved for \($0), not \(site)." }
            ?? "This account has no website. Add \(site) to it in PassGen to have it suggested here."
        let alert = UIAlertController(title: "Fill \(item.serviceName) on \(site)?", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Fill", style: .default) { [weak self] _ in
            self?.onSelect?(item)
        })
        // An active search is itself presented by this screen.
        (presentedViewController ?? self).present(alert, animated: true)
    }
}

private final class AutofillStatusViewController: UIViewController {
    private let message: String
    private let isWorking: Bool

    init(message: String, isWorking: Bool) {
        self.message = message
        self.isWorking = isWorking
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let label = UILabel()
        label.text = message
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [label])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        if isWorking {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            stack.insertArrangedSubview(spinner, at: 0)
        }
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
}

private enum PassGenAutofillTOTP {
    static func currentCode(secret: String, digits: Int, period: Int, algorithm: String, date: Date) -> String? {
        guard let key = decodeBase32(secret) else { return nil }
        let counter = UInt64(floor(date.timeIntervalSince1970 / Double(max(1, period))))
        var movingFactor = counter.bigEndian
        let message = Data(bytes: &movingFactor, count: MemoryLayout<UInt64>.size)

        let digestInfo: (algorithm: CCHmacAlgorithm, length: Int)
        switch algorithm.uppercased() {
        case "SHA256":
            digestInfo = (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
        case "SHA512":
            digestInfo = (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
        default:
            digestInfo = (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
        }

        var digest = [UInt8](repeating: 0, count: digestInfo.length)
        key.withUnsafeBytes { keyPointer in
            message.withUnsafeBytes { messagePointer in
                CCHmac(
                    digestInfo.algorithm,
                    keyPointer.baseAddress,
                    key.count,
                    messagePointer.baseAddress,
                    message.count,
                    &digest
                )
            }
        }

        guard let last = digest.last else { return nil }
        let offset = Int(last & 0x0f)
        guard offset + 3 < digest.count else { return nil }

        let binary = (UInt32(digest[offset] & 0x7f) << 24)
            | (UInt32(digest[offset + 1]) << 16)
            | (UInt32(digest[offset + 2]) << 8)
            | UInt32(digest[offset + 3])
        let normalizedDigits = max(6, min(8, digits))
        let modulo = UInt32(pow(10.0, Double(normalizedDigits)))
        let otp = binary % modulo
        return String(format: "%0*u", normalizedDigits, otp)
    }

    private static func decodeBase32(_ input: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (index, char) in alphabet.enumerated() {
            lookup[char] = UInt8(index)
        }

        let cleaned = input
            .uppercased()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")

        var buffer: UInt32 = 0
        var bitsLeft = 0
        var output = Data()

        for char in cleaned {
            guard let value = lookup[char] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bitsLeft += 5
            if bitsLeft >= 8 {
                let byte = UInt8((buffer >> UInt32(bitsLeft - 8)) & 0xff)
                output.append(byte)
                bitsLeft -= 8
            }
        }

        return output
    }
}
