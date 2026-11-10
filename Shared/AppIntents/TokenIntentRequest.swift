//
//  TokenIntentRequest.swift
//  AuthAppForTesla
//
//  The one owner of what the Get and Refresh token intents do (#75):
//  resolve the picked account, refresh through `AuthController`, and
//  turn the refresh outcome into a token or a `TokenIntentError`. The
//  four intents only say which API and whether to force a refresh.
//

import Foundation
import TeslaAuthKit

enum TokenIntentRequest {
    /// The token a Shortcut gets for `outcome`, or why there is none.
    ///
    /// - Parameter pickedAccount: whether the Shortcut named an account;
    ///   a missing one is then "not on this device", not "no token".
    static func token(
        from outcome: TokenRefreshOutcome,
        environment: LoginEnvironment,
        pickedAccount: Bool
    ) throws(TokenIntentError) -> Token {
        switch outcome {
        case .current(let token), .refreshed(let token):
            return token
        case .refreshedUnsaved(let token, _):
            // Tesla already rotated: this is the only live grant. Hand it
            // over; the app retries saving it (#76).
            return token
        case .noToken:
            throw pickedAccount ? .accountNotOnDevice(environment) : .noToken(environment)
        case .needsSignIn(_, let reason):
            throw .needsSignIn(environment, reason: reason)
        case .offline(_, let reason):
            throw .offline(environment, reason: reason)
        }
    }

    /// Runs a Get or Refresh token intent.
    ///
    /// - Parameters:
    ///   - accountId: the picked account's id, or nil for the active one.
    ///   - accountName: the picked account's name, for the result.
    static func perform(
        environment: LoginEnvironment,
        accountId: String?,
        accountName: String?,
        forceRefresh: Bool,
        controller: AuthController = .shared
    ) async throws(TokenIntentError) -> TokenResponseAppEntity {
        let profileId: UUID?
        if let accountId {
            // An id that doesn't parse never falls back to the active account.
            guard let id = UUID(uuidString: accountId) else { throw .accountNotOnDevice(environment) }
            profileId = id
        } else {
            profileId = nil
        }
        let outcome = await controller.refresh(environment: environment, profileId: profileId,
                                               forceRefresh: forceRefresh)
        let token = try token(from: outcome, environment: environment, pickedAccount: accountId != nil)
        let profileName: String? = if accountId != nil {
            accountName
        } else {
            await controller.loadProfiles(environment: environment).activeProfile?.name
        }
        return TokenResponseAppEntity(token: token, profileName: profileName)
    }
}
