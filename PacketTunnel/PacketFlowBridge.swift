import Darwin
import Foundation
import NetworkExtension
import TunnelCore

struct PacketFlowBridgeSnapshot: Sendable {
    let packetsToCore: UInt64
    let packetsToFlow: UInt64
    let droppedToCore: UInt64
    let droppedToFlow: UInt64
}

/// 在无法安全取得 utun fd 时，用有界数据报队列连接公开 PacketFlow 与 sing-tun。
final class PacketFlowBridge: @unchecked Sendable {
    private static let socketBufferBytes: Int32 = 256 * 1_024
    private static let maximumPacketsPerDrain = 32
    private static let maximumDatagramBytes = 65_535 + PacketFlowFrame.headerLength

    private let stateLock = NSLock()
    private let outputQueue = DispatchQueue(label: "io.clashverge.packet-flow-bridge")
    private var flowFileDescriptor: Int32
    private var coreFileDescriptor: Int32
    private var readSource: DispatchSourceRead?
    private weak var packetFlow: NEPacketTunnelFlow?
    private var running = false
    private var packetsToCore: UInt64 = 0
    private var packetsToFlow: UInt64 = 0
    private var droppedToCore: UInt64 = 0
    private var droppedToFlow: UInt64 = 0

    init() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
            throw PacketFlowBridgeError.systemCall("socketpair", errno)
        }
        do {
            try Self.configure(descriptors[0])
            try Self.configure(descriptors[1])
        } catch {
            close(descriptors[0])
            close(descriptors[1])
            throw error
        }
        flowFileDescriptor = descriptors[0]
        coreFileDescriptor = descriptors[1]
    }

    deinit {
        stop()
    }

    var tunnelFileDescriptor: Int32 {
        stateLock.withLock { coreFileDescriptor }
    }

    func start(packetFlow: NEPacketTunnelFlow) throws {
        let descriptor = stateLock.withLock { () -> Int32 in
            guard !running else { return -1 }
            running = true
            self.packetFlow = packetFlow
            return flowFileDescriptor
        }
        guard descriptor >= 0 else {
            throw PacketFlowBridgeError.invalidState
        }

        let source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: outputQueue
        )
        source.setEventHandler { [weak self] in
            self?.drainCorePackets()
        }
        stateLock.withLock {
            readSource = source
        }
        source.resume()
        readNextBatch()
    }

    /// Core 在 `mh_core_start` 内完成 dup 后，桥不再保留传入端，避免所有权含混。
    func releaseCoreFileDescriptor() {
        let descriptor = stateLock.withLock { () -> Int32 in
            let descriptor = coreFileDescriptor
            coreFileDescriptor = -1
            return descriptor
        }
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    func stop() {
        let resources = stateLock.withLock { () -> (DispatchSourceRead?, Int32, Int32) in
            guard running || flowFileDescriptor >= 0 || coreFileDescriptor >= 0 else {
                return (nil, -1, -1)
            }
            running = false
            packetFlow = nil
            let source = readSource
            readSource = nil
            let flowDescriptor = flowFileDescriptor
            let coreDescriptor = coreFileDescriptor
            flowFileDescriptor = -1
            coreFileDescriptor = -1
            return (source, flowDescriptor, coreDescriptor)
        }
        resources.0?.cancel()
        if resources.1 >= 0 {
            close(resources.1)
        }
        if resources.2 >= 0 {
            close(resources.2)
        }
    }

    func snapshot() -> PacketFlowBridgeSnapshot {
        stateLock.withLock {
            PacketFlowBridgeSnapshot(
                packetsToCore: packetsToCore,
                packetsToFlow: packetsToFlow,
                droppedToCore: droppedToCore,
                droppedToFlow: droppedToFlow
            )
        }
    }

    private func readNextBatch() {
        let flow = stateLock.withLock { running ? packetFlow : nil }
        flow?.readPacketObjects { [weak self] packets in
            guard let self else { return }
            forwardToCore(packets)
            readNextBatch()
        }
    }

    private func forwardToCore(_ packets: [NEPacket]) {
        guard let descriptor = activeFlowFileDescriptor() else { return }
        for packet in packets {
            let family = packet.protocolFamily
            guard family == sa_family_t(AF_INET) || family == sa_family_t(AF_INET6),
                  !packet.data.isEmpty
            else {
                increment(\.droppedToCore)
                continue
            }

            var networkFamily = UInt32(family).bigEndian
            let written = packet.data.withUnsafeBytes { packetBytes in
                withUnsafeBytes(of: &networkFamily) { familyBytes in
                    var vectors = [
                        iovec(
                            iov_base: UnsafeMutableRawPointer(mutating: familyBytes.baseAddress),
                            iov_len: familyBytes.count
                        ),
                        iovec(
                            iov_base: UnsafeMutableRawPointer(mutating: packetBytes.baseAddress),
                            iov_len: packetBytes.count
                        ),
                    ]
                    return writev(descriptor, &vectors, Int32(vectors.count))
                }
            }
            if written == packet.data.count + PacketFlowFrame.headerLength {
                increment(\.packetsToCore)
            } else {
                // 非阻塞 socket 满载时直接丢包，让 TCP/QUIC 自身处理拥塞，队列不会拖垮扩展内存。
                increment(\.droppedToCore)
            }
        }
    }

    private func drainCorePackets() {
        guard let descriptor = activeFlowFileDescriptor() else { return }
        var packets = [NEPacket]()
        packets.reserveCapacity(Self.maximumPacketsPerDrain)
        var buffer = [UInt8](repeating: 0, count: Self.maximumDatagramBytes)

        for _ in 0 ..< Self.maximumPacketsPerDrain {
            let byteCount = recv(descriptor, &buffer, buffer.count, MSG_DONTWAIT)
            if byteCount < 0 {
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    increment(\.droppedToFlow)
                }
                break
            }
            if byteCount == 0 {
                break
            }
            do {
                let frame = try PacketFlowFrame(datagram: Data(buffer.prefix(byteCount)))
                packets.append(
                    NEPacket(data: frame.packet, protocolFamily: frame.protocolFamily)
                )
            } catch {
                increment(\.droppedToFlow)
            }
        }

        guard !packets.isEmpty else { return }
        guard let flow = stateLock.withLock({ running ? packetFlow : nil }),
              flow.writePacketObjects(packets)
        else {
            increment(\.droppedToFlow, by: UInt64(packets.count))
            return
        }
        increment(\.packetsToFlow, by: UInt64(packets.count))
    }

    private func activeFlowFileDescriptor() -> Int32? {
        stateLock.withLock {
            running && flowFileDescriptor >= 0 ? flowFileDescriptor : nil
        }
    }

    private func increment(
        _ keyPath: ReferenceWritableKeyPath<PacketFlowBridge, UInt64>,
        by amount: UInt64 = 1
    ) {
        stateLock.withLock {
            self[keyPath: keyPath] &+= amount
        }
    }

    private static func configure(_ descriptor: Int32) throws {
        let currentFlags = fcntl(descriptor, F_GETFL)
        guard currentFlags >= 0,
              fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK) == 0
        else {
            throw PacketFlowBridgeError.systemCall("fcntl", errno)
        }
        var bufferBytes = socketBufferBytes
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_RCVBUF,
            &bufferBytes,
            socklen_t(MemoryLayout.size(ofValue: bufferBytes))
        ) == 0,
            setsockopt(
                descriptor,
                SOL_SOCKET,
                SO_SNDBUF,
                &bufferBytes,
                socklen_t(MemoryLayout.size(ofValue: bufferBytes))
            ) == 0
        else {
            throw PacketFlowBridgeError.systemCall("setsockopt", errno)
        }
    }
}

private enum PacketFlowBridgeError: LocalizedError {
    case invalidState
    case systemCall(String, Int32)

    var errorDescription: String? {
        switch self {
        case .invalidState:
            "PacketFlow 桥接器已启动或已经关闭。"
        case let .systemCall(name, code):
            "PacketFlow 桥接初始化失败（\(name)，errno=\(code)）。"
        }
    }
}
