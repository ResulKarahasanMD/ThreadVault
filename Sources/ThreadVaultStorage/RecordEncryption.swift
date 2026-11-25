import Foundation
import ThreadVaultCrypto

extension ConversationRecord {
    public func sealed(using crypto: VaultCryptoBox) throws -> ConversationRecord {
        var copy = self
        copy.title = try crypto.sealString(title)
        return copy
    }

    public func opened(using crypto: VaultCryptoBox) throws -> ConversationRecord {
        var copy = self
        copy.title = try crypto.openString(title)
        return copy
    }
}

extension MessageRecord {
    public func sealed(using crypto: VaultCryptoBox) throws -> MessageRecord {
        var copy = self
        copy.contentMarkdown = try crypto.sealString(contentMarkdown)
        copy.conversationTitle = try crypto.sealString(conversationTitle)
        if let rawJSON {
            copy.rawJSON = try crypto.seal(rawJSON)
        }
        return copy
    }

    public func opened(using crypto: VaultCryptoBox) throws -> MessageRecord {
        var copy = self
        copy.contentMarkdown = try crypto.openString(contentMarkdown)
        copy.conversationTitle = try crypto.openString(conversationTitle)
        if let rawJSON {
            copy.rawJSON = try crypto.open(rawJSON)
        }
        return copy
    }
}

extension ImportQuarantineRecord {
    public func sealed(using crypto: VaultCryptoBox) throws -> ImportQuarantineRecord {
        var copy = self
        copy.rawBytes = try crypto.seal(rawBytes)
        // Keep error as metadata; avoid embedding message bodies in error strings at call sites.
        return copy
    }

    public func opened(using crypto: VaultCryptoBox) throws -> ImportQuarantineRecord {
        var copy = self
        copy.rawBytes = try crypto.open(rawBytes)
        return copy
    }
}
