import Foundation
import MihomoCore
import MihomoKit
import RuntimeCore

final class NativeMihomoBackend: MihomoCoreBackend, @unchecked Sendable {
    private static let errorBufferCapacity = 4_096

    func create(
        configDirectory: String,
        configPath: String,
        memoryLimitBytes: Int64,
        gcPercent: Int32
    ) throws -> UInt64 {
        var handle: MHCoreHandle = 0
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            configDirectory.withCString { directoryPointer in
                configPath.withCString { configPointer in
                    mh_core_create(
                        directoryPointer,
                        configPointer,
                        memoryLimitBytes,
                        gcPercent,
                        &handle,
                        errorPointer.baseAddress,
                        Int32(errorPointer.count)
                    )
                }
            }
        }
        try check(result, errorBuffer: errorBuffer)
        return handle
    }

    func start(
        handle: UInt64,
        tunnelFileDescriptor: Int32,
        stack: ProxyStack,
        dataPath: MihomoCoreDataPath,
        mtu: UInt32
    ) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_start(
                handle,
                tunnelFileDescriptor,
                nativeStack(stack),
                nativeDataPath(dataPath),
                mtu,
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func configureInspection(handle: UInt64, configuration: Data) throws {
        var errorBuffer = makeErrorBuffer()
        let result = configuration.withUnsafeBytes { configurationPointer in
            errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
                mh_core_configure_inspection(
                    handle,
                    configurationPointer.bindMemory(to: UInt8.self).baseAddress,
                    Int32(configurationPointer.count),
                    errorPointer.baseAddress,
                    Int32(errorPointer.count)
                )
            }
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func stop(handle: UInt64) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_stop(handle, errorPointer.baseAddress, Int32(errorPointer.count))
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func reload(handle: UInt64, configDirectory: String, configPath: String) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            configDirectory.withCString { directoryPointer in
                configPath.withCString { configPointer in
                    mh_core_reload(
                        handle,
                        directoryPointer,
                        configPointer,
                        errorPointer.baseAddress,
                        Int32(errorPointer.count)
                    )
                }
            }
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func destroy(handle: UInt64) {
        var errorBuffer = makeErrorBuffer()
        errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            _ = mh_core_destroy(handle, errorPointer.baseAddress, Int32(errorPointer.count))
        }
    }

    func trimMemory(handle: UInt64) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_trim_memory(handle, errorPointer.baseAddress, Int32(errorPointer.count))
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func setMemoryLimit(handle: UInt64, bytes: Int64) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_set_memory_limit(
                handle,
                bytes,
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func setInspectionPressure(
        handle: UInt64,
        level: MihomoInspectionPressure
    ) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_set_inspection_pressure(
                handle,
                nativeInspectionPressure(level),
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func clearInspectionSessions(handle: UInt64) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_clear_inspection_sessions(
                handle,
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func copyJSON(
        handle: UInt64,
        section: MihomoCoreJSONSection,
        offset: Int32,
        limit: Int32
    ) throws -> Data {
        var requiredLength: Int32 = 0
        var errorBuffer = makeErrorBuffer()
        let sizeResult = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_copy_json(
                handle,
                nativeJSONSection(section),
                offset,
                limit,
                nil,
                0,
                &requiredLength,
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        guard sizeResult == MHCoreResultBufferTooSmall, requiredLength > 0 else {
            try check(sizeResult, errorBuffer: errorBuffer)
            throw NativeMihomoError(
                resultCode: sizeResult.rawValue,
                message: "Core 没有返回有效 JSON 长度。"
            )
        }

        var bytes = [UInt8](repeating: 0, count: Int(requiredLength))
        var actualLength: Int32 = 0
        errorBuffer = makeErrorBuffer()
        let copyResult = bytes.withUnsafeMutableBufferPointer { bytePointer in
            errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
                mh_core_copy_json(
                    handle,
                    nativeJSONSection(section),
                    offset,
                    limit,
                    bytePointer.baseAddress,
                    Int32(bytePointer.count),
                    &actualLength,
                    errorPointer.baseAddress,
                    Int32(errorPointer.count)
                )
            }
        }
        try check(copyResult, errorBuffer: errorBuffer)
        guard actualLength >= 0, actualLength <= bytes.count else {
            throw NativeMihomoError(
                resultCode: copyResult.rawValue,
                message: "Core 返回的 JSON 长度越界。"
            )
        }
        return Data(bytes.prefix(Int(actualLength)))
    }

    func selectProxy(handle: UInt64, groupName: String, proxyName: String) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            groupName.withCString { groupPointer in
                proxyName.withCString { proxyPointer in
                    mh_core_select_proxy(
                        handle,
                        groupPointer,
                        proxyPointer,
                        errorPointer.baseAddress,
                        Int32(errorPointer.count)
                    )
                }
            }
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func testProxy(
        handle: UInt64,
        groupName: String,
        proxyName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws -> UInt16 {
        var delay: UInt16 = 0
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            groupName.withCString { groupPointer in
                proxyName.withCString { proxyPointer in
                    testURL.withCString { urlPointer in
                        mh_core_test_proxy(
                            handle,
                            groupPointer,
                            proxyPointer,
                            urlPointer,
                            timeoutMilliseconds,
                            &delay,
                            errorPointer.baseAddress,
                            Int32(errorPointer.count)
                        )
                    }
                }
            }
        }
        try check(result, errorBuffer: errorBuffer)
        return delay
    }

    func testProxyGroup(
        handle: UInt64,
        groupName: String,
        testURL: String,
        timeoutMilliseconds: Int32
    ) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            groupName.withCString { groupPointer in
                testURL.withCString { urlPointer in
                    mh_core_test_proxy_group(
                        handle,
                        groupPointer,
                        urlPointer,
                        timeoutMilliseconds,
                        errorPointer.baseAddress,
                        Int32(errorPointer.count)
                    )
                }
            }
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func closeConnection(handle: UInt64, connectionID: String) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            connectionID.withCString { connectionPointer in
                mh_core_close_connection(
                    handle,
                    connectionPointer,
                    errorPointer.baseAddress,
                    Int32(errorPointer.count)
                )
            }
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func closeAllConnections(handle: UInt64) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_close_all_connections(
                handle,
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    func setMode(handle: UInt64, mode: MihomoTunnelMode) throws {
        var errorBuffer = makeErrorBuffer()
        let result = errorBuffer.withUnsafeMutableBufferPointer { errorPointer in
            mh_core_set_mode(
                handle,
                nativeTunnelMode(mode),
                errorPointer.baseAddress,
                Int32(errorPointer.count)
            )
        }
        try check(result, errorBuffer: errorBuffer)
    }

    private func nativeStack(_ stack: ProxyStack) -> MHCoreStack {
        switch stack {
        case .system: MHCoreStackSystem
        case .mips: MHCoreStackMIPS
        case .mixed: MHCoreStackMixed
        case .gvisor: MHCoreStackGVisor
        }
    }

    private func nativeDataPath(_ dataPath: MihomoCoreDataPath) -> MHCoreDataPath {
        switch dataPath {
        case .directUTUN: MHCoreDataPathDirectUTUN
        case .packetFlow: MHCoreDataPathPacketFlow
        }
    }

    private func nativeTunnelMode(_ mode: MihomoTunnelMode) -> MHCoreTunnelMode {
        switch mode {
        case .global: MHCoreTunnelModeGlobal
        case .rule: MHCoreTunnelModeRule
        case .direct: MHCoreTunnelModeDirect
        }
    }

    private func nativeJSONSection(_ section: MihomoCoreJSONSection) -> MHCoreJSONSection {
        switch section {
        case .metrics: MHCoreJSONSectionMetrics
        case .proxies: MHCoreJSONSectionProxies
        case .connections: MHCoreJSONSectionConnections
        case .rules: MHCoreJSONSectionRules
        case .logs: MHCoreJSONSectionLogs
        case .ruleProviders: MHCoreJSONSectionRuleProviders
        case .inspectionSessions: MHCoreJSONSectionInspectionSessions
        case .inspectionStatus: MHCoreJSONSectionInspectionStatus
        }
    }

    private func nativeInspectionPressure(
        _ level: MihomoInspectionPressure
    ) -> MHCoreInspectionPressure {
        switch level {
        case .normal: MHCoreInspectionPressureNormal
        case .cleanup: MHCoreInspectionPressureCleanup
        case .emergency: MHCoreInspectionPressureEmergency
        case .disabled: MHCoreInspectionPressureDisabled
        }
    }

    private func makeErrorBuffer() -> [CChar] {
        [CChar](repeating: 0, count: Self.errorBufferCapacity)
    }

    private func check(_ result: MHCoreResult, errorBuffer: [CChar]) throws {
        guard result == MHCoreResultOK else {
            throw NativeMihomoError(
                resultCode: result.rawValue,
                message: errorBuffer.withUnsafeBufferPointer { pointer in
                    pointer.baseAddress.map(String.init(cString:)) ?? "mihomo Core 返回未知错误。"
                }
            )
        }
    }
}

private struct NativeMihomoError: LocalizedError {
    let resultCode: UInt32
    let message: String

    var errorDescription: String? {
        "mihomo Core 错误 \(resultCode)：\(message)"
    }
}
