import Foundation
import CryptoKit

public enum PackageIntegrityError: Error {
    case digestMismatch, invalidKey, signatureMismatch
}

/// Generic primitives. The caller must obtain the expected digest and signer key from
/// an independently trusted source; a key advertised by an untrusted index is not proof
/// of publisher identity. Vendor-specific canonical signing rules are not assumed.
public enum PackageIntegrity {
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func verifyHash(_ data: Data, expected: String) throws {
        guard sha256(data) == expected.lowercased() else { throw PackageIntegrityError.digestMismatch }
    }
    public static func verifyP256(signedBytes: Data, rawSignature: Data, pinnedX963Key: Data) throws {
        guard let key = try? P256.Signing.PublicKey(x963Representation: pinnedX963Key) else { throw PackageIntegrityError.invalidKey }
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: rawSignature),
              key.isValidSignature(signature, for: signedBytes) else { throw PackageIntegrityError.signatureMismatch }
    }
}
