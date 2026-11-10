//
//  StoreWriteFailureTests.swift
//  Auth for Tesla Tests
//
//  #76: a refused keychain write is reported, never swallowed — a
//  rotated refresh token is kept, and sign-in and sign-out say so.
//

import Testing
import Foundation
import TeslaAuthKit
@testable import AuthAppForTesla

@Suite("Refused store writes are reported (#76)")
struct StoreWriteFailureTests {
    @Test("A refresh whose write is refused returns the new token unsaved and doesn't reload the old one")
    func refreshKeepsUnsavedToken() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        fixture.storage.failWrites(with: errSecInteractionNotAllowed)

        let outcome = await fixture.controller.refresh(environment: .fleet, profileId: nil, forceRefresh: true)

        guard case .refreshedUnsaved(let token, let error) = outcome else {
            Issue.record("expected refreshedUnsaved, got \(outcome)"); return
        }
        #expect(token.refresh_token == "RT4-new")
        #expect(error == .writeFailed(errSecInteractionNotAllowed))
        // No store-change reload: it would put the spent token back on screen.
        #expect(fixture.summary.reloads.value == 0)
        #expect(TokenRefreshProblem(outcome)?.kind == .unsaved)

        // Writes work again: the next call saves the kept token.
        fixture.storage.failWrites(with: nil)
        let next = await fixture.controller.refresh(environment: .fleet, profileId: nil, forceRefresh: false)
        guard case .refreshed(let saved) = next else { Issue.record("expected refreshed, got \(next)"); return }
        #expect(saved.refresh_token == "RT4-new")
        #expect(await fixture.controller.activeToken(environment: .fleet)?.refresh_token == "RT4-new")
    }

    @Test("Sign-out that the store refuses throws, and the account stays")
    func logOutThrows() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        fixture.storage.failWrites(with: errSecInteractionNotAllowed)

        await #expect(throws: TokenStoreError.writeFailed(errSecInteractionNotAllowed)) {
            try await fixture.controller.logOut(environment: .owner)
        }
        #expect(await fixture.controller.activeToken(environment: .owner)?.refresh_token == "RT3")
    }

    @Test("A sign-in token the store refuses throws, for a new and for the active profile")
    func signInStoreThrows() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        fixture.storage.failWrites(with: errSecIO)
        let token = ControllerFixture.token("RT-signed-in", expiresAt: .now.addingTimeInterval(28800))

        for addAsNewProfile in [true, false] {
            await #expect(throws: TokenStoreError.writeFailed(errSecIO)) {
                try await fixture.controller.storeSignedInToken(token, environment: .fleet,
                                                                addAsNewProfile: addAsNewProfile)
            }
        }
        #expect(await fixture.controller.activeToken(environment: .fleet)?.refresh_token == "RT4")
    }

    @Test("Sign-out failure reaches the screen, like a refused profile delete")
    @MainActor
    func logOutFailureIsShown() async throws {
        let fixture = try ControllerFixture()
        defer { fixture.summary.tearDown() }
        let model = AuthViewModel(summaryPublisher: fixture.summary.publisher,
                                  announcer: AccessibilityAnnouncer { _ in },
                                  controller: fixture.controller)
        await model.loadTokens()
        fixture.storage.failWrites(with: errSecInteractionNotAllowed)

        model.logOut(environment: .owner)
        for _ in 0..<100 where model.toast == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.toast?.message == TokenStoreError.writeFailed(errSecInteractionNotAllowed).message)
        #expect(model.tokenV3?.refresh_token == "RT3")
    }
}
