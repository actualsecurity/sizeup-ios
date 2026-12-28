import Foundation
import HTTPTypes
import OpenAPIRuntime
import SizeUpAPI

/// A building's site document, as the hub lists it for a call: a floor plan, a pre-plan sheet, a photo.
public struct SiteDocument: Hashable, Sendable, Identifiable {
    public let id: String
    /// The hub's code for it ("floor_plan", "photo").
    public let kind: String
    public let title: String
    /// As typed: "1", "B1", "Roof".
    public let floor: String?
    public let isPDF: Bool
    public let bytes: Int
    public let pages: Int
    /// The hub can draw each page as a small picture. Without, there is only the file.
    public let hasPagePictures: Bool
    /// The page to open first.
    public let firstPage: Int
    public let isAdminOnly: Bool
    /// Matched by place, not by the call's building: it may be a neighbour's.
    public let isNearby: Bool
    /// When it was last changed: a copy made before then is out of date.
    public let changed: Date
    /// Filed under another address in the same building.
    public let atAddress: String?

    public var kindName: String {
        switch kind {
        case "floor_plan": "Floor plan"
        case "site_plan": "Site plan"
        case "preplan": "Pre-plan"
        case "inspection": "Inspection"
        case "hazmat": "Hazmat"
        case "contacts": "Contacts"
        case "photo": "Photo"
        default: "Other"
        }
    }
}

extension SiteDocument {
    init(_ d: Components.Schemas.SiteDocument) {
        id = d.id
        kind = d.kind
        title = d.title
        floor = d.floor
        isPDF = d.contentType == "application/pdf"
        bytes = d.bytes
        pages = max(1, d.pages)
        hasPagePictures = d.pageImages
        firstPage = min(max(1, d.planPage ?? 1), max(1, d.pages))
        isAdminOnly = d.adminOnly
        isNearby = d.nearby
        changed = Date(timeIntervalSince1970: d.updatedAt)
        atAddress = d.atAddress
    }

    /// The hub's order, with those of another address after this one's own.
    static func listed(_ sent: [Components.Schemas.SiteDocument]) -> [SiteDocument] {
        let all = sent.map(SiteDocument.init)
        return all.filter { $0.atAddress == nil } + all.filter { $0.atAddress != nil }
    }
}

extension HubClient {
    /// Part or all of a document, or of one page's picture, as the hub sends it.
    struct Sent {
        let body: HTTPBody
        /// The first byte of the file that `body` holds.
        let from: Int
        /// The length of the whole file, when the hub says it.
        let total: Int?
        /// What to send back to go on from where a download stopped.
        let tag: String?
    }

    /// Asked past the generated client: it gives no headers, and a download that stopped is resumed by them.
    /// nil: the hub has no such part any more, so what is here is no use.
    func document(_ path: String, from: Int, tag: String?) async throws(HubFailure) -> Sent? {
        var request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: path)
        // (as stored: a length that counts squeezed bytes can't be checked)
        request.headerFields[.acceptEncoding] = "identity"
        if from > 0, let tag {
            request.headerFields[.range] = "bytes=\(from)-"
            request.headerFields[.ifRange] = tag
        }
        let transport = documents
        let answer: (HTTPResponse, HTTPBody?)
        do {
            answer = try await BearerToken(credential: credential).intercept(request, body: nil, baseURL: hub, operationID: "document") {
                try await transport.send($0, body: $1, baseURL: $2, operationID: "document")
            }
        } catch let failure as HubFailure { throw failure } catch { throw .unreachable }
        let (response, body) = answer
        let headers = response.headerFields
        let length = headers[.contentEncoding] == nil ? headers[.contentLength].flatMap { Int($0) } : nil
        switch response.status.code {
        case 200:
            guard let body else { throw .unexpected }
            return Sent(body: body, from: 0, total: length, tag: headers[.eTag])
        case 206:
            // ("bytes 100-999/1000")
            guard let body, let range = headers[.contentRange]?.wholeMatch(of: /bytes (\d+)-\d+\/(\d+)/),
                  let start = Int(range.1), let total = Int(range.2) else { throw .unexpected }
            return Sent(body: body, from: start, total: total, tag: headers[.eTag])
        case 416: return nil
        case 404, 422: throw .notServed
        case let status: throw HubFailure(status: status)
        }
    }
}

/// The copies of site documents on the phone. A copy is kept for one call, only while that call is open: it goes when
/// the call closes or leaves the phone, when the hub no longer lists the document, on sign-out, and at the next launch.
/// Of a closed call, or a looked-up place with no call, nothing is kept once the viewer is left.
/// The files stay out of backups and can't be read until the phone has been unlocked once.
public actor DocumentStore {
    /// What a person has on screen of a call that is over, or of a place with no call: gone when they leave it.
    private static let passing = "passing"
    /// (the hub takes no file over 25 MB)
    private static let limit = 32 << 20

    private let client: HubClient?
    private let root: URL
    /// Moves on with every removal: a download begun before one is not kept.
    private var generation = 0
    private var open: Set<String> = []

    public init(client: HubClient?, root: URL = URL.cachesDirectory.appending(path: "site-documents")) {
        (self.client, self.root) = (client, root)
        // (whatever an earlier run left behind)
        try? FileManager.default.removeItem(at: root)
    }

    /// The picture of a page, from the copy kept or from the hub. `isOpen` false, or no `call`: nothing is kept.
    public func page(_ page: Int, of document: SiteDocument, call: String?, isOpen: Bool,
                     progress: @Sendable (Double) -> Void = { _ in }) async throws(HubFailure) -> Data {
        try await copy("\(document.name)-p\(page).jpg", in: Self.folder(call, isOpen: isOpen),
                       from: "/api/v1/documents/\(Self.number(document.id))/pages/\(page)", bytes: nil, progress: progress)
    }

    /// The document itself: every detail, and as large as it is.
    public func file(of document: SiteDocument, call: String?, isOpen: Bool,
                     progress: @Sendable (Double) -> Void = { _ in }) async throws(HubFailure) -> Data {
        try await copy("\(document.name)-file", in: Self.folder(call, isOpen: isOpen),
                       from: "/api/v1/documents/\(Self.number(document.id))/file", bytes: document.bytes, progress: progress)
    }

    private static func folder(_ call: String?, isOpen: Bool) -> String {
        if isOpen, let call { safe(call) } else { passing }
    }

    /// The person left the viewer.
    public func doneLooking() { remove(root.appending(path: Self.passing)) }

    /// Only these calls are still on the phone and open.
    public func keep(calls: Set<String>) {
        let kept = Set(calls.map(Self.safe))
        // (one that was open and now isn't, whether or not anything of it is here yet)
        if !open.isSubset(of: kept) { generation += 1 }
        open = kept
        for folder in contents(of: root)
        where folder.lastPathComponent != Self.passing && !kept.contains(folder.lastPathComponent) {
            remove(folder)
        }
    }

    /// What the hub lists for this call now: a copy of anything else, or of an older version, goes.
    public func keep(_ documents: [SiteDocument], of call: String) {
        let names = documents.map(\.name)
        for file in contents(of: root.appending(path: Self.safe(call)))
        where !names.contains(where: { file.lastPathComponent.hasPrefix($0 + "-") }) {
            remove(file)
        }
    }

    /// Signed out: nothing stays.
    public func wipe() { remove(root) }

    private func remove(_ url: URL) {
        generation += 1
        try? FileManager.default.removeItem(at: url)
    }

    private func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// The copy, or the file fetched. Only a whole file gets its name. What of one has come is kept beside it and gone on
    /// from, for as long as anything of the call is kept.
    private func copy(_ name: String, in folderName: String, from path: String, bytes: Int?,
                      progress: @Sendable (Double) -> Void) async throws(HubFailure) -> Data {
        let folder = root.appending(path: folderName), file = folder.appending(path: name)
        if let kept = try? Data(contentsOf: file) { return kept }
        guard let client else { throw .signInNeeded }
        let began = generation
        let part = folder.appending(path: "\(name).part"), label = folder.appending(path: "\(name).tag")
        // (a name of its own while it is written to: an attempt given up may still be winding down)
        let mine = folder.appending(path: "\(name).\(UUID().uuidString).part")
        do {
            try makeFolder(folder)
            if (try? FileManager.default.moveItem(at: part, to: mine)) == nil {
                guard FileManager.default.createFile(atPath: mine.path, contents: nil, attributes: Self.protection) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        } catch { throw .unexpected }
        // (not whole: left for the next time, unless the folder has gone meanwhile)
        defer {
            let holds = (try? mine.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if holds == 0 || (try? FileManager.default.moveItem(at: mine, to: part)) == nil { try? FileManager.default.removeItem(at: mine) }
        }
        guard let handle = try? FileHandle(forUpdating: mine) else { throw .unexpected }
        defer { try? handle.close() }
        let tag = try? String(contentsOf: label, encoding: .utf8)
        var size = tag == nil ? 0 : Int((try? handle.seekToEnd()) ?? 0)

        var answer = try await client.document(path, from: size, tag: tag)
        // (what is here is longer than the file the hub now has)
        if answer == nil { answer = try await client.document(path, from: 0, tag: nil) }
        guard let sent = answer, sent.from == 0 || sent.from == size else {
            try? handle.truncate(atOffset: 0)
            throw .unexpected
        }
        size = sent.from
        do {
            try handle.truncate(atOffset: UInt64(size))
            try handle.seek(toOffset: UInt64(size))
        } catch { throw .unexpected }
        if let tag = sent.tag { try? Data(tag.utf8).write(to: label) } else { try? FileManager.default.removeItem(at: label) }

        let whole = sent.total ?? bytes
        var percent = -1
        do {
            for try await piece in sent.body {
                size += piece.count
                if size > Self.limit { throw HubFailure.unexpected }
                try handle.write(contentsOf: Data(piece))
                if let whole, whole > 0, size * 100 / whole != percent {
                    percent = size * 100 / whole
                    progress(min(1, Double(size) / Double(whole)))
                }
            }
        } catch let failure as HubFailure { throw failure } catch { throw .unreachable }
        // A cancel ends the pieces with no error, and a cut connection may too: a part is never taken for the whole.
        if Task.isCancelled { throw .unreachable }
        for expected in [sent.total, bytes].compactMap(\.self) where size != expected {
            if size > expected { try? handle.truncate(atOffset: 0) }
            throw .unreachable
        }
        // (read through the handle: it may have been removed meanwhile, and is then shown, not kept)
        guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.readToEnd() else { throw .unexpected }
        if generation == began {
            try? FileManager.default.moveItem(at: mine, to: file)
        } else {
            try? FileManager.default.removeItem(at: mine)
        }
        try? FileManager.default.removeItem(at: label)
        return data
    }

    private func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: Self.protection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var top = root
        try top.setResourceValues(values)
    }

    private static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        nil
        #endif
    }

    /// A document's id in a path: the hub's are numbers.
    static func number(_ id: String) -> String { id.filter { $0.isASCII && $0.isNumber } }

    /// An id from the hub as a file name: nothing in it that means a folder.
    static func safe(_ id: String) -> String {
        "c" + id.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()
    }
}

private extension SiteDocument {
    var name: String { "\(DocumentStore.safe(id))-\(Int(changed.timeIntervalSince1970))" }
}
