import Foundation

enum DER {
    static func sequence(_ values: Data...) -> Data { tagged(0x30, values.reduce(Data(), +)) }
    static func set(_ values: Data...) -> Data { tagged(0x31, values.reduce(Data(), +)) }
    static func integer(_ value: UInt8) -> Data { tagged(0x02, Data([value])) }

    static func positiveInteger(_ bytes: Data) -> Data {
        var normalized = bytes.drop(while: { $0 == 0 })
        if normalized.isEmpty { normalized = Data([0]) }
        var content = Data(normalized)
        if content.first.map({ $0 & 0x80 != 0 }) == true {
            content.insert(0, at: 0)
        }
        return tagged(0x02, content)
    }

    static func boolean(_ value: Bool) -> Data { tagged(0x01, Data([value ? 0xff : 0x00])) }
    static func octetString(_ value: Data) -> Data { tagged(0x04, value) }
    static func utf8String(_ value: String) -> Data { tagged(0x0c, Data(value.utf8)) }
    static func generalizedTime(_ value: String) -> Data { tagged(0x18, Data(value.utf8)) }

    static func bitString(_ value: Data, unusedBits: UInt8 = 0) -> Data {
        tagged(0x03, Data([unusedBits]) + value)
    }

    static func explicit(_ number: UInt8, _ value: Data) -> Data {
        tagged(0xa0 | number, value)
    }

    static func implicitPrimitive(_ number: UInt8, _ value: Data) -> Data {
        tagged(0x80 | number, value)
    }

    static func objectIdentifier(_ dotted: String) -> Data {
        let components = dotted.split(separator: ".").compactMap { UInt64($0) }
        precondition(components.count >= 2)
        var bytes = Data([UInt8(components[0] * 40 + components[1])])
        for component in components.dropFirst(2) {
            var encoded = [UInt8(component & 0x7f)]
            var remaining = component >> 7
            while remaining > 0 {
                encoded.insert(UInt8(remaining & 0x7f) | 0x80, at: 0)
                remaining >>= 7
            }
            bytes.append(contentsOf: encoded)
        }
        return tagged(0x06, bytes)
    }

    static func tagged(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + length(content.count) + content
    }

    private static func length(_ count: Int) -> Data {
        if count < 128 { return Data([UInt8(count)]) }
        var value = count
        var bytes = [UInt8]()
        while value > 0 {
            bytes.insert(UInt8(value & 0xff), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}

private extension Data {
    static func + (lhs: Data, rhs: Data) -> Data {
        var value = lhs
        value.append(rhs)
        return value
    }
}
