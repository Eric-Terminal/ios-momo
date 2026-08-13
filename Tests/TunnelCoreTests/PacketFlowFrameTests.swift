import Darwin
import Foundation
import Testing
import TunnelCore

@Test("PacketFlow IPv4 数据报保持 Darwin TUN 帧格式")
func packetFlowIPv4FrameRoundTrip() throws {
    let packet = Data([0x45, 0x00, 0x00, 0x14])
    let frame = try PacketFlowFrame(packet: packet, protocolFamily: sa_family_t(AF_INET))

    #expect(frame.encodedDatagram() == Data([0, 0, 0, UInt8(AF_INET)]) + packet)
    #expect(try PacketFlowFrame(datagram: frame.encodedDatagram()) == frame)
}

@Test("PacketFlow IPv6 数据报保持协议族")
func packetFlowIPv6FrameRoundTrip() throws {
    let packet = Data([0x60, 0x00, 0x00, 0x00])
    let frame = try PacketFlowFrame(packet: packet, protocolFamily: sa_family_t(AF_INET6))

    #expect(try PacketFlowFrame(datagram: frame.encodedDatagram()).protocolFamily == sa_family_t(AF_INET6))
}

@Test("PacketFlow 桥拒绝截断数据和未知协议族")
func packetFlowFrameValidation() {
    #expect(throws: PacketFlowFrameError.truncatedDatagram) {
        try PacketFlowFrame(datagram: Data([0, 0, 0, UInt8(AF_INET)]))
    }
    #expect(throws: PacketFlowFrameError.unsupportedProtocolFamily(1)) {
        try PacketFlowFrame(packet: Data([0x45]), protocolFamily: 1)
    }
}
