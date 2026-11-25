/// Keychain + AES-GCM field encryption for ThreadVault at-rest data.
public enum ThreadVaultCrypto {
    public static let algorithm = "AES-GCM"
    public static let keySizeBits = 256
    public static let packageVersion = "0.10.0"
}
