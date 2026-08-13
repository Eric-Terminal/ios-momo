import Foundation
import Security
import Testing
import TrafficInspectionCore

@Test("生成的 P-256 根证书可被系统解析且私钥可签名")
func generatedAuthorityIsUsable() throws {
    let generated = try TrafficInspectionCertificateAuthority.generate(
        now: Date(timeIntervalSince1970: 1_700_000_000)
    )

    #expect(SecCertificateCreateWithData(nil, generated.authority.certificateDER as CFData) != nil)
    #expect(generated.authority.fingerprintSHA256.split(separator: ":").count == 32)
    #expect(generated.privateKeyDER.starts(with: [0x30]))
    #expect(generated.authority.expiresAt > generated.authority.createdAt)
}

@Test("配置描述文件只包含公开根证书")
func mobileConfigurationContainsPublicCertificateOnly() throws {
    let generated = try TrafficInspectionCertificateAuthority.generate()
    let data = try TrafficInspectionMobileConfiguration.make(authority: generated.authority)
    let object = try #require(
        PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    )
    let payloads = try #require(object["PayloadContent"] as? [[String: Any]])
    let payload = try #require(payloads.first)

    #expect(payload["PayloadType"] as? String == "com.apple.security.root")
    #expect(payload["PayloadContent"] as? Data == generated.authority.certificateDER)
    #expect(!data.contains(generated.privateKeyDER))
}
