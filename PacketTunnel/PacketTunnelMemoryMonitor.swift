import Dispatch
import Foundation
import MihomoKit
import RuntimeCore
import TunnelCore

final class PacketTunnelMemoryMonitor: @unchecked Sendable {
    private static let emergencyGoLimit = Int64(28 * 1_048_576)
    private static let normalGoLimit = Int64(MemoryBudget.mobileDefault.goSoftLimitBytes)

    private let lifecycle: MihomoCoreLifecycle<NativeMihomoBackend>
    private let diagnosticURL: URL
    private let stateLock = NSLock()
    private var generation: String
    private let stack: ProxyStack
    private let cancelTunnel: @Sendable (Error) -> Void
    private let queue = DispatchQueue(label: "com.ericterminal.iosclash.memory-monitor")
    private var timer: DispatchSourceTimer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var reducedSoftLimit = false

    init(
        lifecycle: MihomoCoreLifecycle<NativeMihomoBackend>,
        diagnosticURL: URL,
        generation: String,
        stack: ProxyStack,
        cancelTunnel: @escaping @Sendable (Error) -> Void
    ) {
        self.lifecycle = lifecycle
        self.diagnosticURL = diagnosticURL
        self.generation = generation
        self.stack = stack
        self.cancelTunnel = cancelTunnel
    }

    func start() {
        let pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: queue
        )
        pressureSource.setEventHandler { [self] in
            Task {
                try? await lifecycle.trimMemory()
            }
        }
        pressureSource.resume()
        self.pressureSource = pressureSource

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 5, leeway: .milliseconds(500))
        timer.setEventHandler { [self] in
            Task {
                await sample()
            }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        pressureSource?.cancel()
        pressureSource = nil
    }

    func updateGeneration(_ generation: String) {
        stateLock.withLock {
            self.generation = generation
        }
    }

    private func sample() async {
        guard let footprint = try? ProcessMemoryFootprint.current() else {
            return
        }
        switch MemoryPressurePolicy().action(for: footprint) {
        case .none:
            if reducedSoftLimit {
                try? await lifecycle.setMemoryLimit(bytes: Self.normalGoLimit)
                reducedSoftLimit = false
            }
        case .trim:
            try? await lifecycle.trimMemory()
        case .reduceSoftLimitAndTrim:
            try? await lifecycle.setMemoryLimit(bytes: Self.emergencyGoLimit)
            try? await lifecycle.trimMemory()
            reducedSoftLimit = true
        case .terminate:
            persistTerminationRecord(footprintBytes: footprint)
            cancelTunnel(PacketTunnelMemoryError.hardLimitExceeded(footprint))
        }
    }

    private func persistTerminationRecord(footprintBytes: UInt64) {
        let currentGeneration = stateLock.withLock { generation }
        let record = MemoryTerminationRecord(
            occurredAt: Date(),
            footprintBytes: footprintBytes,
            hardLimitBytes: MemoryBudget.mobileDefault.hardLimitBytes,
            generation: currentGeneration,
            stack: stack
        )
        do {
            try FileManager.default.createDirectory(
                at: diagnosticURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(record).write(to: diagnosticURL, options: .atomic)
        } catch {
            // 到达硬上限时退出优先，诊断落盘失败不能阻止系统回收扩展。
        }
    }
}

private struct MemoryTerminationRecord: Codable {
    let occurredAt: Date
    let footprintBytes: UInt64
    let hardLimitBytes: UInt64
    let generation: String
    let stack: ProxyStack
}

private enum PacketTunnelMemoryError: LocalizedError {
    case hardLimitExceeded(UInt64)

    var errorDescription: String? {
        switch self {
        case let .hardLimitExceeded(bytes):
            "Packet Tunnel 内存达到 \(bytes) 字节，已在越过 50 MiB 预算时主动停止。"
        }
    }
}
