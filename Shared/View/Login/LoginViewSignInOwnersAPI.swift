//
//  LoginViewSignInOwnersAPI.swift
//  AuthAppForTesla
//
//  Created by Nila on 20.02.21.
//

import SwiftUI
import TeslaAuthKit
import os

private let aftOAuthLogger = Logger(subsystem: "dk.kimhansen.AuthAppForTesla", category: "oauth")

struct LoginViewSignInOwnersAPI: View {
    @Bindable var model: AuthViewModel
    /// When `true`, a successful sign-in creates a brand-new profile
    /// instead of replacing the active profile's token.
    var addAsNewProfile: Bool = false
    /// Region picker selection. Local @State is fine — once the user
    /// taps "Sign in with Tesla" the value is captured into the
    /// model's in-flight OAuth snapshot, so a parent rebuild after
    /// the sheet opens can't lose it.
    @State private var region: TokenRegion = .global

    var body: some View {
        VStack(spacing: AppSpacing.sm) {
            Text("Choose login region")
            Picker("Region", selection: $region) {
                ForEach(TokenRegion.allCases) { region in
                    Text(region.rawValue.capitalized).tag(region)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // No sign-out first: the stored profile is replaced only after
            // a successful code exchange, so an offline attempt or a
            // cancelled sheet never loses the account (#49).
            Button("Sign in with Tesla") {
                authenticateV3()
            }
            .buttonStyle(.glass(.regular.tint(Color("TeslaRed"))))
            .foregroundStyle(.white)
            .accessibilityIdentifier("loginButton")
            .padding(.top, AppSpacing.xs)
        }
        .padding(.horizontal, AppSpacing.lg)
        .padding(.vertical, AppSpacing.md)
        .sheet(item: $model.ownersAuth) { auth in
            AuthWebView(session: auth.session) { result in
                handleAuthResult(result, auth: auth)
            }
        }
    }

    private func authenticateV3() {
        logOAuth("authenticateV3: entered")
        Task {
            logOAuth("authenticateV3: task started")
            guard let oauthInfo = await AuthController.shared.buildOAuthURLV3(
                region: region,
                redirectUrl: kTeslaRedirectUri
            ) else {
                // Previously a bare `return`: no toast, no log. That is
                // why a failure here presents as the app hanging on the
                // login screen forever rather than reporting anything —
                // which is exactly what Mac App Review saw in 2022.
                logOAuth("authenticateV3: buildOAuthURLV3 returned nil")
                model.showToast(.error("Could not build authorization URL."))
                return
            }
            logOAuth("authenticateV3: built URL host=\(oauthInfo.url.host() ?? "nil")")

            let session = TeslaAuthSession(
                url: oauthInfo.url,
                redirectUrl: kTeslaRedirectUri
            )
            logOAuth("authenticateV3: TeslaAuthSession created")

            model.ownersAuth = OwnersAuthInFlight(
                url: oauthInfo.url,
                codeVerifier: oauthInfo.codeVerifier,
                state: oauthInfo.state,
                region: region,
                addAsNewProfile: addAsNewProfile,
                session: session
            )
            logOAuth("authenticateV3: ownersAuth set — sheet should present now")
        }
    }

    private func handleAuthResult(_ result: Result<URL, Error>, auth: OwnersAuthInFlight) {
        switch result {
        case .success(let url):
            logOAuth("redirect URL: \(url.absoluteString)")
            let code: String
            switch OAuthRedirect.authorizationCode(from: url, expectedState: auth.state) {
            case .success(let value):
                code = value
            case .failure(let error):
                logOAuth("redirect refused: \(error)")
                model.ownersAuth = nil
                model.showToast(.error(Self.message(for: error)))
                return
            }
            logOAuth("extracted code prefix: \(String(code.prefix(20)))… length=\(code.count)")
            logOAuth("codeVerifier length=\(auth.codeVerifier.count) prefix=\(String(auth.codeVerifier.prefix(10)))…")
            Task {
                let token: Token?
                do throws(TokenStoreError) {
                    token = try await AuthController.shared.exchangeCodeV3(
                        code,
                        codeVerifier: auth.codeVerifier,
                        region: auth.region,
                        addAsNewProfile: auth.addAsNewProfile
                    )
                } catch {
                    // Tesla signed the person in, but the token couldn't be saved (#76).
                    model.report(error)
                    model.ownersAuth = nil
                    return
                }
                logOAuth("exchangeCodeV3 returned \(token == nil ? "nil" : "token \(String(token!.access_token.prefix(20)))…")")
                if token != nil {
                    await model.loadTokens()
                } else {
                    model.showToast(.error("Sign-in failed: could not exchange authorization code."))
                }
                model.ownersAuth = nil
            }
        case .failure(let error):
            logOAuth("auth result failure: \(error)")
            model.showToast(.error("Sign-in failed: \(error.localizedDescription)"))
            model.ownersAuth = nil
        }
    }

    /// The toast for a redirect that was not exchanged.
    static func message(for error: OAuthRedirectError) -> String {
        switch error {
        case .stateMismatch: String(localized: "Sign-in failed: unexpected response.")
        case .missingCode: String(localized: "Sign-in failed: no authorization code received.")
        case .authorizationError(let description): String(localized: "Sign-in failed: \(description)")
        }
    }

    private func logOAuth(_ message: String) {
        #if DEBUG
        aftOAuthLogger.notice("[AFT-OAUTH] \(message)")
        LiveTestLog.shared.append(message)
        #endif
    }
}

#Preview {
    LoginViewSignInOwnersAPI(model: AuthViewModel())
}
