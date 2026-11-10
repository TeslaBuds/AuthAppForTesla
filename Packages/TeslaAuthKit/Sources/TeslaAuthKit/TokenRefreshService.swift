//
//  TokenRefreshService.swift
//  TeslaAuthKit
//
//  Refreshes a stored profile's token without ever destroying it
//  (AuthAppForTesla#49, #50).
//
//  - Single flight: one refresh per profile at a time. A second caller —
//    ⌘R pressed twice, the launch refresh overlapping the Refresh button,
//    a Shortcut running while the app is open — awaits the first
//    caller's result instead of posting the same rotating refresh token
//    again (which Tesla would refuse, because the first post rotated it).
//  - Rotation races: before a refusal is believed, the profile is read
//    again. If its refresh token changed meanwhile (another device or
//    caller rotated first and the new token synced in), that newer token
//    is the answer, not "sign in again".
//  - A refusal never deletes or rewrites the stored profile. It is noted
//    in a device-local ledger and reported as "needs sign-in"; the
//    stored token stays, so the person can still see and copy it.
//  - Offline, timeouts and server errors are "offline": nothing changes.
//  - A refreshed token is written only if the profile still holds the
//    refresh token that was refreshed; a newer rotation that landed in
//    between is kept rather than overwritten with an older one.
//  - A refreshed token the store refused to write is never dropped
//    (#76): Tesla has already rotated, so the stored refresh token is
//    spent. The new token is kept here, reported as unsaved, and its
//    write retried on the next call; it, not the spent stored one, is
//    what the next refresh posts.
//  - A still-valid access token is returned even when its refresh token
//    was refused (#74): the refusal stays in the ledger and is reported
//    once the token is due.
//

import Foundation

/// Posts a refresh token to Tesla's token endpoint.
public protocol TokenRefreshTransport: Sendable {
    func refresh(refreshToken: String, region: TokenRegion, environment: LoginEnvironment) async -> TokenEndpointResponse
}

/// The result of asking for a profile's token.
public enum TokenRefreshOutcome {
    /// There is no stored profile to refresh.
    case noToken
    /// The stored token was not due for a refresh.
    case current(Token)
    /// A new token, now stored (or a newer one another device stored).
    case refreshed(Token)
    /// A new token Tesla issued that the store refused to write (#76).
    /// It is current and the only live grant: the stored refresh token
    /// was spent. The service keeps it and retries the write next time.
    case refreshedUnsaved(Token, TokenStoreError)
    /// Tesla refused the refresh token. The stored token is kept.
    case needsSignIn(Token, reason: String)
    /// Tesla could not be reached. The stored token is kept.
    case offline(Token, reason: String)

    /// The token to show: the stored one when a refresh did not succeed.
    public var token: Token? {
        switch self {
        case .noToken: nil
        case .current(let token), .refreshed(let token), .refreshedUnsaved(let token, _),
             .needsSignIn(let token, _), .offline(let token, _): token
        }
    }

    /// A token that is known to be current: nil when the refresh failed.
    public var freshToken: Token? {
        switch self {
        case .current(let token), .refreshed(let token), .refreshedUnsaved(let token, _): token
        case .noToken, .needsSignIn, .offline: nil
        }
    }
}

public actor TokenRefreshService {
    private struct FlightKey: Hashable {
        let environment: LoginEnvironment
        let profileId: UUID
    }

    private let store: TokenProfileStore
    private let transport: any TokenRefreshTransport
    private let ledger: any RefreshRejectionRecording
    private let maxAttempts: Int
    private let retryDelay: Duration
    /// The clock the "is it due?" gate reads. Tests pass a fixed one (#59).
    private let now: @Sendable () -> Date
    private var inFlight: [FlightKey: Task<TokenRefreshOutcome, Never>] = [:]

    /// A refreshed token the store refused, and the stored refresh token
    /// it replaces (the compare-and-swap basis for the retried write).
    private struct UnsavedToken {
        let token: Token
        let replacing: String
    }
    /// Refreshed tokens still waiting to be written, per profile (#76).
    private var unsaved: [FlightKey: UnsavedToken] = [:]

    /// - Parameters:
    ///   - maxAttempts: tries per refresh when Tesla cannot be reached.
    ///   - retryDelay: the pause before the second try; it doubles for
    ///     each try after that (#60).
    ///   - now: the current time, for the "is it due?" gate (#59).
    public init(
        store: TokenProfileStore,
        transport: any TokenRefreshTransport,
        ledger: any RefreshRejectionRecording,
        maxAttempts: Int = 3,
        retryDelay: Duration = .seconds(1),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.transport = transport
        self.ledger = ledger
        self.maxAttempts = max(1, maxAttempts)
        self.retryDelay = retryDelay
        self.now = now
    }

    /// The pause after failed attempt `attempt` (1-based): `base`, then
    /// twice that, and so on, so an offline device backs off (#60).
    static func backoff(_ base: Duration, afterAttempt attempt: Int) -> Duration {
        base * (1 << max(0, attempt - 1))
    }

    /// Why this token's refresh token was refused on this device, if it was.
    public nonisolated func rejection(for token: Token) -> String? {
        ledger.rejection(for: token.refresh_token)
    }

    /// Returns a profile's token, refreshing it when forced or due.
    ///
    /// - Parameter profileId: the profile; nil means the active one.
    public func refresh(environment: LoginEnvironment, profileId: UUID? = nil, forceRefresh: Bool) async -> TokenRefreshOutcome {
        let collection = await store.load(environment: environment)
        let profile: TokenProfile? = if let profileId {
            collection.profiles.first(where: { $0.id == profileId })
        } else {
            collection.activeProfile
        }
        guard let profile else { return .noToken }

        let key = FlightKey(environment: environment, profileId: profile.id)
        if let running = inFlight[key] {
            return await running.value
        }
        let flight = Task { await self.perform(environment: environment, profileId: profile.id, forceRefresh: forceRefresh) }
        inFlight[key] = flight
        let outcome = await flight.value
        inFlight[key] = nil
        return outcome
    }

    private func storedProfile(_ id: UUID, environment: LoginEnvironment) async -> TokenProfile? {
        await store.load(environment: environment).profiles.first(where: { $0.id == id })
    }

    /// The newest token for a profile and what the store holds under it.
    private struct Basis {
        /// The stored token, or a refreshed one the store refused earlier.
        var token: Token
        /// The refresh token the store holds: what a write must replace.
        var stored: String
        /// An earlier unsaved token was written just now.
        var recovered = false
        /// Why the newest token is still unsaved, if it is.
        var unsavedError: TokenStoreError?
    }

    private func perform(environment: LoginEnvironment, profileId: UUID, forceRefresh: Bool) async -> TokenRefreshOutcome {
        guard let profile = await storedProfile(profileId, environment: environment) else { return .noToken }
        let key = FlightKey(environment: environment, profileId: profileId)
        let basis = await retryUnsavedWrite(key: key, profile: profile)
        let token = basis.token
        let posted = token.refresh_token

        if !forceRefresh {
            // Not due: the token is good, even if its refresh token was
            // refused earlier (#74); the refusal stays in the ledger.
            if (token.expires_at ?? .distantPast) > now().addingTimeInterval(60) {
                if let error = basis.unsavedError { return .refreshedUnsaved(token, error) }
                return basis.recovered ? .refreshed(token) : .current(token)
            }
            if let reason = ledger.rejection(for: posted) {
                return .needsSignIn(token, reason: reason)
            }
        }

        switch await post(posted, region: token.region ?? .global, environment: environment) {
        case .token(let fresh):
            ledger.clearRejection(of: posted)
            do {
                let stored = try await write(fresh, profileId: profileId, replacing: basis.stored,
                                             environment: environment)
                unsaved[key] = nil
                return .refreshed(stored)
            } catch {
                // Tesla has rotated: the stored refresh token is spent.
                // Keep the new one and retry the write next time (#76).
                unsaved[key] = UnsavedToken(token: fresh, replacing: basis.stored)
                return .refreshedUnsaved(fresh, error)
            }

        case .rejected(let reason):
            // Another device or caller may have rotated the token first.
            if let current = await storedProfile(profileId, environment: environment),
               current.token.refresh_token != basis.stored {
                unsaved[key] = nil
                return .refreshed(current.token)
            }
            ledger.recordRejection(of: posted, reason: reason)
            return .needsSignIn(token, reason: reason)

        case .unavailable(let reason):
            return .offline(token, reason: reason)
        }
    }

    /// Writes a token an earlier refresh could not save, if there is one
    /// and the store still holds the token it replaces (#76).
    private func retryUnsavedWrite(key: FlightKey, profile: TokenProfile) async -> Basis {
        var basis = Basis(token: profile.token, stored: profile.token.refresh_token)
        guard let pending = unsaved[key] else { return basis }
        guard pending.replacing == basis.stored else {
            // The store moved on (a sign-in, another writer): its token wins.
            unsaved[key] = nil
            return basis
        }
        do {
            basis.token = try await write(pending.token, profileId: profile.id, replacing: basis.stored,
                                          environment: key.environment)
            basis.stored = basis.token.refresh_token
            basis.recovered = true
            unsaved[key] = nil
        } catch {
            basis.token = pending.token
            basis.unsavedError = error
        }
        return basis
    }

    /// Posts a refresh token, retrying with backoff while Tesla can't be reached.
    private func post(
        _ refreshToken: String, region: TokenRegion, environment: LoginEnvironment
    ) async -> TokenEndpointResponse {
        var response = TokenEndpointResponse.unavailable(reason: "Tesla did not answer.")
        for attempt in 1...maxAttempts {
            response = await transport.refresh(refreshToken: refreshToken, region: region, environment: environment)
            guard case .unavailable = response, attempt < maxAttempts else { break }
            let pause = Self.backoff(retryDelay, afterAttempt: attempt)
            if pause > .zero { try? await Task.sleep(for: pause) }
        }
        return response
    }

    /// Writes a refreshed token over `replacing`, returning what is now
    /// stored: `token`, or a newer rotation that landed meanwhile. A
    /// profile deleted meanwhile is not recreated; `token` is returned.
    private func write(
        _ token: Token, profileId: UUID, replacing: String, environment: LoginEnvironment
    ) async throws(TokenStoreError) -> Token {
        let collection = try await store.applyRefreshedToken(token, toProfile: profileId, refreshedFrom: replacing,
                                                             environment: environment)
        return collection.profiles.first(where: { $0.id == profileId })?.token ?? token
    }
}
