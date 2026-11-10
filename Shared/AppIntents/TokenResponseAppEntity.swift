//
//  TokenResponseAppEntity.swift
//  AuthAppForTesla
//
//  Created by Kim Hansen on 19/01/2024.
//

import Foundation
import TeslaAuthKit
import AppIntents

struct TokenResponseAppEntity: TransientAppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tesla Token")

    @Property(title: "Access Token")
    var accessToken: String

    @Property(title: "Refresh Token")
    var refreshToken: String

    @Property(title: "Expires At")
    var expiresAt: Date?

    @Property(title: "Region")
    var region: String?

    @Property(title: "Account")
    var profileName: String?

    var displayRepresentation: DisplayRepresentation {
        let expiry = (expiresAt ?? .distantPast).formatted(date: .abbreviated, time: .shortened)
        let prefix: String
        if let profileName, !profileName.isEmpty {
            prefix = profileName
        } else {
            prefix = (region?.capitalized ?? "") + " Tesla Token"
        }
        return DisplayRepresentation(title: "\(prefix), valid until: \(expiry)")
    }

    /// `TransientAppEntity` requires this for the system to build the
    /// entity it fills in; the app never returns it. A token intent with no
    /// token throws `TokenIntentError` instead (#75), and SwiftLint's
    /// `no_empty_token_entity` keeps it that way.
    init() {
    }

    init(token: Token, profileName: String? = nil) {
        self.expiresAt = token.expires_at
        self.region = token.region?.rawValue
        self.accessToken = token.access_token
        self.refreshToken = token.refresh_token
        self.profileName = profileName
    }
}
