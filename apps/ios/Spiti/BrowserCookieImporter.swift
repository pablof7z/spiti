import CommonCrypto
import CryptoKit
import Foundation
import Observation
import OSLog
import SQLite3
import WebKit

// MARK: - Supported Chromium Browsers

enum ChromiumBrowserKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case brave
    case chrome
    case arc
    case edge
    case vivaldi

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .brave: return "Brave"
        case .chrome: return "Google Chrome"
        case .arc: return "Arc"
        case .edge: return "Microsoft Edge"
        case .vivaldi: return "Vivaldi"
        }
    }

    var keychainService: String {
        switch self {
        case .brave: return "Brave Safe Storage"
        case .chrome: return "Chrome Safe Storage"
        case .arc: return "Arc Safe Storage"
        case .edge: return "Microsoft Edge Safe Storage"
        case .vivaldi: return "Vivaldi Safe Storage"
        }
    }

    var keychainAccount: String {
        switch self {
        case .brave: return "Brave"
        case .chrome: return "Chrome"
        case .arc: return "Arc"
        case .edge: return "Microsoft Edge"
        case .vivaldi: return "Vivaldi"
        }
    }

    /// Relative path inside the user's home directory (`~`).
    var relativeUserDataPath: String {
        switch self {
        case .brave: return "Library/Application Support/BraveSoftware/Brave-Browser"
        case .chrome: return "Library/Application Support/Google/Chrome"
        case .arc: return "Library/Application Support/Arc/User Data"
        case .edge: return "Library/Application Support/Microsoft Edge"
        case .vivaldi: return "Library/Application Support/Vivaldi"
        }
    }

    func userDataDirectory(homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL {
        homeDirectory.appendingPathComponent(relativeUserDataPath, isDirectory: true)
    }

    func cookiesDatabaseURL(
        profile: String = "Default",
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) -> URL {
        userDataDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("Cookies", isDirectory: false)
    }
}

// MARK: - Domain Normalization & Matching

enum BrowserCookieDomainMatcher {
    private static let multiPartPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "com.br", "org.br", "net.br",
        "com.ar", "com.mx", "com.es",
        "co.nz", "co.za", "co.in", "co.kr",
        "com.sg", "com.hk", "com.tw",
    ]

    /// Normalizes a user-entered domain or URL (e.g. "https://mail.google.com/mail" -> "mail.google.com",
    /// ".Google.com " -> "google.com"). Returns nil if no valid host can be extracted.
    static func normalizeSiteDomain(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let hostCandidate: String
        if trimmed.contains("://"), let url = URL(string: trimmed), let host = url.host {
            hostCandidate = host
        } else if let url = URL(string: "https://\(trimmed)"), let host = url.host {
            hostCandidate = host
        } else {
            hostCandidate = trimmed
        }

        let cleaned = hostCandidate
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))

        guard !cleaned.isEmpty,
              !cleaned.contains("/"),
              !cleaned.contains(" "),
              !cleaned.contains("..") else {
            return nil
        }
        return cleaned
    }

    /// Returns the registrable site domain for a host (e.g. "mail.google.com" -> "google.com",
    /// "news.bbc.co.uk" -> "bbc.co.uk", "localhost" -> "localhost").
    static func registrableDomain(forHost rawHost: String) -> String {
        let host = rawHost
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
        guard !host.isEmpty else { return "" }

        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host }

        // Keep IPv4 addresses intact.
        if labels.count == 4, labels.allSatisfy({ Int($0) != nil }) {
            return host
        }

        let lastTwo = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
        if labels.count >= 3, multiPartPublicSuffixes.contains(lastTwo) {
            return "\(labels[labels.count - 3]).\(lastTwo)"
        }
        return lastTwo
    }

    /// Returns true if a Chromium `host_key` (e.g. ".google.com", "accounts.google.com")
    /// belongs to `siteDomain` (e.g. "google.com").
    static func cookieHost(_ cookieHost: String, matchesSiteDomain siteDomain: String) -> Bool {
        let normalizedCookie = cookieHost
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
        let normalizedSite = siteDomain
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
        guard !normalizedCookie.isEmpty, !normalizedSite.isEmpty else { return false }
        return normalizedCookie == normalizedSite || normalizedCookie.hasSuffix(".\(normalizedSite)")
    }
}

// MARK: - Chromium macOS Cookie Crypto & Mapping

enum ChromiumCookieCrypto {
    static let pbkdf2Salt = Data("saltysalt".utf8)
    static let pbkdf2Iterations: UInt32 = 1003
    static let aesKeyLength = 16
    static let aesIV = Data(repeating: 0x20, count: 16) // 16 ASCII spaces
    static let chromeToUnixEpochOffsetSeconds: Double = 11_644_473_600.0

    static func deriveKey(from password: String) -> Data? {
        let passwordData = Data(password.utf8)
        var derivedKey = Data(count: aesKeyLength)
        let status = derivedKey.withUnsafeMutableBytes { derivedBytes in
            passwordData.withUnsafeBytes { passBytes in
                pbkdf2Salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBytes.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        pbkdf2Salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        pbkdf2Iterations,
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        aesKeyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? derivedKey : nil
    }

    static func decryptAES128CBC(ciphertext: Data, key: Data) -> Data? {
        guard key.count == aesKeyLength, !ciphertext.isEmpty else { return nil }
        let outCapacity = ciphertext.count + kCCBlockSizeAES128
        var outData = Data(count: outCapacity)
        var outLength: size_t = 0

        let status = outData.withUnsafeMutableBytes { outBytes in
            ciphertext.withUnsafeBytes { cipherBytes in
                key.withUnsafeBytes { keyBytes in
                    aesIV.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress,
                            ciphertext.count,
                            outBytes.baseAddress,
                            outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        outData.count = outLength
        return outData
    }

    static func decryptCookieValue(
        encryptedValue: Data,
        plainValue: String,
        hostKey: String,
        key: Data
    ) -> String? {
        if encryptedValue.isEmpty {
            return plainValue.isEmpty ? nil : plainValue
        }

        let prefix = encryptedValue.prefix(3)
        let v10 = Data("v10".utf8)
        let v11 = Data("v11".utf8)
        let v20 = Data("v20".utf8)

        if prefix == v20 {
            // App-bound encryption (v20) is not decryptable via Safe Storage.
            return nil
        }

        if prefix != v10 && prefix != v11 {
            return String(data: encryptedValue, encoding: .utf8)
        }

        let ciphertext = encryptedValue.dropFirst(3)
        guard var plaintext = decryptAES128CBC(ciphertext: Data(ciphertext), key: key) else {
            return nil
        }

        // Chromium DB v24+ prepends SHA256(host_key) (32 bytes) to the plaintext value.
        if plaintext.count >= 32 {
            let expectedDigest = Data(SHA256.hash(data: Data(hostKey.utf8)))
            if plaintext.prefix(32) == expectedDigest {
                plaintext = Data(plaintext.dropFirst(32))
            }
        }

        if let utf8 = String(data: plaintext, encoding: .utf8) {
            return utf8
        }
        return String(data: plaintext, encoding: .isoLatin1)
    }

    static func expirationDate(fromChromeMicroseconds chromeUTC: Int64) -> Date? {
        guard chromeUTC > 0 else { return nil }
        let unixSeconds = (Double(chromeUTC) / 1_000_000.0) - chromeToUnixEpochOffsetSeconds
        guard unixSeconds.isFinite, unixSeconds > 0 else { return nil }
        return Date(timeIntervalSince1970: unixSeconds)
    }

    static func makeHTTPCookie(
        name: String,
        value: String,
        hostKey: String,
        path: String,
        expiresUTC: Int64,
        isSecure: Bool,
        isHttpOnly: Bool,
        sameSite: Int,
        now: Date = Date()
    ) -> HTTPCookie? {
        guard !name.isEmpty, !hostKey.isEmpty else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: hostKey,
            .path: path.isEmpty ? "/" : path,
            .version: 0,
        ]

        if let expiresDate = expirationDate(fromChromeMicroseconds: expiresUTC) {
            if expiresDate <= now {
                return nil
            }
            properties[.expires] = expiresDate
        }
        if isSecure {
            properties[.secure] = "TRUE"
        }
        if isHttpOnly {
            properties[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE"
        }
        switch sameSite {
        case 1:
            properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
        case 2:
            properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
        default:
            break
        }
        return HTTPCookie(properties: properties)
    }
}

// MARK: - Errors & Results

enum BrowserCookieImportError: LocalizedError, Equatable {
    case unsupportedPlatform
    case cookiesDatabaseNotFound(browser: ChromiumBrowserKind, path: String)
    case permissionDenied(browser: ChromiumBrowserKind)
    case keychainAccessDenied(browser: ChromiumBrowserKind)
    case sqliteFailure(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Importing cookies from another browser is only available on Mac."
        case .cookiesDatabaseNotFound(let browser, _):
            return "Couldn’t find \(browser.displayName)’s cookies database. Check that \(browser.displayName) is installed and the selected profile exists."
        case .permissionDenied(let browser):
            return "macOS blocked access to \(browser.displayName)’s data folder. Allow Spiti+ to access data from other apps in System Settings → Privacy & Security, then try again."
        case .keychainAccessDenied(let browser):
            return "Couldn’t read “\(browser.keychainService)” from Keychain. Approve the Keychain prompt (or choose Always Allow) and try again."
        case .sqliteFailure(let detail):
            return "Couldn’t read browser cookies (\(detail))."
        }
    }
}

struct BrowserCookieImportResult: Equatable, Sendable {
    let browser: ChromiumBrowserKind
    let siteDomain: String
    let importedCount: Int
    let skippedCount: Int
}

// MARK: - Settings Store

@MainActor
@Observable
final class BrowserCookieImportSettings {
    static let shared = BrowserCookieImportSettings()

    private enum Keys {
        static let sourceBrowser = "spiti.browserCookies.sourceBrowser"
        static let profileName = "spiti.browserCookies.profileName"
        static let autoImportDomains = "spiti.browserCookies.autoImportDomains"
    }

    private let defaults: UserDefaults

    var sourceBrowser: ChromiumBrowserKind {
        didSet {
            defaults.set(sourceBrowser.rawValue, forKey: Keys.sourceBrowser)
        }
    }

    var profileName: String {
        didSet {
            let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? "Default" : trimmed, forKey: Keys.profileName)
        }
    }

    private(set) var autoImportDomains: [String] {
        didSet {
            defaults.set(autoImportDomains, forKey: Keys.autoImportDomains)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.sourceBrowser),
           let parsed = ChromiumBrowserKind(rawValue: raw) {
            self.sourceBrowser = parsed
        } else {
            self.sourceBrowser = .brave
        }
        let savedProfile = defaults.string(forKey: Keys.profileName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.profileName = (savedProfile?.isEmpty == false) ? savedProfile! : "Default"
        let savedDomains = defaults.stringArray(forKey: Keys.autoImportDomains) ?? []
        self.autoImportDomains = Array(
            Set(savedDomains.compactMap { BrowserCookieDomainMatcher.normalizeSiteDomain($0) })
        ).sorted()
    }

    @discardableResult
    func addAutoImportDomain(_ raw: String) -> String? {
        guard let normalized = BrowserCookieDomainMatcher.normalizeSiteDomain(raw) else { return nil }
        if !autoImportDomains.contains(normalized) {
            autoImportDomains = (autoImportDomains + [normalized]).sorted()
        }
        return normalized
    }

    func removeAutoImportDomain(_ domain: String) {
        guard let normalized = BrowserCookieDomainMatcher.normalizeSiteDomain(domain) else { return }
        autoImportDomains.removeAll { $0 == normalized }
    }

    @discardableResult
    func toggleAutoImportDomain(_ raw: String) -> Bool {
        guard let normalized = BrowserCookieDomainMatcher.normalizeSiteDomain(raw) else { return false }
        if autoImportDomains.contains(normalized) {
            autoImportDomains.removeAll { $0 == normalized }
            return false
        } else {
            autoImportDomains = (autoImportDomains + [normalized]).sorted()
            return true
        }
    }

    /// Returns the matching configured auto-import domain for a navigated host, if any.
    func matchingAutoImportDomain(forHost host: String) -> String? {
        for domain in autoImportDomains {
            if BrowserCookieDomainMatcher.cookieHost(host, matchesSiteDomain: domain) {
                return domain
            }
        }
        return nil
    }

    func isAutoImportEnabled(forSiteDomain domain: String) -> Bool {
        guard let normalized = BrowserCookieDomainMatcher.normalizeSiteDomain(domain) else { return false }
        return autoImportDomains.contains(normalized)
    }

    /// Discovers profile folder names (e.g. "Default", "Profile 1") that contain a `Cookies` file.
    func availableProfiles(
        for browser: ChromiumBrowserKind,
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) -> [String] {
        let baseDir = browser.userDataDirectory(homeDirectory: homeDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ["Default"]
        }
        let found = entries.compactMap { url -> String? in
            let name = url.lastPathComponent
            let cookiesFile = url.appendingPathComponent("Cookies", isDirectory: false)
            return FileManager.default.fileExists(atPath: cookiesFile.path) ? name : nil
        }.sorted { lhs, rhs in
            if lhs == "Default" { return true }
            if rhs == "Default" { return false }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        return found.isEmpty ? ["Default"] : found
    }
}

// MARK: - SQLite Cookie Reader

struct BrowserCookieReader {
    typealias PasswordProvider = @Sendable (_ service: String, _ account: String) -> String?

    private static let keyCacheLock = NSLock()
    private static var cachedDerivedKeys: [String: Data] = [:]

    static func clearKeyCache() {
        keyCacheLock.lock()
        cachedDerivedKeys.removeAll()
        keyCacheLock.unlock()
    }

    private static func derivedKey(
        for browser: ChromiumBrowserKind,
        passwordProvider: PasswordProvider,
        useCache: Bool
    ) throws -> Data {
        let cacheKey = "\(browser.keychainService)\u{0}\(browser.keychainAccount)"
        if useCache {
            keyCacheLock.lock()
            let existing = cachedDerivedKeys[cacheKey]
            keyCacheLock.unlock()
            if let existing { return existing }
        }

        guard let password = passwordProvider(browser.keychainService, browser.keychainAccount),
              let derived = ChromiumCookieCrypto.deriveKey(from: password) else {
            throw BrowserCookieImportError.keychainAccessDenied(browser: browser)
        }

        if useCache {
            keyCacheLock.lock()
            cachedDerivedKeys[cacheKey] = derived
            keyCacheLock.unlock()
        }
        return derived
    }

    /// Reads and decrypts cookies matching `siteDomain` from a Chromium `Cookies` SQLite file.
    /// Copies the DB (+ `-wal`/`-shm` sidecars) to a temporary directory first so it can safely
    /// read while the browser is open.
    static func readCookies(
        from cookiesDBURL: URL,
        browser: ChromiumBrowserKind,
        siteDomain: String,
        passwordProvider: PasswordProvider,
        useKeyCache: Bool = true,
        now: Date = Date()
    ) throws -> (cookies: [HTTPCookie], skipped: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cookiesDBURL.path) else {
            throw BrowserCookieImportError.cookiesDatabaseNotFound(browser: browser, path: cookiesDBURL.path)
        }

        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "spiti-cookies-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempDir)
        }

        let tempDBURL = tempDir.appendingPathComponent("Cookies", isDirectory: false)
        do {
            try fm.copyItem(at: cookiesDBURL, to: tempDBURL)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: cookiesDBURL.path + suffix)
                if fm.fileExists(atPath: sidecar.path) {
                    let tempSidecar = URL(fileURLWithPath: tempDBURL.path + suffix)
                    try? fm.copyItem(at: sidecar, to: tempSidecar)
                }
            }
        } catch {
            if isPermissionError(error) {
                throw BrowserCookieImportError.permissionDenied(browser: browser)
            }
            throw BrowserCookieImportError.sqliteFailure(error.localizedDescription)
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(tempDBURL.path, &db, openFlags, nil) == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unable to open database"
            if let db { sqlite3_close(db) }
            throw BrowserCookieImportError.sqliteFailure(message)
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite
        FROM cookies
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let message = String(cString: sqlite3_errmsg(db))
            throw BrowserCookieImportError.sqliteFailure(message)
        }
        defer { sqlite3_finalize(stmt) }

        var derivedKeyCache: Data?
        var cookies: [HTTPCookie] = []
        var skipped = 0

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let hostC = sqlite3_column_text(stmt, 0),
                  let nameC = sqlite3_column_text(stmt, 1) else {
                continue
            }
            let hostKey = String(cString: hostC)
            guard BrowserCookieDomainMatcher.cookieHost(hostKey, matchesSiteDomain: siteDomain) else {
                continue
            }

            let name = String(cString: nameC)
            let plainValue = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let blobPtr = sqlite3_column_blob(stmt, 3)
            let blobLen = Int(sqlite3_column_bytes(stmt, 3))
            let encryptedData = (blobPtr != nil && blobLen > 0) ? Data(bytes: blobPtr!, count: blobLen) : Data()
            let path = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? "/"
            let expiresUTC = sqlite3_column_int64(stmt, 5)
            let isSecure = sqlite3_column_int(stmt, 6) != 0
            let isHttpOnly = sqlite3_column_int(stmt, 7) != 0
            let sameSite = Int(sqlite3_column_int(stmt, 8))

            let key: Data
            if !encryptedData.isEmpty {
                if let cached = derivedKeyCache {
                    key = cached
                } else {
                    let loaded = try derivedKey(
                        for: browser,
                        passwordProvider: passwordProvider,
                        useCache: useKeyCache
                    )
                    derivedKeyCache = loaded
                    key = loaded
                }
            } else {
                key = Data()
            }

            guard let value = ChromiumCookieCrypto.decryptCookieValue(
                encryptedValue: encryptedData,
                plainValue: plainValue,
                hostKey: hostKey,
                key: key
            ) else {
                skipped += 1
                continue
            }

            if let cookie = ChromiumCookieCrypto.makeHTTPCookie(
                name: name,
                value: value,
                hostKey: hostKey,
                path: path,
                expiresUTC: expiresUTC,
                isSecure: isSecure,
                isHttpOnly: isHttpOnly,
                sameSite: sameSite,
                now: now
            ) {
                cookies.append(cookie)
            }
        }

        return (cookies, skipped)
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EPERM) || nsError.code == Int(EACCES)) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }
}

// MARK: - Coordinator (Injection & Session Deduplication)

@MainActor
final class BrowserCookieSyncCoordinator {
    static let shared = BrowserCookieSyncCoordinator()
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "BrowserCookieSync")

    private let settings: BrowserCookieImportSettings
    private let cookieStore: WKHTTPCookieStore
    private let cookiesDBURLProvider: (ChromiumBrowserKind, String) -> URL
    private let passwordProviderFactory: () -> BrowserCookieReader.PasswordProvider
    private let useKeyCache: Bool

    private var syncedDomainsThisSession: Set<String> = []
    private var inFlightTasks: [String: Task<BrowserCookieImportResult, Error>] = [:]

    init(
        settings: BrowserCookieImportSettings = .shared,
        cookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore,
        cookiesDBURLProvider: @escaping (ChromiumBrowserKind, String) -> URL = { browser, profile in
            browser.cookiesDatabaseURL(profile: profile)
        },
        passwordProviderFactory: (() -> BrowserCookieReader.PasswordProvider)? = nil,
        useKeyCache: Bool = true
    ) {
        self.settings = settings
        self.cookieStore = cookieStore
        self.cookiesDBURLProvider = cookiesDBURLProvider
        self.useKeyCache = useKeyCache
        if let passwordProviderFactory {
            self.passwordProviderFactory = passwordProviderFactory
        } else {
            self.passwordProviderFactory = {
                #if targetEnvironment(macCatalyst)
                let bridgeInstance = SpitiMacBridgeLoader.shared.ensureLoaded()
                return { service, account in
                    SpitiMacBridgeLoader.genericPassword(
                        bridgeInstance: bridgeInstance,
                        service: service,
                        account: account
                    )
                }
                #else
                return { _, _ in nil }
                #endif
            }
        }
    }

    /// Synchronous fast-path check used in `WKNavigationDelegate` so non-selected or already-synced
    /// sites pay zero async overhead.
    func autoImportDomainIfNeeded(for url: URL) -> String? {
        #if targetEnvironment(macCatalyst)
        guard let host = url.host, !host.isEmpty else { return nil }
        guard let domain = settings.matchingAutoImportDomain(forHost: host) else { return nil }
        guard !syncedDomainsThisSession.contains(domain) else { return nil }
        return domain
        #else
        return nil
        #endif
    }

    func resetSessionCache() {
        syncedDomainsThisSession.removeAll()
        inFlightTasks.values.forEach { $0.cancel() }
        inFlightTasks.removeAll()
    }

    func autoImportIfNeeded(for url: URL) async {
        guard let domain = autoImportDomainIfNeeded(for: url) else { return }
        do {
            let result = try await importCookies(forSiteDomain: domain, force: false)
            Self.logger.info(
                "Auto-imported \(result.importedCount, privacy: .public) cookies for \(domain, privacy: .public) from \(result.browser.displayName, privacy: .public)"
            )
        } catch {
            // Mark attempted so we don't repeatedly re-trigger Keychain/TCC prompts on every click.
            syncedDomainsThisSession.insert(domain)
            Self.logger.warning(
                "Auto-import skipped for \(domain, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    @discardableResult
    func importCookies(forSiteDomain rawDomain: String, force: Bool = true) async throws -> BrowserCookieImportResult {
        guard let domain = BrowserCookieDomainMatcher.normalizeSiteDomain(rawDomain) else {
            return BrowserCookieImportResult(
                browser: settings.sourceBrowser,
                siteDomain: rawDomain,
                importedCount: 0,
                skippedCount: 0
            )
        }

        if !force, syncedDomainsThisSession.contains(domain) {
            return BrowserCookieImportResult(
                browser: settings.sourceBrowser,
                siteDomain: domain,
                importedCount: 0,
                skippedCount: 0
            )
        }

        if let existing = inFlightTasks[domain] {
            return try await existing.value
        }

        let browser = settings.sourceBrowser
        let profile = settings.profileName
        let dbURL = cookiesDBURLProvider(browser, profile)
        let provider = passwordProviderFactory()
        let shouldCacheKeys = useKeyCache
        let store = cookieStore

        let task = Task<BrowserCookieImportResult, Error> {
            let (cookies, skipped) = try await Task.detached(priority: .userInitiated) {
                try BrowserCookieReader.readCookies(
                    from: dbURL,
                    browser: browser,
                    siteDomain: domain,
                    passwordProvider: provider,
                    useKeyCache: shouldCacheKeys
                )
            }.value

            for cookie in cookies {
                await store.setCookie(cookie)
            }

            return BrowserCookieImportResult(
                browser: browser,
                siteDomain: domain,
                importedCount: cookies.count,
                skippedCount: skipped
            )
        }

        inFlightTasks[domain] = task
        defer { inFlightTasks.removeValue(forKey: domain) }

        let result = try await task.value
        syncedDomainsThisSession.insert(domain)
        return result
    }
}
