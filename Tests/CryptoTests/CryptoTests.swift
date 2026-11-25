import CryptoKit
import Foundation
import Testing
import ThreadVaultCrypto

@Suite("CryptoTests")
struct CryptoTests {
    @Test("AES-GCM round-trips strings and data")
    func roundTrip() throws {
        let box = VaultCryptoBox.ephemeral()
        let sealed = try box.sealString("secret message body")
        #expect(sealed.hasPrefix(VaultCryptoBox.stringPrefix))
        #expect(!sealed.contains("secret"))
        #expect(try box.openString(sealed) == "secret message body")

        let payload = Data("blob-bytes".utf8)
        let sealedData = try box.seal(payload)
        #expect(box.isSealedData(sealedData))
        #expect(try box.open(sealedData) == payload)
    }

    @Test("legacy plaintext opens without envelope")
    func legacyPlaintext() throws {
        let box = VaultCryptoBox.ephemeral()
        #expect(try box.openString("already plain") == "already plain")
        let data = Data("plain-blob".utf8)
        #expect(try box.open(data) == data)
    }

    @Test("in-memory key store is stable for a box lifetime")
    func inMemoryKey() throws {
        let raw = Data(repeating: 0x42, count: 32)
        let store = try InMemorySymmetricKeyStore(rawKeyData: raw)
        let a = try VaultCryptoBox(store: store)
        let b = try VaultCryptoBox(store: store)
        let sealed = try a.sealString("same-key")
        #expect(try b.openString(sealed) == "same-key")
    }

    @Test("wrong key fails to open")
    func wrongKey() throws {
        let a = VaultCryptoBox.ephemeral()
        let b = VaultCryptoBox.ephemeral()
        let sealed = try a.sealString("nope")
        do {
            _ = try b.openString(sealed)
            Issue.record("expected openingFailed")
        } catch let error as CryptoError {
            #expect(error == .openingFailed)
        }
    }

    @Test("algorithm constants")
    func constants() {
        #expect(ThreadVaultCrypto.algorithm == "AES-GCM")
        #expect(ThreadVaultCrypto.keySizeBits == 256)
    }
}
