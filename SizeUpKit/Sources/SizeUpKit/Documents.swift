import Foundation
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
    }
}

extension HubClient {
    /// One page of a document as a small picture, in pieces as they arrive.
    func documentPage(_ id: String, page: Int) async throws(HubFailure) -> HTTPBody {
        let answer = try await reaching { try await api.getDocumentPage(path: .init(id: id, page: String(page))) }
        switch answer {
        case .ok(let ok): return try reading { try ok.body.jpeg }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound, .unprocessableContent: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        default: throw .unexpected
        }
    }

    /// The document as stored, in pieces as they arrive.
    func documentFile(_ id: String) async throws(HubFailure) -> HTTPBody {
        let answer = try await reaching { try await api.getDocumentFile(path: .init(id: id)) }
        switch answer {
        case .ok(let ok):
            return try reading {
                switch ok.body {
                case .pdf(let body), .png(let body), .jpeg(let body): body
                }
            }
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        default: throw .unexpected
        }
    }
}

/// The copies of site documents on the phone. A copy is kept for one call, only while that call is open: it goes when
/// the call closes or leaves the phone, when the hub no longer lists the document, on sign-out, and at the next launch.
/// The files stay out of backups and can't be read until the phone has been unlocked once.
public actor DocumentStore {
    /// What a person has on screen of a call that is over: gone when they leave it.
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

    /// The picture of a page, from the copy kept or from the hub. `isOpen` false: nothing is kept for the call.
    public func page(_ page: Int, of document: SiteDocument, call: String, isOpen: Bool) async throws(HubFailure) -> Data {
        try await copy("\(document.name)-p\(page).jpg", in: isOpen ? Self.safe(call) : Self.passing) { client throws(HubFailure) in
            try await client.documentPage(document.id, page: page)
        }
    }

    /// The document itself: every detail, and as large as it is.
    public func file(of document: SiteDocument, call: String, isOpen: Bool) async throws(HubFailure) -> Data {
        try await copy("\(document.name)-file", in: isOpen ? Self.safe(call) : Self.passing) { client throws(HubFailure) in
            try await client.documentFile(document.id)
        }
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
        where folder.lastPathComponent != Self.passing && folder.pathExtension != "part" && !kept.contains(folder.lastPathComponent) {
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

    private func copy(_ name: String, in folderName: String,
                      fetch: @Sendable (HubClient) async throws(HubFailure) -> HTTPBody) async throws(HubFailure) -> Data {
        let folder = root.appending(path: folderName), file = folder.appending(path: name)
        if let kept = try? Data(contentsOf: file) { return kept }
        guard let client else { throw .signInNeeded }
        let began = generation
        let body = try await fetch(client)
        // (in pieces, into a file that takes its name only when whole)
        let partial = root.appending(path: "\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: partial) }
        let handle: FileHandle
        do {
            try makeFolder(root)
            guard FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: Self.protection) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: partial)
        } catch { throw .unexpected }
        defer { try? handle.close() }
        var size = 0
        do {
            for try await piece in body {
                size += piece.count
                if size > Self.limit { throw HubFailure.unexpected }
                try handle.write(contentsOf: Data(piece))
            }
        } catch let failure as HubFailure { throw failure } catch { throw .unreachable }
        guard let data = try? Data(contentsOf: partial) else { throw .unexpected }
        // (removed while it was on its way: shown, not kept)
        if generation == began {
            try? makeFolder(folder)
            try? FileManager.default.moveItem(at: partial, to: file)
        }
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

    /// An id from the hub as a file name: nothing in it that means a folder.
    static func safe(_ id: String) -> String {
        "c" + id.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()
    }
}

private extension SiteDocument {
    var name: String { "\(DocumentStore.safe(id))-\(Int(changed.timeIntervalSince1970))" }
}
