import ThreadVaultDomain
import ThreadVaultAdapters

/// Import pipeline: discover → parse → validate → dedup → persist → index → checkpoint.
public enum ThreadVaultImport {
    public static let moduleReady = true
    public static let defaultBatchSize = 500
}
