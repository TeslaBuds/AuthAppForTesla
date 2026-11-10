//
//  TokenIntentRequestTests.swift
//  Auth for Tesla Tests
//
//  #75: the Get and Refresh token intents fail with a reason — no token,
//  account not on this device, needs sign-in, offline — instead of
//  returning an empty token as a success.
//

import Testing
import Foundation
import TeslaAuthKit
@testable import AuthAppForTesla

@Suite("Token intents fail with a reason (#75)")
struct TokenIntentRequestTests {
    static let token = ControllerFixture.token("RT", expiresAt: .now.addingTimeInterval(3600))

    @Test("Every refresh outcome maps to a token or the matching error")
    func outcomeMapping() throws {
        let returned: [TokenRefreshOutcome] = [.current(Self.token), .refreshed(Self.token),
                                               .refreshedUnsaved(Self.token, .writeFailed(errSecIO))]
        for outcome in returned {
            let token = try TokenIntentRequest.token(from: outcome, environment: .fleet, pickedAccount: false)
            #expect(token.refresh_token == "RT")
        }
        #expect(throws: TokenIntentError.noToken(.owner)) {
            try TokenIntentRequest.token(from: .noToken, environment: .owner, pickedAccount: false)
        }
        #expect(throws: TokenIntentError.accountNotOnDevice(.fleet)) {
            try TokenIntentRequest.token(from: .noToken, environment: .fleet, pickedAccount: true)
        }
        #expect(throws: TokenIntentError.needsSignIn(.fleet, reason: "login_required")) {
            try TokenIntentRequest.token(from: .needsSignIn(Self.token, reason: "login_required"),
                                         environment: .fleet, pickedAccount: false)
        }
        #expect(throws: TokenIntentError.offline(.owner, reason: "offline")) {
            try TokenIntentRequest.token(from: .offline(Self.token, reason: "offline"),
                                         environment: .owner, pickedAccount: true)
        }
    }

    @Test("Refused by Tesla: the intent throws needs-sign-in with Tesla's reason")
    func refusedThrows() async throws {
        let fixture = try ControllerFixture(answer: { _ in .rejected(reason: "login_required") })
        defer { fixture.summary.tearDown() }
        await #expect(throws: TokenIntentError.needsSignIn(.fleet, reason: "login_required")) {
            try await TokenIntentRequest.perform(environment: .fleet, accountId: nil, accountName: nil,
                                                 forceRefresh: true, controller: fixture.controller)
        }
    }

    @Test("Offline with an expired token: the intent throws offline")
    func offlineThrows() async throws {
        let fixture = try ControllerFixture(expiresAt: .now.addingTimeInterval(-60),
                                            answer: { _ in .unavailable(reason: "offline") })
        defer { fixture.summary.tearDown() }
        await #expect(throws: TokenIntentError.offline(.owner, reason: "offline")) {
            try await TokenIntentRequest.perform(environment: .owner, accountId: nil, accountName: nil,
                                                 forceRefresh: false, controller: fixture.controller)
        }
    }

    @Test("A picked account that isn't on this device throws, never falls back to the active one")
    func missingAccountThrows() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        for id in [UUID().uuidString, "not-a-uuid"] {
            await #expect(throws: TokenIntentError.accountNotOnDevice(.fleet)) {
                try await TokenIntentRequest.perform(environment: .fleet, accountId: id, accountName: "Gone",
                                                     forceRefresh: false, controller: fixture.controller)
            }
        }
    }

    @Test("No stored account throws no-token")
    func noAccountThrows() async {
        let summary = SummaryFixture()
        defer { summary.tearDown() }
        let controller = AuthController(store: TokenProfileStore(storage: InMemoryTokenStorage()),
                                        transport: StubTokenEndpoint { _ in .rejected(reason: "x") },
                                        ledger: InMemoryRejectionLedger(), retryDelay: .zero,
                                        summaryWriter: TokenSummaryWriter(publisher: summary.publisher))
        await #expect(throws: TokenIntentError.noToken(.owner)) {
            try await TokenIntentRequest.perform(environment: .owner, accountId: nil, accountName: nil,
                                                 forceRefresh: false, controller: controller)
        }
    }

    @Test("A token is returned with the account's name")
    func successReturnsToken() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        let entity = try await TokenIntentRequest.perform(
            environment: .fleet, accountId: fixture.fleetId.uuidString, accountName: "Work",
            forceRefresh: true, controller: fixture.controller)
        #expect(entity.refreshToken == "RT4-new")
        #expect(entity.profileName == "Work")
    }
}
