import Foundation

/// One line of a listen (the spec's `ListenLine`). A keep-alive and a type this version doesn't know are no line.
public enum ListenLine: Equatable, Sendable {
    public struct Opened: Equatable, Sendable {
        public let id: String
        public let keepEvery: TimeInterval
        public let isLive: Bool
        public let channels, refused, waiting: [String]
        /// The hub's clock as it opened.
        var serverTime: TimeInterval? = nil
    }

    /// A finished transmission that wasn't heard live, to be fetched and played.
    public struct Recording: Equatable, Sendable {
        /// The channel's key and its name.
        public let channel, name: String
        public let id: String
        public let at: Date
        /// How long it is (0: not known), and how much of it was already sent live.
        public let length, from: TimeInterval
        public let isEmergency: Bool
        /// Who said it, as the radio rows name them: the final word on it. Nil: not known.
        var unit: String? = nil
    }

    public struct Transmission: Equatable, Sendable {
        public let sid: String
        /// The channel's key and its name.
        public let channel, name: String
        public let at: Date
        public let isEmergency: Bool
        /// Played from its recording, not live.
        var isRecording = false
        /// Who said it, of a recording; live, `talker` lines say.
        var unit: String? = nil
        /// This much of its start was left out because nothing was said in it: its first sound is that far into it.
        var quiet: TimeInterval = 0
    }

    /// Who is being paged on a paging channel, as far as the tones have said (the hub's `page` line).
    public struct Page: Equatable, Sendable {
        public struct Department: Equatable, Sendable, Decodable {
            public let name: String
            public let ours: Bool

            public init(name: String, ours: Bool = false) { (self.name, self.ours) = (name, ours) }
        }

        public let id: String
        /// The channel's key.
        public let channel: String
        /// Ours first, then as they were heard.
        public let departments: [Department]

        public var isOurs: Bool { departments.contains(where: \.ours) }
        /// All of them, as they are shown and said.
        public var words: String { "Paging: " + departments.map(\.name).joined(separator: ", ") }

        public init(id: String, channel: String, departments: [Department]) {
            (self.id, self.channel) = (id, channel)
            self.departments = departments.filter(\.ours) + departments.filter { !$0.ours }
        }
    }

    case opened(Opened)
    case page(Page)
    case pageEnded(id: String)
    case stream(Transmission)
    /// Who is talking on a stream, from `at` on (the clock of its transmission's `at`). Several may follow each other.
    case talker(sid: String, unit: String, at: Date)
    /// `at`: when its first sample was said, by the clock of its transmission's `at`. `seq` only counts: it is no position.
    case audio(sid: String, seq: Int, sound: Sound, at: Date? = nil)
    /// `clips`: the recordings it became, by id, and how many seconds into it each begins (may be before it).
    case end(sid: String, clips: [String: TimeInterval] = [:])
    /// Something is sounding an alert: make way.
    case alert
    case recording(Recording)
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

        init(samples: [Float]) { self.samples = samples }

        /// A recording's WAV file (mu-law or 16-bit, mono, 8000 a second), in pieces as live sound comes. Nil: not one.
        public static func pieces(wav: Data) -> [Sound]? {
            let bytes = [UInt8](wav)
            func word(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
            func name(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
            guard bytes.count >= 12, name(0) == "RIFF", name(8) == "WAVE" else { return nil }
            var at = 12, format = 0, sound: Sound?
            while at + 8 <= bytes.count {
                let size = word(at + 4, 4), start = at + 8, end = min(start + size, bytes.count)
                if name(at) == "fmt ", end - start >= 16 {
                    guard word(start + 2, 2) == 1, word(start + 4, 4) == 8000 else { return nil }
                    format = word(start, 2)
                } else if name(at) == "data" {
                    let data = Data(bytes[start..<end])
                    if format == 7 { sound = Sound(muLaw: data) } else if format == 1 { sound = Sound(pcm16: data) }
                }
                at = start + size + size % 2
            }
            guard let all = sound?.samples, !all.isEmpty else { return nil }
            return stride(from: 0, to: all.count, by: 2000).map { Sound(samples: Array(all[$0..<min($0 + 2000, all.count)])) }
        }
    }

    private struct Clip: Decodable {
        var id: String?, offset_s: Double?
    }

    private struct Wire: Decodable {
        let type: String
        var listen_id: String?, keep_every_s: Double?, live_available: Bool?
        var channels: [String]?, refused: [String]?, waiting: [String]?
        var sid: String?, channel: String?, name: String?, at: Double?, emergency: Bool?
        var seq: Int?, codec: String?, data: Data?, t0: Double?
        var clips: [Clip]?
        var reason: String?
        var departments: [Page.Department]?, ended: Bool?
        var server_time: Double?, id: String?, dur_s: Double?, from_s: Double?, unit: String?, quiet_s: Double?
    }

    public init?(_ line: some StringProtocol) {
        guard !line.isEmpty, let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { return nil }
        // (an alert's `id` and `at` aren't needed: the app reads what is new as always)
        switch wire.type {
        case "listen":
            guard let id = wire.listen_id else { return nil }
            self = .opened(Opened(id: id, keepEvery: wire.keep_every_s ?? 4, isLive: wire.live_available ?? false,
                                  channels: wire.channels ?? [], refused: wire.refused ?? [], waiting: wire.waiting ?? [], serverTime: wire.server_time))
        case "recording":
            guard let id = wire.id, let channel = wire.channel, let at = wire.at else { return nil }
            self = .recording(Recording(channel: channel, name: wire.name ?? channel, id: id, at: Date(timeIntervalSince1970: at),
                                        length: wire.dur_s ?? 0, from: wire.from_s ?? 0, isEmergency: wire.emergency ?? false,
                                        unit: wire.unit.flatMap { $0.isEmpty ? nil : $0 }))
        case "stream":
            guard let sid = wire.sid, let channel = wire.channel else { return nil }
            self = .stream(Transmission(sid: sid, channel: channel, name: wire.name ?? channel,
                                        at: Date(timeIntervalSince1970: wire.at ?? 0), isEmergency: wire.emergency ?? false,
                                        quiet: max(0, wire.quiet_s ?? 0)))
        case "talker":
            guard let sid = wire.sid, let unit = wire.unit, !unit.isEmpty, let at = wire.at else { return nil }
            self = .talker(sid: sid, unit: unit, at: Date(timeIntervalSince1970: at))
        case "audio":
            guard let sid = wire.sid, let seq = wire.seq, let data = wire.data else { return nil }
            self = .audio(sid: sid, seq: seq, sound: wire.codec == "pcm16_8k" ? Sound(pcm16: data) : Sound(muLaw: data),
                          at: wire.t0.map { Date(timeIntervalSince1970: $0) })
        case "end":
            guard let sid = wire.sid else { return nil }
            var clips: [String: TimeInterval] = [:]
            for clip in wire.clips ?? [] {
                if let id = clip.id, let offset = clip.offset_s { clips[id] = offset }
            }
            self = .end(sid: sid, clips: clips)
        case "page":
            guard let id = wire.id, let channel = wire.channel else { return nil }
            let departments = wire.departments ?? []
            self = wire.ended == true || departments.isEmpty ? .pageEnded(id: id)
                : .page(Page(id: id, channel: channel, departments: departments))
        case "alert": self = .alert
        case "status": self = .status(isLive: wire.live_available ?? false, waiting: wire.waiting ?? [])
        case "close": self = .close(reason: wire.reason ?? "")
        default: return nil
        }
    }
}
