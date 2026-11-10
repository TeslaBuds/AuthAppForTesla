//
//  AuthViewModel+RefreshToast.swift
//  AuthAppForTesla
//
//  The toast after "refresh everything" (#49, #50, #76).
//

import Foundation
import TeslaAuthKit

extension AuthViewModel {
    /// The toast after "refresh everything": success only when every
    /// refresh that was attempted succeeded.
    static func toast(owners: TokenRefreshOutcome, fleet: TokenRefreshOutcome) -> Toast? {
        let outcomes = [(String(localized: "Owners API"), owners), (String(localized: "Fleet API"), fleet)]
        let refused = outcomes.compactMap { name, outcome -> String? in
            if case .needsSignIn(_, let reason) = outcome { return "\(name): \(reason)" }
            return nil
        }
        if !refused.isEmpty {
            let reasons = refused.joined(separator: "; ")
            return .error(String(localized: "Tesla refused a refresh token. Sign in again to replace it. (\(reasons))"))
        }
        if let error = outcomes.lazy.compactMap({ _, outcome -> TokenStoreError? in
            if case .refreshedUnsaved(_, let error) = outcome { return error }
            return nil
        }).first {
            return .error(String(localized: "A refreshed token couldn't be saved. \(error.message)"))
        }
        if outcomes.contains(where: { if case .offline = $0.1 { true } else { false } }) {
            return .error(String(localized: "Couldn't reach Tesla. Your saved tokens are unchanged."))
        }
        // A token that was merely current (a launch that found nothing
        // due, #59) is not news.
        if outcomes.contains(where: { if case .refreshed = $0.1 { true } else { false } }) {
            return .success(String(localized: "Tokens refreshed successfully."))
        }
        return nil
    }
}
