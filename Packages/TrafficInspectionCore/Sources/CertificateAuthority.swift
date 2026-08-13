import CryptoKit
import Foundation
import Security

public enum TrafficInspectionCertificateAuthority {
    public static func generate(
        commonName: String = "ios-momo 本机流量检查 CA",
        now: Date = Date(),
        validityDays: Int = 1_825
    ) throws -> (authority: TrafficInspectionAuthority, privateKeyDER: Data) {
        let privateKey = P256.Signing.PrivateKey()
        let publicKey = privateKey.publicKey.x963Representation
        let createdAt = now
        guard let expiresAt = Calendar(identifier: .gregorian).date(
            byAdding: .day,
            value: validityDays,
            to: now
        ) else {
            throw TrafficInspectionCertificateError.invalidValidity
        }

        let signatureAlgorithm = DER.sequence(
            DER.objectIdentifier("1.2.840.10045.4.3.2")
        )
        let name = DER.sequence(
            DER.set(
                DER.sequence(
                    DER.objectIdentifier("2.5.4.3"),
                    DER.utf8String(commonName)
                )
            )
        )
        let keyIdentifier = Data(Insecure.SHA1.hash(data: publicKey))
        let extensions = DER.sequence(
            extensionValue(
                oid: "2.5.29.19",
                critical: true,
                value: DER.sequence(DER.boolean(true))
            ),
            extensionValue(
                oid: "2.5.29.15",
                critical: true,
                value: DER.bitString(Data([0x06]), unusedBits: 1)
            ),
            extensionValue(
                oid: "2.5.29.14",
                critical: false,
                value: DER.octetString(keyIdentifier)
            ),
            extensionValue(
                oid: "2.5.29.35",
                critical: false,
                value: DER.sequence(DER.implicitPrimitive(0, keyIdentifier))
            )
        )

        var serialBytes = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) })
        serialBytes[serialBytes.startIndex] &= 0x7f
        if serialBytes.allSatisfy({ $0 == 0 }) {
            serialBytes[serialBytes.index(before: serialBytes.endIndex)] = 1
        }

        let subjectPublicKeyInfo = DER.sequence(
            DER.sequence(
                DER.objectIdentifier("1.2.840.10045.2.1"),
                DER.objectIdentifier("1.2.840.10045.3.1.7")
            ),
            DER.bitString(publicKey)
        )
        let validity = DER.sequence(
            DER.generalizedTime(generalizedTime(now.addingTimeInterval(-300))),
            DER.generalizedTime(generalizedTime(expiresAt))
        )
        let tbsCertificate = DER.sequence(
            DER.explicit(0, DER.integer(2)),
            DER.positiveInteger(serialBytes),
            signatureAlgorithm,
            name,
            validity,
            name,
            subjectPublicKeyInfo,
            DER.explicit(3, extensions)
        )
        let signature = try privateKey.signature(for: tbsCertificate).derRepresentation
        let certificateDER = DER.sequence(
            tbsCertificate,
            signatureAlgorithm,
            DER.bitString(signature)
        )
        guard SecCertificateCreateWithData(nil, certificateDER as CFData) != nil else {
            throw TrafficInspectionCertificateError.invalidCertificate
        }

        let fingerprint = SHA256.hash(data: certificateDER)
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
        let privateKeyDER = DER.sequence(
            DER.integer(1),
            DER.octetString(privateKey.rawRepresentation),
            DER.explicit(0, DER.objectIdentifier("1.2.840.10045.3.1.7")),
            DER.explicit(1, DER.bitString(publicKey))
        )
        return (
            TrafficInspectionAuthority(
                commonName: commonName,
                certificateDER: certificateDER,
                fingerprintSHA256: fingerprint,
                createdAt: createdAt,
                expiresAt: expiresAt
            ),
            privateKeyDER
        )
    }

    private static func extensionValue(
        oid: String,
        critical: Bool,
        value: Data
    ) -> Data {
        if critical {
            return DER.sequence(
                DER.objectIdentifier(oid),
                DER.boolean(true),
                DER.octetString(value)
            )
        }
        return DER.sequence(DER.objectIdentifier(oid), DER.octetString(value))
    }

    private static func generalizedTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return formatter.string(from: date)
    }
}

public enum TrafficInspectionCertificateError: LocalizedError {
    case invalidCertificate
    case invalidValidity

    public var errorDescription: String? {
        switch self {
        case .invalidCertificate: "生成的流量检查根证书无法被系统解析。"
        case .invalidValidity: "无法计算流量检查根证书的有效期。"
        }
    }
}
