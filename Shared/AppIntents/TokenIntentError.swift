//
//  TokenIntentError.swift
//  AuthAppForTesla
//
//  Why a token intent could not return a token (#75). Every token intent
//  — Get, Refresh, and the expiration lookups — fails with one of these,
//  never with an empty result, so a Shortcut stops with a reason the
//  person can act on instead of passing an empty token along.
//

import Foundation
import TeslaAuthKit
import AppIntents

enum TokenIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    /// No account for this API is stored on this device.
    case noToken(LoginEnvironment)
    /// The account the Shortcut picked is not on this device (grants are
    /// device-bound since #71, so each device signs in on its own).
    case accountNotOnDevice(LoginEnvironment)
    /// Tesla refused the refresh token; signing in again replaces it.
    case needsSignIn(LoginEnvironment, reason: String)
    /// Tesla could not be reached, and the stored token is not current.
    case offline(LoginEnvironment, reason: String)
    /// The stored token carries no expiration date.
    case unknownExpiry(LoginEnvironment)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noToken(.owner):
            "There is no stored Owners API token. Open Auth for Tesla to sign in."
        case .noToken(.fleet):
            "There is no stored Fleet API token. Open Auth for Tesla to sign in."
        case .accountNotOnDevice(.owner):
            "This Owners API account isn't signed in on this device. Open Auth for Tesla to sign in."
        case .accountNotOnDevice(.fleet):
            "This Fleet API account isn't signed in on this device. Open Auth for Tesla to sign in."
        case .needsSignIn(.owner, let reason):
            "Tesla no longer accepts the Owners API refresh token (\(reason)). Open Auth for Tesla to sign in again."
        case .needsSignIn(.fleet, let reason):
            "Tesla no longer accepts the Fleet API refresh token (\(reason)). Open Auth for Tesla to sign in again."
        case .offline(.owner, let reason):
            "Couldn't reach Tesla to refresh the Owners API token (\(reason)). Try again when you're online."
        case .offline(.fleet, let reason):
            "Couldn't reach Tesla to refresh the Fleet API token (\(reason)). Try again when you're online."
        case .unknownExpiry(.owner):
            "The stored Owners API token has no expiration date."
        case .unknownExpiry(.fleet):
            "The stored Fleet API token has no expiration date."
        }
    }
}
