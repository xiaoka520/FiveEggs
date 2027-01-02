import Foundation
import WUSTFoundation

nonisolated struct CampusCookie: Codable, Equatable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Date?
    let isHTTPOnly: Bool
    let sameSite: String?

    var serviceSite: SchoolLoginDestination? { SchoolLoginDestination.service(forCookieDomain: domain) }
    var isTeachingCookie: Bool { host == "bkjx.wust.edu.cn" }
    var isSchoolAuthenticationCookie: Bool { host == "auth.wust.edu.cn" || host == "wust.edu.cn" }

    private var host: String {
        domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    init?(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expires = cookie.expiresDate
        isHTTPOnly = cookie.isHTTPOnly
        sameSite = cookie.sameSitePolicy?.rawValue
        guard isCampusCookie else { return nil }
    }

    private var isCampusCookie: Bool {
        serviceSite != nil || isTeachingCookie || isSchoolAuthenticationCookie
    }

    func restore(at now: Date) -> HTTPCookie? {
        guard isCampusCookie, expires.map({ $0 > now }) ?? true else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"
        ]
        if let expires { properties[.expires] = expires }
        if isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let sameSite { properties[.sameSitePolicy] = sameSite }
        return HTTPCookie(properties: properties)
    }
}
