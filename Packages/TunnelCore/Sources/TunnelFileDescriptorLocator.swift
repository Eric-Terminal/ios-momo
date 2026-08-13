import Darwin
import Foundation

public struct TunnelFileDescriptorLocator: Sendable {
    public typealias InterfaceNameProvider = @Sendable (Int32) -> String?

    private let interfaceNameProvider: InterfaceNameProvider
    private let isOpenProvider: @Sendable (Int32) -> Bool

    public init() {
        interfaceNameProvider = Self.utunInterfaceName
        isOpenProvider = { fcntl($0, F_GETFD) != -1 }
    }

    public init(interfaceNameProvider: @escaping InterfaceNameProvider) {
        self.interfaceNameProvider = interfaceNameProvider
        isOpenProvider = { _ in true }
    }

    public func locate(
        preferredFileDescriptor: Int32?,
        candidates: Range<Int32>
    ) throws -> Int32 {
        if let preferredFileDescriptor,
           isUTUN(preferredFileDescriptor)
        {
            return preferredFileDescriptor
        }

        let matches = candidates.filter(isUTUN)
        guard let match = matches.first else {
            throw TunnelFileDescriptorError.notFound
        }
        guard matches.count == 1 else {
            throw TunnelFileDescriptorError.ambiguous(matches)
        }
        return match
    }

    public func isUTUN(_ fileDescriptor: Int32) -> Bool {
        guard fileDescriptor >= 0,
              isOpenProvider(fileDescriptor),
              let interfaceName = interfaceNameProvider(fileDescriptor)
        else {
            return false
        }
        return interfaceName.hasPrefix("utun")
    }

    private static func utunInterfaceName(fileDescriptor: Int32) -> String? {
        // 这两个 Darwin 控制套接字常量没有出现在 iOS Swift 模块中，但属于 utun ABI。
        let systemControlProtocol: Int32 = 2
        let interfaceNameOption: Int32 = 2
        var name = [CChar](repeating: 0, count: 64)
        var length = socklen_t(name.count)
        let result = name.withUnsafeMutableBufferPointer { buffer in
            getsockopt(
                fileDescriptor,
                systemControlProtocol,
                interfaceNameOption,
                buffer.baseAddress,
                &length
            )
        }
        guard result == 0 else {
            return nil
        }
        let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum TunnelFileDescriptorError: LocalizedError, Equatable {
    case notFound
    case ambiguous([Int32])

    public var errorDescription: String? {
        switch self {
        case .notFound:
            "没有找到当前 Packet Tunnel 的 utun 文件描述符。"
        case let .ambiguous(fileDescriptors):
            "发现多个 utun 文件描述符，无法安全选择：\(fileDescriptors)"
        }
    }
}
