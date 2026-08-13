import Foundation
import Security
import TrafficInspectionCore

let fileManager = FileManager.default
let directory = fileManager.temporaryDirectory
    .appendingPathComponent("ios-momo-inspection-\(UUID().uuidString)", isDirectory: true)
try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: directory) }

let generated = try TrafficInspectionCertificateAuthority.generate(
    commonName: "ios-momo 临时集成测试 CA",
    validityDays: 1
)
guard SecCertificateCreateWithData(nil, generated.authority.certificateDER as CFData) != nil else {
    fatalError("Security.framework 无法解析临时 CA。")
}

let profile = try TrafficInspectionMobileConfiguration.make(authority: generated.authority)
let propertyList = try PropertyListSerialization.propertyList(from: profile, format: nil)

func contains(_ target: Data, in value: Any) -> Bool {
    if let data = value as? Data { return data == target }
    if let values = value as? [Any] { return values.contains { contains(target, in: $0) } }
    if let values = value as? [String: Any] {
        return values.values.contains { contains(target, in: $0) }
    }
    return false
}

guard contains(generated.authority.certificateDER, in: propertyList) else {
    fatalError("描述文件缺少公开根证书。")
}
guard !contains(generated.privateKeyDER, in: propertyList) else {
    fatalError("描述文件意外包含 CA 私钥。")
}

let profileURL = directory.appendingPathComponent("ios-momo-ca.mobileconfig")
try profile.write(to: profileURL, options: .atomic)
let attributes = try fileManager.attributesOfItem(atPath: profileURL.path)
guard (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0 else {
    fatalError("临时描述文件为空。")
}

print("临时 CA、Security.framework 解析和公开描述文件边界验证通过。")
