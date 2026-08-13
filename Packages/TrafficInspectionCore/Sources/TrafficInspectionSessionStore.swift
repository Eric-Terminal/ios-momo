import Foundation

public struct TrafficInspectionSessionStore: Sendable {
    private let directoryURL: URL
    private let decoder: JSONDecoder

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    public func page(offset: Int = 0, limit: Int = 100) throws -> TrafficInspectionSessionsPage {
        let boundedOffset = max(0, offset)
        let boundedLimit = min(max(limit, 1), 200)
        let files = try segmentFiles().reversed()
        var total = 0
        var sessions = [TrafficInspectionSession]()
        for fileURL in files {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
            for line in lines.reversed() {
                guard let session = try? decoder.decode(
                    TrafficInspectionSession.self,
                    from: Data(line)
                ) else {
                    continue
                }
                if total >= boundedOffset, sessions.count < boundedLimit {
                    sessions.append(session)
                }
                total += 1
            }
        }
        return TrafficInspectionSessionsPage(
            total: total,
            offset: min(boundedOffset, total),
            sessions: sessions
        )
    }

    public func bodyData(relativePath: String, maximumBytes: Int = 1_048_576) throws -> Data {
        let candidate = directoryURL.appendingPathComponent(relativePath).standardizedFileURL
        let root = directoryURL.standardizedFileURL.path + "/"
        guard candidate.path.hasPrefix(root) else {
            throw TrafficInspectionSessionStoreError.pathEscapesStore
        }
        let data = try Data(contentsOf: candidate, options: .mappedIfSafe)
        guard data.count <= maximumBytes else {
            throw TrafficInspectionSessionStoreError.bodyTooLarge(data.count)
        }
        return data
    }

    private func segmentFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        .filter { $0.lastPathComponent.hasPrefix("sessions-") && $0.pathExtension == "jsonl" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

public enum TrafficInspectionSessionStoreError: LocalizedError {
    case bodyTooLarge(Int)
    case pathEscapesStore

    public var errorDescription: String? {
        switch self {
        case let .bodyTooLarge(bytes): "正文文件超过读取上限：\(bytes) 字节。"
        case .pathEscapesStore: "正文路径越过流量检查会话目录。"
        }
    }
}
