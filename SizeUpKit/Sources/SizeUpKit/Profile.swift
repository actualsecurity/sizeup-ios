import Foundation
import Observation
import SizeUpAPI

/// The person's own company, and the ones to choose from. Rank and qualifications are the admins' to set.
public struct Profile: Hashable, Sendable {
    public struct Company: Hashable, Sendable, Identifiable {
        public let id, name: String
        /// Its home firehouse's name; nil for none set.
        public let home: String?
        /// That firehouse's id: the one its circle goes by.
        let homeID: String?
    }

    public let member: Member
    /// Nil: none.
    public let company: String?
    public let companies: [Company]

    init(_ mine: Components.Schemas.MyProfile) {
        member = Member(mine.person)
        company = mine.person.company?.id
        companies = mine.companies.map { Company(id: $0.id, name: $0.name, home: $0.home?.name, homeID: $0.home?.id) }
    }

    /// Their own company's firehouse; nil with no company, or none set for it.
    public var homeFirehouse: String? { companies.first { $0.id == company }?.homeID }
}

/// Why a change of company wasn't saved.
public enum CompanyFailure: Error, Hashable, Sendable {
    /// The hub's limit on changes, and the seconds until it takes another, when it says.
    case tooOften(TimeInterval?)
    case hub(HubFailure)

    /// What to do about the limit.
    public static func tryAgain(after wait: TimeInterval?) -> String {
        guard let wait, wait < 12 * 3600 else { return "Try again tomorrow" }
        if wait <= 60 { return "Try again in a minute" }
        if wait < 90 * 60 { return "Try again in \(Int((wait / 60).rounded(.up))) minutes" }
        return "Try again in \(Int((wait / 3600).rounded(.up))) hours"
    }
}

/// The person's profile for as long as they are signed in, so a change that fails is still said after its screen closed.
@MainActor @Observable
public final class OwnProfile {
    /// Nil until read, and where the hub has no profiles.
    public private(set) var profile: Profile?
    public private(set) var isSaving = false
    /// Stays until a save works or the person signs out.
    public private(set) var failure: CompanyFailure?
    private let hub: HubClient?
    /// The company last asked for: none is `.some(nil)`.
    private var wanted: String??
    /// Moved on by every save and sign-out: what was asked before it no longer counts.
    private var changes = 0

    public init(hub: HubClient?) { self.hub = hub }

    public func read() async {
        let before = changes
        guard let hub else { return }
        do throws(HubFailure) {
            let read = try await hub.profile()
            if before == changes { take(read) }
        } catch {}
    }

    public func pick(_ company: String?) async {
        guard let hub, !isSaving else { return }
        changes += 1
        let mine = changes
        (isSaving, wanted) = (true, .some(company))
        do throws(CompanyFailure) {
            let saved = try await hub.setCompany(company)
            guard mine == changes else { return }
            (profile, failure) = (saved, nil)
        } catch {
            guard mine == changes else { return }
            failure = error
            // (the list may have changed, or the save got through and only its answer was lost)
            let read = try? await hub.profile()
            guard mine == changes else { return }
            if let read { take(read) }
        }
        isSaving = false
    }

    public func forget() {
        changes += 1
        (profile, failure, wanted, isSaving) = (nil, nil, nil, false)
    }

    private func take(_ read: Profile?) {
        profile = read
        if let read, wanted == .some(read.company) { failure = nil }
    }
}

extension HubClient {
    /// Nil when the hub has no profiles.
    public func profile() async throws(HubFailure) -> Profile? {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): guard try reading({ try ok.body.json }).features.additionalProperties["profiles"] == true else { return nil }
        case .default(let status, _): throw HubFailure(status: status)
        }
        switch try await reaching({ try await api.getMyProfile() }) {
        case .ok(let ok): return Profile(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: return nil
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .notModified: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    /// The person's own company, or none. Safe to send again.
    public func setCompany(_ id: String?) async throws(CompanyFailure) -> Profile {
        // (a nil is sent as null: a string or nothing always fits the container)
        let body = Components.Schemas.ProfileWrite(company: try! .init(unvalidatedValue: id))
        let note = RetryNote()
        do throws(HubFailure) {
            let answer = try await RetryNote.$current.withValue(note) { () async -> Result<Operations.PutMyProfile.Output, HubFailure> in
                do throws(HubFailure) { return .success(try await reaching { try await api.putMyProfile(body: .json(body)) }) }
                catch { return .failure(error) }
            }.get()
            switch answer {
            case .ok(let ok): return Profile(try reading { try ok.body.json })
            case .unauthorized: throw HubFailure.signInNeeded
            case .forbidden: throw .notAllowed
            case .notFound: throw .notServed
            case .serviceUnavailable: throw .busy
            // (the list has changed since it was read)
            case .unprocessableContent, .badRequest: throw .unexpected
            case .tooManyRequests: break
            case .default(let status, _): throw HubFailure(status: status)
            }
        } catch { throw .hub(error) }
        throw .tooOften(note.seconds)
    }
}
