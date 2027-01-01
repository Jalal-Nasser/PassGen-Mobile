// Run on a Mac from ios/App:
//   swiftc Shared/PassGenAutofillCore.swift SharedTests/main.swift -o /tmp/passgen-tests && /tmp/passgen-tests Shared/public_suffixes.txt
import Foundation

let suffixes = PublicSuffixList(text: try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))
var failures = 0

func expect<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    if actual != expected {
        failures += 1
        print("FAIL \(name): got \(actual), expected \(expected)")
    }
}

// MARK: Reading a host

func host(_ value: String) -> String? { PassGenDomain.host(from: value, suffixes: suffixes) }
expect(host("https://www.Example.com/login?a=b"), "example.com", "url")
expect(host(" example.com "), "example.com", "bare domain")
expect(host("example.com:8443/path"), "example.com", "port")
expect(host("https://mywww.example.com"), "mywww.example.com", "www only as a prefix")
expect(host("www.com"), "www.com", "www as the name")
expect(host("https://google.com@evil.com/"), "evil.com", "user info is not the host")
expect(host("example.com."), "example.com", "trailing dot")
expect(host("https://موقع.السعودية"), "xn--4gbrim.xn--mgberp4a5d4ar", "Arabic domain")
expect(host("android://hash@com.twitter.android/"), nil, "android link")
expect(host("My bank"), nil, "free text")
expect(host(""), nil, "empty")
expect(host("https://example.com/login?next=account settings"), "example.com", "space in the query")
expect(host("example.com/my account"), "example.com", "space in the path")
expect(host("https://example.com?next=/a b"), "example.com", "query without a path")
expect(host("exam ple.com/login"), nil, "space in the host")
expect(host("https://www.example.co.uk/"), "example.co.uk", "www on co.uk")
expect(host("https://www.co.uk"), "www.co.uk", "www registered on co.uk")
expect(host("https://www.github.io"), "www.github.io", "www registered on github.io")
expect(host("www.alice.github.io"), "alice.github.io", "www below a github.io owner")
expect(PassGenDomain.host(from: "www.example.com", suffixes: PublicSuffixList(text: "")), "www.example.com", "www without the suffix list")

// MARK: Registrable domains

func site(_ host: String) -> String? { PassGenDomain.registrableDomain(of: host, suffixes: suffixes) }
expect(site("accounts.google.com"), "google.com", "subdomain")
expect(site("login.shop.com.sa"), "shop.com.sa", "com.sa")
expect(site("a.b.example.co.uk"), "example.co.uk", "co.uk")
expect(site("co.uk"), nil, "public suffix")
expect(site("alice.github.io"), "alice.github.io", "private suffix")
expect(site("x.foo.ck"), "x.foo.ck", "wildcard")
expect(site("a.www.ck"), "www.ck", "exception")
expect(site("a.b.unlisted"), "b.unlisted", "unlisted suffix")
expect(site("192.168.1.10"), nil, "IPv4")
expect(site("[::1]"), nil, "IPv6")
expect(site("localhost"), nil, "single name")

// MARK: Matching

func match(_ saved: String, _ requested: String) -> PassGenDomain.Match {
    PassGenDomain.match(saved: saved, requested: requested, suffixes: suffixes)
}
expect(match("example.com", "example.com"), .exact, "same host")
expect(match("example.com", "login.example.com"), .sameSite, "saved parent")
expect(match("login.example.com", "example.com"), .sameSite, "saved child")
expect(match("accounts.google.com", "mail.google.com"), .sameSite, "sibling hosts")
expect(match("example.com", "example.com.evil.com"), .none, "look-alike prefix")
expect(match("example.com", "notexample.com"), .none, "look-alike suffix")
expect(match("example.com", "example.co"), .none, "other ending")
expect(match("alice.github.io", "mallory.github.io"), .none, "other owner on github.io")
expect(match("shop.com.sa", "bank.com.sa"), .none, "other owner on com.sa")
expect(match("com.sa", "bank.com.sa"), .none, "public suffix saved as a website")
expect(match("github.io", "www.github.io"), .none, "www owner on github.io")
expect(match("www.co.uk", "mail.www.co.uk"), .sameSite, "below www.co.uk")
expect(match("192.168.1.10", "10.168.1.10"), .none, "other IP address")
expect(match("192.168.1.10", "192.168.1.10"), .exact, "same IP address")
expect(PassGenDomain.match(saved: "a.example.com", requested: "b.example.com", suffixes: PublicSuffixList(text: "")), .none, "missing suffix list")

// MARK: The list

func account(_ id: String, _ name: String, _ user: String, _ hosts: [String], password: Bool = true, code: Bool = false, age: Double = 0) -> AutofillCredentialMetadata {
    AutofillCredentialMetadata(
        id: id, serviceName: name, username: user, hosts: hosts,
        hasPassword: password, hasOneTimeCode: code, updatedAt: Date(timeIntervalSince1970: 1_000_000 - age)
    )
}
let accounts = [
    account("old", "Google old", "a@x.com", ["mail.google.com"], age: 50),
    account("sibling", "Google", "b@x.com", ["accounts.google.com"], code: true),
    account("bank", "Bank", "", ["bank.com.sa"]),
    account("note", "Áccess card", "user", []),
    account("codeOnly", "Code only", "u", ["google.com"], password: false, code: true)
]
func ids(_ hosts: [String], _ query: String = "", _ kind: AutofillCredentialKind = .password) -> [[String]] {
    let result = AutofillCredentialCatalog.sections(from: accounts, kind: kind, requestedHosts: hosts, query: query, suffixes: suffixes)
    return [result.suggested.map(\.id), result.others.map(\.id)]
}
expect(ids(["mail.google.com"]), [["old", "sibling"], ["note", "bank"]], "exact host before newer sibling")
expect(ids(["unknown.com"]), [[], ["note", "bank", "sibling", "old"]], "no match still lists everything")
expect(ids([]), [[], ["note", "bank", "sibling", "old"]], "no site given")
expect(ids(["mail.google.com"], "BANK sa"), [[], ["bank"]], "search by name and host")
expect(ids(["mail.google.com"], "b@x"), [["sibling"], []], "search by username")
expect(ids([], "access"), [[], ["note"]], "search ignores accents")
expect(ids(["google.com"], "", .oneTimeCode), [["codeOnly", "sibling"], []], "codes")

// MARK: Files written by 1.0.39

let decoder = JSONDecoder()
decoder.dateDecodingStrategy = .iso8601
let version1 = """
{"version":1,"updatedAt":"2026-06-03T10:00:00Z","credentials":[
{"id":"1","serviceIdentifier":"accounts.google.com","serviceIdentifierType":"domain","serviceName":"Google","username":"me","domain":"accounts.google.com","hasPassword":true,"hasOneTimeCode":false,"updatedAt":"2026-06-03T10:00:00Z"},
{"id":"2","serviceIdentifier":"not a site","serviceIdentifierType":"URL","serviceName":"Other","username":"me","hasPassword":true,"hasOneTimeCode":false,"updatedAt":"2026-06-03T10:00:00Z"}]}
"""
let payload = try decoder.decode(AutofillMetadataPayload.self, from: Data(version1.utf8))
expect(payload.credentials.map(\.hosts), [["accounts.google.com"], []], "version 1 hosts")
expect(payload.biometricUnlockEnabled, nil, "version 1 Face ID setting")

let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
let copy = try decoder.decode(AutofillMetadataPayload.self, from: encoder.encode(
    AutofillMetadataPayload(version: 2, updatedAt: Date(), credentials: accounts, biometricUnlockEnabled: true)
))
expect(copy.credentials, accounts, "version 2 round trip")

expect(AutofillCredentialMetadata.entryID(fromRecordIdentifier: "abc:totp"), "abc", "code record")
expect(AutofillCredentialMetadata.entryID(fromRecordIdentifier: "abc"), "abc", "password record")

print(failures == 0 ? "All tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
