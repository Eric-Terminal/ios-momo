import RuntimeCore
import Foundation

public struct TunnelStartRequest: Codable, Equatable, Sendable {
    public let generation: String
    public let stack: ProxyStack
    public let prefersDirectFileDescriptor: Bool

    public init(
        generation: String,
        stack: ProxyStack,
        prefersDirectFileDescriptor: Bool = true
    ) {
        self.generation = generation
        self.stack = stack
        self.prefersDirectFileDescriptor = prefersDirectFileDescriptor
    }
}
