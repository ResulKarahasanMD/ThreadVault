import ThreadVaultDomain

/// GRDB persistence layer for ThreadVault.
public enum ThreadVaultStorage {
    /// Logical schema generation — bumped when a new migrator identifier is added.
    public static let schemaVersion = 5
}
