//
//  AuthViewModel.swift
//  AuthAppForTesla
//
//  Created by Kim Hansen on 03/02/2021.
//

import Foundation
import TeslaAuthKit
import os

private let aftOAuthLogger = Logger(subsystem: "dk.kimhansen.AuthAppForTesla", category: "oauth")
import CryptoKit

actor AuthController {
    public static let shared = AuthController()

    /// The synced token profiles.
    let store: TokenProfileStore

    /// Every token refresh goes through this: single flight per profile,
    /// rotation-race aware, and never deletes a stored profile (#49, #50).
    let refreshService: TokenRefreshService

    /// Keeps the widget summary in step with `store` (#52).
    let summaryWriter: TokenSummaryWriter

    /// Posted, with the controller as the object, after the stored
    /// tokens or profiles changed — by the app, or by a Shortcut running
    /// in its process (#52).
    static let storeDidChange = Notification.Name("AuthController.storeDidChange")

    /// The app uses `shared`; tests build one over an in-memory store and
    /// a stub token endpoint.
    init(
        store: TokenProfileStore = .shared,
        transport: any TokenRefreshTransport = TeslaTokenEndpoint(),
        ledger: any RefreshRejectionRecording = UserDefaultsRejectionLedger(),
        retryDelay: Duration = .seconds(1),
        summaryWriter: TokenSummaryWriter = .live,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.refreshService = TokenRefreshService(store: store, transport: transport, ledger: ledger,
                                                  retryDelay: retryDelay, now: now)
        self.summaryWriter = summaryWriter
    }

    /// Publishes the widget summary for what is now stored, and tells the
    /// app's model to reload (#52). Every store change made here ends
    /// with this, so a Shortcut's refresh reaches the widget and the Mac
    /// menu bar without the app's view model being involved.
    func storeDidChange() async {
        await summaryWriter.update { [self] in
            TokenSummary(owners: await activeToken(environment: .owner),
                         fleet: await activeToken(environment: .fleet))
        }.value
        NotificationCenter.default.post(name: Self.storeDidChange, object: self)
    }

    /// Mirror an OAuth diagnostic line to both os.Logger (so a developer
    /// running the app under Console.app can see it) and to LiveTestLog
    /// (so the live UI test can read it back via accessibility on a
    /// hidden Text view in the root view).
    private nonisolated func logOAuth(_ message: String) {
        #if DEBUG
        aftOAuthLogger.notice("[AFT-OAUTH] \(message)")
        LiveTestLog.shared.append(message)
        #endif
    }


    /// Signs out of the active profile: deletes it (and its mirrored
    /// legacy entry). Only ever called because the person asked to sign
    /// out — never from a refresh or a sign-in path (#49, #50).
    /// A refused delete is thrown, never swallowed (#76).
    public func logOut(environment: LoginEnvironment) async throws(TokenStoreError)
    {
        // Delete the active profile (and its mirrored legacy entry).
        let collection = await store.load(environment: environment)
        if let active = collection.activeProfile {
            try await store.delete(id: active.id, environment: environment)
        } else {
            // Fallback: clean any stale legacy keychain entry — through
            // the store, which refuses when the synced items are unreadable.
            try await store.clearLegacyMirror(environment: environment)
        }
        await storeDidChange()
    }

    /// Stores a token a sign-in just got: in a new profile, or replacing
    /// the active profile's token. A refused write is thrown (#76): the
    /// person must hear that the sign-in did not stick.
    func storeSignedInToken(
        _ token: Token, environment: LoginEnvironment, addAsNewProfile: Bool
    ) async throws(TokenStoreError) {
        if addAsNewProfile {
            let name = await store.suggestedName(for: environment)
            try await store.upsert(profile: TokenProfile(name: name, token: token), environment: environment,
                                   makeActive: true)
        } else {
            try await store.updateActiveToken(token, environment: environment)
        }
        await storeDidChange()
    }

    func setJwtToken(_ token: Token) async
    {
        // Persist via the profile store so the active profile + legacy
        // keychain mirror are updated together.
        _ = try? await store.updateActiveToken(token, environment: .owner)
        await storeDidChange()
    }

    // MARK: - Profile management

    func loadProfiles(environment: LoginEnvironment) async -> TokenProfileCollection {
        await store.load(environment: environment)
    }

    /// The stored profiles, telling an unreadable store apart from an
    /// empty one (the sync-wipe guard, #44).
    func loadProfileState(environment: LoginEnvironment) async -> TokenProfileLoadState {
        await store.loadState(environment: environment)
    }

    func setActiveProfile(id: UUID, environment: LoginEnvironment) async throws(TokenStoreError) {
        try await store.setActive(id: id, environment: environment)
        await storeDidChange()
    }

    func renameProfile(id: UUID, to name: String, environment: LoginEnvironment) async throws(TokenStoreError) {
        try await store.rename(id: id, to: name, environment: environment)
        await storeDidChange()
    }

    func deleteProfile(id: UUID, environment: LoginEnvironment) async throws(TokenStoreError) {
        try await store.delete(id: id, environment: environment)
        await storeDidChange()
    }

    func addProfile(name: String, token: Token, environment: LoginEnvironment, makeActive: Bool = true) async throws(TokenStoreError) {
        let profile = TokenProfile(name: name, token: token)
        try await store.upsert(profile: profile, environment: environment, makeActive: makeActive)
        await storeDidChange()
    }

    func suggestedProfileName(environment: LoginEnvironment) async -> String {
        await store.suggestedName(for: environment)
    }

    /// Removes every Owners and Fleet token profile, plus any legacy
    /// single-token keychain entries. Used by the live UI test harness
    /// so each test starts from a guaranteed clean keychain — never
    /// invoked from production code paths.
    func wipeAllProfiles() async {
        for env in [LoginEnvironment.owner, LoginEnvironment.fleet] {
            let collection = await store.load(environment: env)
            for profile in collection.profiles {
                _ = try? await store.delete(id: profile.id, environment: env)
            }
            // Belt and braces — clear any legacy mirror entry the store
            // didn't already wipe (e.g. from a build that pre-dated profile
            // storage entirely).
            try? await store.clearLegacyMirror(environment: env)
        }
    }
    
    /// The active Owners profile's token: from the profile store, or the
    /// legacy single-token mirror when there is no profile list.
    var v3Token: Token? {
        get async { await activeToken(environment: .owner) }
    }

    /// The active profile's stored token for an API.
    func activeToken(environment: LoginEnvironment) async -> Token? {
        await store.load(environment: environment).activeProfile?.token
    }

    /// Refreshes the active profile's token, reporting why when it could
    /// not: offline and refused both keep the stored token (#49, #50).
    func refreshActive(environment: LoginEnvironment, forceRefresh: Bool) async -> TokenRefreshOutcome {
        await refresh(environment: environment, profileId: nil, forceRefresh: forceRefresh)
    }

    /// Every refresh, from the app or a Shortcut: the refresh service,
    /// then the widget summary and the model (#52).
    func refresh(environment: LoginEnvironment, profileId: UUID?, forceRefresh: Bool) async -> TokenRefreshOutcome {
        let outcome = await refreshService.refresh(environment: environment, profileId: profileId, forceRefresh: forceRefresh)
        // Not after `.refreshedUnsaved`: the store still holds the spent
        // token, and reloading it would replace the new one on screen (#76).
        if case .refreshed = outcome {
            await storeDidChange()
        }
        return outcome
    }

    /// The active Owners token, refreshed when forced or due; nil when a
    /// needed refresh failed.
    func acquireTokenV3Silent(forceRefresh: Bool = false) async -> Token? {
        await refresh(environment: .owner, profileId: nil, forceRefresh: forceRefresh).freshToken
    }

    func getAuthByRegion(region: TokenRegion) -> String {
        switch region {
        case .global:
            "https://auth.tesla.com"
        case .china:
            "https://auth.tesla.cn"
        }
    }

    /// Returns the V3 (Owners API) token for a specific profile,
    /// refreshing if it's expired or about to expire. Does NOT change
    /// the active profile — used exclusively by the App Intent path
    /// when the user has explicitly chosen an account in their Shortcut.
    func acquireTokenV3Silent(profileId: UUID, forceRefresh: Bool = false) async -> Token? {
        await refresh(environment: .owner, profileId: profileId, forceRefresh: forceRefresh).freshToken
    }

    /// Builds the OAuth authorization URL for V3 (Owners API) login.
    /// Returns the URL, plus the code verifier and `state` the redirect
    /// must be checked against and the exchange must send (#51).
    func buildOAuthURLV3(region: TokenRegion, redirectUrl: String) -> (url: URL, codeVerifier: String, state: String)? {
        let authenticateUrl = getAuthByRegion(region: region)
        let codeRequest = AuthCodeRequest()

        var urlComponents = URLComponents(string: authenticateUrl)
        urlComponents?.path = "/oauth2/v3/authorize"
        urlComponents?.queryItems = codeRequest.parameters()

        guard let safeUrlComponents = urlComponents, let url = safeUrlComponents.url else {
            return nil
        }

        return (url, codeRequest.codeVerifier, codeRequest.state)
    }

    /// Exchanges an OAuth authorization code for a V3 token. When
    /// `addAsNewProfile` is true, the resulting token is stored in a new
    /// profile (using the suggested name) instead of replacing the active
    /// profile's token. nil when Tesla did not issue a token; throws when
    /// it did but the store refused it (#76).
    func exchangeCodeV3(
        _ code: String, codeVerifier: String, region: TokenRegion, addAsNewProfile: Bool = false
    ) async throws(TokenStoreError) -> Token? {
        try await oauthCodeV3(code, codeVerifier, region, addAsNewProfile: addAsNewProfile)
    }

    fileprivate func oauthCodeV3(
        _ code: String, _ codeVerifier: String, _ region: TokenRegion, addAsNewProfile: Bool = false
    ) async throws(TokenStoreError) -> Token? {
        let url = getAuthByRegion(region: region)
        // An authorization code is single-use: a 4xx answer is final.
        // Only a lost connection or a server error is worth retrying, with
        // a short backoff (#60). A failed sign-in never touches the stored
        // tokens (#49).
        let result = await CodeExchangeRetry.standard.run(isRetryable: Self.isRetryable) { attempt in
            logOAuth("oauthCodeV3 attempt \(attempt + 1): POST \(url)/oauth2/v3/token code=\(String(code.prefix(20)))… verifier=\(String(codeVerifier.prefix(10)))…")
            return await NetworkController.shared.post("\(url)/oauth2/v3/token", parameters:
                                            ["grant_type": "authorization_code",
                                             "client_id": "ownerapi",
                                             "code": code,
                                             "redirect_uri": "tesla://auth/callback",
                                             "code_verifier": codeVerifier,
                                             "scope": "openid email offline_access phone"])
        }
        switch result {
        case let .success(result):
            logOAuth("oauthCodeV3 200 OK, body keys: \(Array(result.dictionaryBody.keys))")
            if let body = String(data: result.data, encoding: .utf8) {
                logOAuth("oauthCodeV3 body: \(String(body.prefix(500)))")
            }
            var token: Token?
            if let expiresIn = result.dictionaryBody["expires_in"] as? Int,
               let access_token = result.dictionaryBody["access_token"] as? String,
               let token_type = result.dictionaryBody["token_type"] as? String,
               let refresh_token = result.dictionaryBody["refresh_token"] as? String {
                let expiresAt = Date().addingTimeInterval(TimeInterval(expiresIn))
                
                let signedIn = Token(access_token: access_token, token_type: token_type, expires_in: expiresIn,
                                     refresh_token: refresh_token, expires_at: expiresAt, region: region)
                try await storeSignedInToken(signedIn, environment: .owner, addAsNewProfile: addAsNewProfile)
                token = signedIn
            } else {
                logOAuth("oauthCodeV3 200 OK but missing one of expires_in/access_token/token_type/refresh_token")
            }
            return token
        case .failure(let error):
            logOAuth("oauthCodeV3 FAIL status=\(error.statusCode) error=\(error.error)")
            if let body = String(data: error.data, encoding: .utf8) {
                logOAuth("oauthCodeV3 fail body: \(String(body.prefix(500)))")
            }
            return nil
        }
    }

    /// No HTTP answer at all, or a 5xx: worth another try.
    static func isRetryable(_ failure: FailureDataResponse) -> Bool {
        failure.fullResponse == nil || failure.statusCode >= 500
    }

    class AuthCodeRequest: Encodable {
        var responseType: String = "code"
        var clientID = "ownerapi"
        var clientSecret = kTeslaSecret
        var redirectURI = kTeslaRedirectUri
        var scope = "openid email offline_access phone"
        let codeVerifier: String
        let codeChallenge: String
        var codeChallengeMethod = "S256"
        /// Random per flow, and checked on the redirect (#51).
        let state: String
        var isInApp = "true"
        var prompt = "login"

        init() {
            codeVerifier = PKCE.makeCodeVerifier()
            codeChallenge = codeVerifier.challenge
            state = PKCE.makeState()
        }

        // MARK: Codable protocol

        enum CodingKeys: String, CodingKey {
            typealias RawValue = String

            case clientID = "client_id"
            case redirectURI = "redirect_uri"
            case responseType = "response_type"
            case scope
            case codeChallenge = "code_challenge"
            case codeChallengeMethod = "code_challenge_method"
            case state
            case isInApp = "is_in_app"
            case prompt
        }

        func parameters() -> [URLQueryItem] {
            [
                URLQueryItem(name: CodingKeys.clientID.rawValue, value: clientID),
                URLQueryItem(name: CodingKeys.redirectURI.rawValue, value: redirectURI),
                URLQueryItem(name: CodingKeys.responseType.rawValue, value: responseType),
                URLQueryItem(name: CodingKeys.scope.rawValue, value: scope),
                URLQueryItem(name: CodingKeys.codeChallenge.rawValue, value: codeChallenge),
                URLQueryItem(name: CodingKeys.codeChallengeMethod.rawValue, value: codeChallengeMethod),
                URLQueryItem(name: CodingKeys.state.rawValue, value: state),
                URLQueryItem(name: CodingKeys.isInApp.rawValue, value: isInApp),
                URLQueryItem(name: CodingKeys.prompt.rawValue, value: prompt)
            ]
        }
    }
}
