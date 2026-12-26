import Foundation

/// One line of a listen (the spec's `ListenLine`). A keep-alive and a type this version doesn't know are no line.
public enum ListenLine: Equatable, Sendable {
    public struct Opened: Equatable, Sendable {
        public let id: String
        public let keepEvery: TimeInterval
        public let isLive: Bool
        public let channels, refused, waiting: [String]
    }

    public struct Transmission: Equatable, Sendable {
        public let sid: String
        /// The channel's key and its name.
        public let channel, name: String
        public let at: Date
        public let isEmergency: Bool
    }

    case opened(Opened)
    case stream(Transmission)
    case audio(sid: String, seq: Int, sound: Sound)
    case end(sid: String)
    /// Something is sounding an alert: make way.
    case alert
    case status(isLive: Bool, waiting: [String])
    case close(reason: String)

    /// About a quarter of a second, mono, 8000 samples a second.
    public struct Sound: Equatable, Sendable {
        public let samples: [Float]

        /// G.711 mu-law, a byte a sample.
        public init(muLaw: Data) {
            samples = muLaw.map { byte in
                let value = ~byte
                let magnitude = ((Int(value & 0x0F) << 3) + 0x84) << Int((value & 0x70) >> 4)
                return Float(value & 0x80 == 0 ? magnitude - 0x84 : 0x84 - magnitude) / 32768
            }
        }

        /// 16-bit, little end first.
        public init(pcm16: Data) {
            samples = stride(from: pcm16.startIndex, to: pcm16.endIndex - 1, by: 2).map { at in
                Float(Int16(bitPattern: UInt16(pcm16[at]) | UInt16(pcm16[at + 1]) << 8)) / 32768
            }
        }

        public var seconds: TimeInterval { Double(samples.count) / 8000 }
    }

    private struct Wire: Decodable {
        let type: String
        var listen_id: String?, keep_every_s: Double?, live_available: Bool?
        var channels: [String]?, refused: [String]?, waiting: [String]?
        var sid: String?, channel: String?, name: String?, at: Double?, emergency: Bool?
        var seq: Int?, codec: String?, data: Data?
        var reason: String?
    }

    public init?(_ line: some StringProtocol) {
        guard !line.isEmpty, let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { return nil }
        // (an alert's `id` and `at` aren't needed: the app reads what is new as always)
        switch wire.type {
        case "listen":
            guard let id = wire.listen_id else { return nil }
            self = .opened(Opened(id: id, keepEvery: wire.keep_every_s ?? 4, isLive: wire.live_available ?? false,
                                  channels: wire.channels ?? [], refused: wire.refused ?? [], waiting: wire.waiting ?? []))
        case "stream":
            guard let sid = wire.sid, let channel = wire.channel else { return nil }
            self = .stream(Transmission(sid: sid, channel: channel, name: wire.name ?? channel,
                                        at: Date(timeIntervalSince1970: wire.at ?? 0), isEmergency: wire.emergency ?? false))
        case "audio":
            guard let sid = wire.sid, let seq = wire.seq, let data = wire.data else { return nil }
            self = .audio(sid: sid, seq: seq, sound: wire.codec == "pcm16_8k" ? Sound(pcm16: data) : Sound(muLaw: data))
        case "end":
            guard let sid = wire.sid else { return nil }
            self = .end(sid: sid)
        case "alert": self = .alert
        case "status": self = .status(isLive: wire.live_available ?? false, waiting: wire.waiting ?? [])
        case "close": self = .close(reason: wire.reason ?? "")
        default: return nil
        }
    }
}
