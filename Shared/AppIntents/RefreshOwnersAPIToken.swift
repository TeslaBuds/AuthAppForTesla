//
//  RefreshOwnersAPIToken.swift
//  AuthAppForTesla
//
//  Created by Kim Hansen on 19/01/2024.
//

import Foundation
import TeslaAuthKit
import AppIntents

struct RefreshOwnersAPIToken: AppIntent {
    static var title: LocalizedStringResource = "Refresh Owners API Token"
    static var description = IntentDescription(
        "Refreshes the Owners API token for the currently active account, or for a specific account if you pick one. Returns the refreshed token.",
        categoryName: "Owners API"
    )

    /// The account whose token to refresh. Optional — when left empty
    /// the intent operates on the active profile, which preserves the
    /// pre-multi-account behaviour for any existing Shortcut.
    @Parameter(
        title: "Account",
        description: "Which Owners API account's token to refresh. Leave empty to refresh the active account."
    )
    var account: OwnersAccountAppEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Refresh Owners API Token for \(\.$account)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TokenResponseAppEntity> {
        // No token is a failure with a reason, never an empty result (#75).
        let entity = try await TokenIntentRequest.perform(
            environment: .owner, accountId: account?.id, accountName: account?.name, forceRefresh: true)
        return .result(value: entity)
    }
}
