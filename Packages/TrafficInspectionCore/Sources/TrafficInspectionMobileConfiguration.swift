import Foundation

public enum TrafficInspectionMobileConfiguration {
    public static func make(authority: TrafficInspectionAuthority) throws -> Data {
        let profileUUID = UUID().uuidString
        let certificateUUID = UUID().uuidString
        let fingerprintIdentifier = authority.fingerprintSHA256
            .replacingOccurrences(of: ":", with: "")
            .lowercased()
        let certificatePayload: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": "io.ios-momo.inspection.ca.\(fingerprintIdentifier)",
            "PayloadUUID": certificateUUID,
            "PayloadDisplayName": authority.commonName,
            "PayloadCertificateFileName": "ios-momo-ca.cer",
            "PayloadContent": authority.certificateDER,
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "io.ios-momo.inspection.profile.\(fingerprintIdentifier)",
            "PayloadUUID": profileUUID,
            "PayloadDisplayName": "ios-momo HTTPS 解密证书",
            "PayloadDescription": "仅用于用户主动启用的本机 HTTPS 流量检查。",
            "PayloadOrganization": "ios-momo",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [certificatePayload],
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: profile,
            format: .xml,
            options: 0
        )
    }
}
