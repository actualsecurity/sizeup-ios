import Foundation
import SizeUpAPI

/// The person's own company, and the ones to choose from. Rank and qualifications are the admins' to set.
public struct Profile: Hashable, Sendable {
    public struct Company: Hashable, Sendable, Identifiable {
        public let id, name: String
        /// Its home firehouse's name; nil for none set.
        public let home: String?
    }

    public let member: Member
    /// Nil: none.
    public let company: String?
    public let companies: [Company]

    init(_ mine: Components.Schemas.MyProfile) {
        member = Member(mine.person)
        company = mine.person.company?.id
        companies = mine.companies.map { Company(id: $0.id, name: $0.name, home: $0.home?.name) }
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
    public func setCompany(_ id: String?) async throws(HubFailure) -> Profile {
        // (a nil is sent as null: a string or nothing always fits the container)
        let body = Components.Schemas.ProfileWrite(company: try! .init(unvalidatedValue: id))
        switch try await reaching({ try await api.putMyProfile(body: .json(body)) }) {
        case .ok(let ok): return Profile(try reading { try ok.body.json })
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .notAllowed
        case .notFound: throw .notServed
        case .tooManyRequests, .serviceUnavailable: throw .busy
        // (the list has changed since it was read)
        case .unprocessableContent, .badRequest: throw .unexpected
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}
