import Foundation

// Shared by the app and the AutoFill extension. Foundation only, so ios/App/SharedTests can run it on a Mac without a simulator.

enum PassGenAutofillConstants {
    static let appGroupIdentifier = "group.com.mdeploy.passgen"
    static let metadataFileName = "autofill-metadata.json"
    static let encryptedVaultFileName = "passgen-vault.pgvault"
    static let metadataVersion = 2
}

enum AutofillCredentialKind {
    case password
    case oneTimeCode
}

/// What AutoFill knows about an entry before the vault is unlocked. Never holds a password or a TOTP secret.
struct AutofillCredentialMetadata: Codable, Hashable {
    var id: String
    var serviceName: String
    var username: String
    /// Hosts the entry belongs to. Empty when the entry has no website.
    var hosts: [String]
    var hasPassword: Bool
    var hasOneTimeCode: Bool
    var updatedAt: Date

    init(
        id: String,
        serviceName: String,
        username: String,
        hosts: [String],
        hasPassword: Bool,
        hasOneTimeCode: Bool,
        updatedAt: Date
    ) {
        self.id = id
        self.serviceName = serviceName
        self.username = username
        self.hosts = hosts
        self.hasPassword = hasPassword
        self.hasOneTimeCode = hasOneTimeCode
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, serviceName, username, hosts, hasPassword, hasOneTimeCode, updatedAt
        case domain, serviceIdentifier
    }

    /// Also reads version 1 files, which stay on disk after an app update until the vault is next unlocked.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        serviceName = try values.decode(String.self, forKey: .serviceName)
        username = try values.decode(String.self, forKey: .username)
        hasPassword = try values.decode(Bool.self, forKey: .hasPassword)
        hasOneTimeCode = try values.decode(Bool.self, forKey: .hasOneTimeCode)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        if let stored = try values.decodeIfPresent([String].self, forKey: .hosts) {
            hosts = stored
        } else {
            let legacy = try values.decodeIfPresent(String.self, forKey: .domain)
                ?? values.decodeIfPresent(String.self, forKey: .serviceIdentifier)
            hosts = legacy.flatMap { PassGenDomain.host(from: $0) }.map { [$0] } ?? []
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(serviceName, forKey: .serviceName)
        try values.encode(username, forKey: .username)
        try values.encode(hosts, forKey: .hosts)
        try values.encode(hasPassword, forKey: .hasPassword)
        try values.encode(hasOneTimeCode, forKey: .hasOneTimeCode)
        try values.encode(updatedAt, forKey: .updatedAt)
    }

    var oneTimeCodeRecordIdentifier: String {
        id + Self.oneTimeCodeSuffix
    }

    static func entryID(fromRecordIdentifier recordIdentifier: String) -> String {
        recordIdentifier.hasSuffix(oneTimeCodeSuffix)
            ? String(recordIdentifier.dropLast(oneTimeCodeSuffix.count))
            : recordIdentifier
    }

    private static let oneTimeCodeSuffix = ":totp"

    var oneTimeCodeLabel: String {
        username.isEmpty ? serviceName : "\(serviceName) (\(username))"
    }

    func supports(_ kind: AutofillCredentialKind) -> Bool {
        switch kind {
        case .password: return hasPassword
        case .oneTimeCode: return hasOneTimeCode
        }
    }
}

struct AutofillMetadataPayload: Codable {
    var version: Int
    var updatedAt: Date
    var credentials: [AutofillCredentialMetadata]
    /// The app's Face ID setting. Missing in version 1 files.
    var biometricUnlockEnabled: Bool?
}

// MARK: - Website matching

enum PassGenDomain {
    enum Match: Int, Comparable {
        case none
        /// Another host of the same site, such as accounts.example.com for example.com.
        case sameSite
        case exact

        static func < (lhs: Match, rhs: Match) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// The lowercased host of a web address or bare domain, without a leading "www." unless that is the
    /// name its owner registered, as in www.github.io.
    /// Returns nil for anything that isn't a website, such as "My bank" or android:// links.
    static func host(from rawValue: String, suffixes: PublicSuffixList? = nil) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let remainder: Substring
        if let schemeEnd = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeEnd.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            remainder = trimmed[schemeEnd.upperBound...]
        } else {
            remainder = trimmed[...]
        }

        // Only the part before the path is parsed, because iOS 15 and 16 reject a whole address when its
        // path or query has a space.
        let authority = remainder.prefix(while: { !"/?#".contains($0) })
        guard !authority.isEmpty,
              authority.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: "https://\(authority)") else { return nil }
        let parsedHost: String?
        if #available(iOS 16.0, macOS 13.0, *) {
            parsedHost = components.encodedHost
        } else {
            parsedHost = components.percentEncodedHost
        }
        guard var host = parsedHost?.lowercased(), !host.contains("%") else { return nil }

        while host.hasSuffix(".") {
            host.removeLast()
        }
        if host.hasPrefix("www.") {
            let list = suffixes ?? .bundled
            let shortHost = String(host.dropFirst(4))
            if let site = registrableDomain(of: shortHost, suffixes: list),
               site == registrableDomain(of: host, suffixes: list) {
                host = shortHost
            }
        }
        return host.isEmpty ? nil : host
    }

    /// The part of a host that one owner registered: example.co.uk for login.example.co.uk, and
    /// alice.github.io for alice.github.io. Nil for IP addresses, single names and public suffixes.
    static func registrableDomain(of host: String) -> String? {
        registrableDomain(of: host, suffixes: .bundled)
    }

    static func registrableDomain(of host: String, suffixes: PublicSuffixList) -> String? {
        guard !isIPAddress(host), !suffixes.isEmpty else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count > 1, !labels.contains("") else { return nil }
        let suffixLength = suffixes.suffixLength(of: labels)
        guard labels.count > suffixLength else { return nil }
        return labels.suffix(suffixLength + 1).joined(separator: ".")
    }

    /// Hosts match when they are equal or belong to the same registrable domain. Without the suffix list
    /// only equal hosts match, because a guess could offer one site's password to another.
    static func match(saved: String, requested: String, suffixes: PublicSuffixList = .bundled) -> Match {
        if saved == requested { return .exact }
        guard let savedSite = registrableDomain(of: saved, suffixes: suffixes),
              let requestedSite = registrableDomain(of: requested, suffixes: suffixes),
              savedSite == requestedSite else {
            return .none
        }
        return .sameSite
    }

    private static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
}

/// https://publicsuffix.org rules, so that co.uk or github.io never counts as one site.
struct PublicSuffixList {
    private let rules: Set<String>

    init(text: String) {
        rules = Set(
            text.split(whereSeparator: \.isNewline)
                .filter { !$0.hasPrefix("//") }
                .map(String.init)
        )
    }

    var isEmpty: Bool { rules.isEmpty }

    static let bundled: PublicSuffixList = {
        guard let url = Bundle.main.url(forResource: "public_suffixes", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("public_suffixes.txt is missing from the bundle")
            return PublicSuffixList(text: "")
        }
        return PublicSuffixList(text: text)
    }()

    /// Number of labels in the public suffix of a host. An unlisted suffix counts as one label.
    func suffixLength(of labels: [String]) -> Int {
        for start in labels.indices {
            let candidate = labels[start...].joined(separator: ".")
            let length = labels.count - start
            if rules.contains("!\(candidate)") { return length - 1 }
            if rules.contains(candidate) { return length }
            if length > 1, rules.contains("*." + labels[(start + 1)...].joined(separator: ".")) { return length }
        }
        return 1
    }
}

// MARK: - List shown by the extension

struct AutofillCredentialSections: Equatable {
    var suggested: [AutofillCredentialMetadata]
    var others: [AutofillCredentialMetadata]

    var isEmpty: Bool { suggested.isEmpty && others.isEmpty }
}

enum AutofillCredentialCatalog {
    static func bestMatch(
        of item: AutofillCredentialMetadata,
        requestedHosts: [String],
        suffixes: PublicSuffixList = .bundled
    ) -> PassGenDomain.Match {
        var best = PassGenDomain.Match.none
        for saved in item.hosts {
            for requested in requestedHosts {
                best = max(best, PassGenDomain.match(saved: saved, requested: requested, suffixes: suffixes))
            }
        }
        return best
    }

    /// Accounts of the requested site first, then every other account, so an account can always be found.
    static func sections(
        from metadata: [AutofillCredentialMetadata],
        kind: AutofillCredentialKind,
        requestedHosts: [String],
        query: String,
        suffixes: PublicSuffixList = .bundled
    ) -> AutofillCredentialSections {
        let terms = searchable(query).split(whereSeparator: \.isWhitespace)
        let available = metadata.filter { item in
            guard item.supports(kind) else { return false }
            guard !terms.isEmpty else { return true }
            let text = searchable(([item.serviceName, item.username] + item.hosts).joined(separator: " "))
            return terms.allSatisfy { text.contains($0) }
        }

        var suggested: [(item: AutofillCredentialMetadata, match: PassGenDomain.Match)] = []
        var others: [AutofillCredentialMetadata] = []
        for item in available {
            let match = bestMatch(of: item, requestedHosts: requestedHosts, suffixes: suffixes)
            if match == .none {
                others.append(item)
            } else {
                suggested.append((item, match))
            }
        }

        suggested.sort { lhs, rhs in
            lhs.match != rhs.match ? lhs.match > rhs.match : lhs.item.updatedAt > rhs.item.updatedAt
        }
        others.sort { lhs, rhs in
            let order = lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName)
            return order != .orderedSame ? order == .orderedAscending : lhs.username < rhs.username
        }
        return AutofillCredentialSections(suggested: suggested.map(\.item), others: others)
    }

    private static func searchable(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
