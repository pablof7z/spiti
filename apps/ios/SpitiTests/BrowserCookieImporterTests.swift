import CommonCrypto
import CryptoKit
import SQLite3
import WebKit
import XCTest
@testable import Spiti

final class BrowserCookieImporterTests: XCTestCase {
    // MARK: - Domain Normalization & Matching

    func testDomainNormalizationAndRegistrableDomain() {
        XCTAssertEqual(
            BrowserCookieDomainMatcher.normalizeSiteDomain("https://mail.google.com/mail/u/0/#inbox"),
            "mail.google.com"
        )
        XCTAssertEqual(
            BrowserCookieDomainMatcher.normalizeSiteDomain("  .Google.COM  "),
            "google.com"
        )
        XCTAssertNil(BrowserCookieDomainMatcher.normalizeSiteDomain("   "))

        XCTAssertEqual(BrowserCookieDomainMatcher.registrableDomain(forHost: "mail.google.com"), "google.com")
        XCTAssertEqual(BrowserCookieDomainMatcher.registrableDomain(forHost: "accounts.google.com"), "google.com")
        XCTAssertEqual(BrowserCookieDomainMatcher.registrableDomain(forHost: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(BrowserCookieDomainMatcher.registrableDomain(forHost: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(BrowserCookieDomainMatcher.registrableDomain(forHost: "localhost"), "localhost")
    }

    func testCookieHostMatching() {
        XCTAssertTrue(BrowserCookieDomainMatcher.cookieHost(".google.com", matchesSiteDomain: "google.com"))
        XCTAssertTrue(BrowserCookieDomainMatcher.cookieHost("google.com", matchesSiteDomain: "google.com"))
        XCTAssertTrue(BrowserCookieDomainMatcher.cookieHost("accounts.google.com", matchesSiteDomain: "google.com"))
        XCTAssertTrue(BrowserCookieDomainMatcher.cookieHost(".mail.google.com", matchesSiteDomain: "google.com"))

        XCTAssertFalse(BrowserCookieDomainMatcher.cookieHost("notgoogle.com", matchesSiteDomain: "google.com"))
        XCTAssertFalse(BrowserCookieDomainMatcher.cookieHost("google.com.evil.org", matchesSiteDomain: "google.com"))
        XCTAssertFalse(BrowserCookieDomainMatcher.cookieHost("github.com", matchesSiteDomain: "google.com"))
    }

    // MARK: - Crypto & Cookie Mapping

    func testChromiumCookieDecryptionWithAndWithoutHostHashPrefix() throws {
        let secret = "brave-test-keychain-password"
        let key = try XCTUnwrap(ChromiumCookieCrypto.deriveKey(from: secret))
        XCTAssertEqual(key.count, 16)

        // Modern Chromium DB v24+: v10 + AES-128-CBC(SHA256(host_key) + plaintext)
        let host = ".google.com"
        let hostDigest = Data(SHA256.hash(data: Data(host.utf8)))
        let v24Plaintext = hostDigest + Data("sid-value-123".utf8)
        let v24Encrypted = Data("v10".utf8) + encryptAES128CBC(plaintext: v24Plaintext, key: key)
        XCTAssertEqual(
            ChromiumCookieCrypto.decryptCookieValue(
                encryptedValue: v24Encrypted,
                plainValue: "",
                hostKey: host,
                key: key
            ),
            "sid-value-123"
        )

        // Legacy v11 without SHA256 host prefix
        let legacyEncrypted = Data("v11".utf8) + encryptAES128CBC(plaintext: Data("legacy-token".utf8), key: key)
        XCTAssertEqual(
            ChromiumCookieCrypto.decryptCookieValue(
                encryptedValue: legacyEncrypted,
                plainValue: "",
                hostKey: host,
                key: key
            ),
            "legacy-token"
        )

        // Unsupported v20 app-bound encryption is skipped cleanly
        let v20Blob = Data("v20".utf8) + Data([0x01, 0x02, 0x03, 0x04])
        XCTAssertNil(
            ChromiumCookieCrypto.decryptCookieValue(
                encryptedValue: v20Blob,
                plainValue: "",
                hostKey: host,
                key: key
            )
        )

        // Unencrypted fallback
        XCTAssertEqual(
            ChromiumCookieCrypto.decryptCookieValue(
                encryptedValue: Data(),
                plainValue: "plain-cookie",
                hostKey: host,
                key: key
            ),
            "plain-cookie"
        )
    }

    func testMakeHTTPCookiePreservesSecurityAttributesAndFiltersExpired() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let futureChromeUTC = Int64((now.timeIntervalSince1970 + 3600 + ChromiumCookieCrypto.chromeToUnixEpochOffsetSeconds) * 1_000_000)
        let pastChromeUTC = Int64((now.timeIntervalSince1970 - 3600 + ChromiumCookieCrypto.chromeToUnixEpochOffsetSeconds) * 1_000_000)

        let cookie = try XCTUnwrap(
            ChromiumCookieCrypto.makeHTTPCookie(
                name: "__Secure-1PSID",
                value: "abc123",
                hostKey: ".google.com",
                path: "/",
                expiresUTC: futureChromeUTC,
                isSecure: true,
                isHttpOnly: true,
                sameSite: 1,
                now: now
            )
        )
        XCTAssertEqual(cookie.name, "__Secure-1PSID")
        XCTAssertEqual(cookie.value, "abc123")
        XCTAssertEqual(cookie.domain, ".google.com")
        XCTAssertTrue(cookie.isSecure)
        XCTAssertTrue(cookie.isHTTPOnly)
        XCTAssertEqual(cookie.sameSitePolicy, .sameSiteLax)
        XCTAssertNotNil(cookie.expiresDate)

        // Session cookie (expiresUTC == 0)
        let sessionCookie = try XCTUnwrap(
            ChromiumCookieCrypto.makeHTTPCookie(
                name: "SESSION",
                value: "xyz",
                hostKey: "google.com",
                path: "/",
                expiresUTC: 0,
                isSecure: false,
                isHttpOnly: false,
                sameSite: 2,
                now: now
            )
        )
        XCTAssertNil(sessionCookie.expiresDate)
        XCTAssertEqual(sessionCookie.sameSitePolicy, .sameSiteStrict)

        // Expired cookie is skipped
        XCTAssertNil(
            ChromiumCookieCrypto.makeHTTPCookie(
                name: "OLD",
                value: "stale",
                hostKey: ".google.com",
                path: "/",
                expiresUTC: pastChromeUTC,
                isSecure: true,
                isHttpOnly: false,
                sameSite: 0,
                now: now
            )
        )
    }

    // MARK: - SQLite Reader & WKHTTPCookieStore Integration

    func testReadCookiesFromWALSQLiteDatabaseFiltersToSelectedSite() throws {
        let secret = "unit-test-brave-secret"
        let key = try XCTUnwrap(ChromiumCookieCrypto.deriveKey(from: secret))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let futureUTC = Int64((now.timeIntervalSince1970 + 86_400 + ChromiumCookieCrypto.chromeToUnixEpochOffsetSeconds) * 1_000_000)
        let pastUTC = Int64((now.timeIntervalSince1970 - 86_400 + ChromiumCookieCrypto.chromeToUnixEpochOffsetSeconds) * 1_000_000)

        let dbURL = try makeSyntheticCookiesDB(
            rows: [
                (".google.com", "SID", encryptChromiumV24("google-sid", host: ".google.com", key: key), "/", futureUTC, 1, 1, 1),
                ("accounts.google.com", "ACCOUNT_CHOOSER", encryptChromiumV24("acct-1", host: "accounts.google.com", key: key), "/", futureUTC, 1, 1, 2),
                (".google.com", "EXPIRED", encryptChromiumV24("old", host: ".google.com", key: key), "/", pastUTC, 1, 0, 0),
                (".google.com", "APP_BOUND", Data("v20".utf8) + Data([1, 2, 3]), "/", futureUTC, 1, 1, 0),
                (".github.com", "user_session", encryptChromiumV24("gh-secret", host: ".github.com", key: key), "/", futureUTC, 1, 1, 1),
            ]
        )
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let (cookies, skipped) = try BrowserCookieReader.readCookies(
            from: dbURL,
            browser: .brave,
            siteDomain: "google.com",
            passwordProvider: { service, account in
                XCTAssertEqual(service, "Brave Safe Storage")
                XCTAssertEqual(account, "Brave")
                return secret
            },
            useKeyCache: false,
            now: now
        )

        XCTAssertEqual(skipped, 1)
        let byName = Dictionary(uniqueKeysWithValues: cookies.map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys), ["SID", "ACCOUNT_CHOOSER"])
        XCTAssertEqual(byName["SID"]?.value, "google-sid")
        XCTAssertEqual(byName["SID"]?.isHTTPOnly, true)
        XCTAssertEqual(byName["ACCOUNT_CHOOSER"]?.value, "acct-1")
        XCTAssertEqual(byName["ACCOUNT_CHOOSER"]?.sameSitePolicy, .sameSiteStrict)
    }

    @MainActor
    func testSettingsStorePersistenceAndCoordinatorInjectsIntoWKHTTPCookieStore() async throws {
        let suiteName = "spiti.tests.browserCookies.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = BrowserCookieImportSettings(defaults: defaults)
        XCTAssertEqual(settings.sourceBrowser, .brave)
        XCTAssertEqual(settings.profileName, "Default")
        XCTAssertTrue(settings.autoImportDomains.isEmpty)

        settings.addAutoImportDomain("https://mail.google.com/mail")
        settings.addAutoImportDomain("google.com")
        XCTAssertEqual(settings.autoImportDomains, ["google.com", "mail.google.com"])
        XCTAssertEqual(settings.matchingAutoImportDomain(forHost: "docs.google.com"), "google.com")
        XCTAssertNil(settings.matchingAutoImportDomain(forHost: "github.com"))

        // Reload from same UserDefaults suite
        let reloaded = BrowserCookieImportSettings(defaults: defaults)
        XCTAssertEqual(reloaded.autoImportDomains, ["google.com", "mail.google.com"])

        // End-to-end injection into an isolated non-persistent WKHTTPCookieStore
        let secret = "coord-secret"
        let key = try XCTUnwrap(ChromiumCookieCrypto.deriveKey(from: secret))
        let futureUTC = Int64((Date().timeIntervalSince1970 + 86_400 + ChromiumCookieCrypto.chromeToUnixEpochOffsetSeconds) * 1_000_000)
        let dbURL = try makeSyntheticCookiesDB(
            rows: [
                (".google.com", "SID", encryptChromiumV24("injected-sid", host: ".google.com", key: key), "/", futureUTC, 1, 1, 1),
            ]
        )
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let dataStore = WKWebsiteDataStore.nonPersistent()
        var passwordCalls = 0
        let coordinator = BrowserCookieSyncCoordinator(
            settings: settings,
            cookieStore: dataStore.httpCookieStore,
            cookiesDBURLProvider: { _, _ in dbURL },
            passwordProviderFactory: {
                { _, _ in
                    passwordCalls += 1
                    return secret
                }
            },
            useKeyCache: false
        )

        let first = try await coordinator.importCookies(forSiteDomain: "google.com", force: false)
        XCTAssertEqual(first.importedCount, 1)
        XCTAssertEqual(passwordCalls, 1)

        let storedCookies = await dataStore.httpCookieStore.allCookies()
        let sid = try XCTUnwrap(storedCookies.first { $0.name == "SID" && $0.domain == ".google.com" })
        XCTAssertEqual(sid.value, "injected-sid")
        XCTAssertTrue(sid.isSecure)
        XCTAssertTrue(sid.isHTTPOnly)

        // Second non-forced import in same session is deduplicated
        let second = try await coordinator.importCookies(forSiteDomain: "google.com", force: false)
        XCTAssertEqual(second.importedCount, 0)
        XCTAssertEqual(passwordCalls, 1)
    }

    // MARK: - Helpers

    private func encryptAES128CBC(plaintext: Data, key: Data) -> Data {
        let outCapacity = plaintext.count + kCCBlockSizeAES128
        var outData = Data(count: outCapacity)
        var outLength: size_t = 0
        let status = outData.withUnsafeMutableBytes { outBytes in
            plaintext.withUnsafeBytes { plainBytes in
                key.withUnsafeBytes { keyBytes in
                    ChromiumCookieCrypto.aesIV.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            plainBytes.baseAddress,
                            plaintext.count,
                            outBytes.baseAddress,
                            outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        outData.count = outLength
        return outData
    }

    private func encryptChromiumV24(_ value: String, host: String, key: Data) -> Data {
        let digest = Data(SHA256.hash(data: Data(host.utf8)))
        return Data("v10".utf8) + encryptAES128CBC(plaintext: digest + Data(value.utf8), key: key)
    }

    private func makeSyntheticCookiesDB(
        rows: [(host: String, name: String, encrypted: Data, path: String, expires: Int64, secure: Int32, httpOnly: Int32, sameSite: Int32)]
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "spiti-cookie-test-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("Cookies", isDirectory: false)

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE cookies (
            host_key TEXT NOT NULL,
            name TEXT NOT NULL,
            value TEXT NOT NULL DEFAULT '',
            encrypted_value BLOB NOT NULL,
            path TEXT NOT NULL,
            expires_utc INTEGER NOT NULL,
            is_secure INTEGER NOT NULL,
            is_httponly INTEGER NOT NULL,
            samesite INTEGER NOT NULL
        );
        """
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)

        let insertSQL = """
        INSERT INTO cookies (host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite)
        VALUES (?, ?, '', ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, row.host, -1, transient)
            sqlite3_bind_text(stmt, 2, row.name, -1, transient)
            row.encrypted.withUnsafeBytes { bytes in
                sqlite3_bind_blob(stmt, 3, bytes.baseAddress, Int32(row.encrypted.count), transient)
            }
            sqlite3_bind_text(stmt, 4, row.path, -1, transient)
            sqlite3_bind_int64(stmt, 5, row.expires)
            sqlite3_bind_int(stmt, 6, row.secure)
            sqlite3_bind_int(stmt, 7, row.httpOnly)
            sqlite3_bind_int(stmt, 8, row.sameSite)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        return dbURL
    }
}
