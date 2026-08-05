import Foundation

/// Incremental newline-delimited JSON decoder used by the App Server
/// connection. A JSON message may arrive in any number of pipe reads.
public struct CodexNDJSONDecoder {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [[String: Any]] {
        buffer.append(data)
        var messages: [[String: Any]] = []

        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(line)),
                  let message = object as? [String: Any] else {
                continue
            }
            messages.append(message)
        }
        return messages
    }

    public var hasPartialFrame: Bool {
        !buffer.isEmpty
    }
}
