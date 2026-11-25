import CryptoKit
import Foundation

/// AES-GCM field/blob cipher. String envelopes use `tv1.` + base64; Data uses magic `TV1\0`.
public struct VaultCryptoBox: Sendable {
    public static let stringPrefix = "tv1."
    public static let dataMagic = Data([0x54, 0x56, 0x31, 0x00]) // TV1\0

    private let key: SymmetricKey

    public init(key: SymmetricKey) {
        self.key = key
    }

    public init(store: any SymmetricKeyStore) throws {
        self.key = try store.loadOrCreateKey()
    }

    /// Random key — for temporary databases and unit tests.
    public static func ephemeral() -> VaultCryptoBox {
        VaultCryptoBox(key: SymmetricKey(size: .bits256))
    }

    /// Keychain-backed master key for the live Application Support library.
    public static func keychainDefault() throws -> VaultCryptoBox {
        try VaultCryptoBox(store: KeychainSymmetricKeyStore())
    }

    public func sealString(_ plaintext: String) throws -> String {
        if plaintext.hasPrefix(Self.stringPrefix) {
            // Already sealed (or legacy collision). Re-seal only raw plaintext.
            // Detect by attempting open; if open works, return as-is.
            if (try? openString(plaintext)) != nil {
                return plaintext
            }
        }
        let sealed = try seal(Data(plaintext.utf8))
        return Self.stringPrefix + sealed.base64EncodedString()
    }

    public func openString(_ stored: String) throws -> String {
        guard stored.hasPrefix(Self.stringPrefix) else {
            // Legacy plaintext written before Phase 8.
            return stored
        }
        let b64 = String(stored.dropFirst(Self.stringPrefix.count))
        guard let data = Data(base64Encoded: b64) else {
            throw CryptoError.invalidEnvelope
        }
        let plain = try open(data)
        guard let string = String(data: plain, encoding: .utf8) else {
            throw CryptoError.utf8DecodingFailed
        }
        return string
    }

    public func seal(_ plaintext: Data) throws -> Data {
        if plaintext.starts(with: Self.dataMagic) {
            if (try? open(plaintext)) != nil {
                return plaintext
            }
        }
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else {
            throw CryptoError.sealingFailed
        }
        return Self.dataMagic + combined
    }

    public func open(_ stored: Data) throws -> Data {
        guard stored.starts(with: Self.dataMagic) else {
            // Legacy plaintext blob.
            return stored
        }
        let combined = stored.dropFirst(Self.dataMagic.count)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(combined))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw CryptoError.openingFailed
        }
    }

    public func isSealedString(_ value: String) -> Bool {
        value.hasPrefix(Self.stringPrefix)
    }

    public func isSealedData(_ value: Data) -> Bool {
        value.starts(with: Self.dataMagic)
    }
}
