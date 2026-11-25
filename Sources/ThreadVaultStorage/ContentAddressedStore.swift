import Foundation
import ThreadVaultCrypto
import ThreadVaultDomain

/// Content-addressed blob store: `Objects/ab/cd/<sha256>`.
/// Objects are AES-GCM sealed; the path key is the SHA-256 of plaintext.
public struct ContentAddressedStore: Sendable {
    public let rootDirectory: URL
    public let crypto: VaultCryptoBox

    public init(rootDirectory: URL, crypto: VaultCryptoBox) {
        self.rootDirectory = rootDirectory
        self.crypto = crypto
    }

    public init(paths: AppSupportPaths, crypto: VaultCryptoBox) {
        self.rootDirectory = paths.objectsDirectory
        self.crypto = crypto
    }

    public func objectURL(for hash: ContentHash) throws -> URL {
        let hex = hash.rawValue.lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else {
            throw StorageError.invalidContentHashValue(hex)
        }
        let ab = String(hex.prefix(2))
        let cd = String(hex.dropFirst(2).prefix(2))
        return rootDirectory
            .appendingPathComponent(ab, isDirectory: true)
            .appendingPathComponent(cd, isDirectory: true)
            .appendingPathComponent(hex, isDirectory: false)
    }

    /// Writes sealed bytes if absent. Returns the plaintext content hash.
    @discardableResult
    public func put(_ data: Data, fileManager: FileManager = .default) throws -> ContentHash {
        let hash = ContentHasher.hash(data)
        let url = try objectURL(for: hash)
        if fileManager.fileExists(atPath: url.path) {
            return hash
        }
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let sealed = try crypto.seal(data)
        let temp = url.appendingPathExtension("tmp-\(UUID().uuidString)")
        try sealed.write(to: temp, options: .atomic)
        do {
            try fileManager.moveItem(at: temp, to: url)
        } catch {
            try? fileManager.removeItem(at: temp)
            if fileManager.fileExists(atPath: url.path) {
                return hash
            }
            throw error
        }
        return hash
    }

    public func data(for hash: ContentHash, fileManager: FileManager = .default) throws -> Data? {
        let url = try objectURL(for: hash)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let stored = try Data(contentsOf: url)
        return try crypto.open(stored)
    }

    public func contains(_ hash: ContentHash, fileManager: FileManager = .default) throws -> Bool {
        let url = try objectURL(for: hash)
        return fileManager.fileExists(atPath: url.path)
    }
}
