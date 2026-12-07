//
//  AuthPreviewScenes.swift
//  AuthAppForTesla
//
//  The App Preview script (DRSFramer#140; DRSFramer docs/app-previews.md).
//  Debug-only, like the director beside it.
//
//  Every beat is a real tap through the app's own controls: copy the
//  access token, paste it into the JWT Inspector, run Test Your Token,
//  switch the Snippet Exporter's language, show the Fleet token's
//  details. The UI test (`PreviewTests`) plays the taps; each scene
//  here opens one beat for the test and waits until the test says the
//  beat is over, so the director's marks bracket the beats and its
//  slates frame the take for `drsframer preview record`.
//
//  The take seeds the screenshot fixtures (`ScreenshotHarness`, never
//  the keychain) and answers Test Your Token from the same canned
//  results the store screenshot shows: no network, no real account.
//

import SwiftUI

#if DEBUG
enum AuthPreviewScenes {
    /// The beats, in take order. `appstore.json` `previews[].scenes`
    /// names these ids.
    static let beats = ["home", "jwt", "test", "snippet", "fleet", "home-end"]

    static let all: [String: [PreviewScene]] = ["main": beats.map(beat)]

    /// Whether this launch is an App Preview take (the director's rule).
    static var isTake: Bool {
        PreviewDirectorModifier.scenario(arguments: ProcessInfo.processInfo.arguments, scenarios: all) != nil
    }

    /// How long Test Your Token's canned run takes in a take: about as
    /// long as the two read-only calls take on a good connection.
    static let testRunSeconds = 1.4

    /// How long one beat may take before the director gives up on the
    /// test and moves on (the take then fails on its own QA).
    private static let beatTimeout: Duration = .seconds(40)

    private static func beat(_ id: String) -> PreviewScene {
        PreviewScene(id) { _ in
            guard let handshake = PreviewBeatHandshake.current else { return }
            handshake.open(id)
            await handshake.waitUntilDone(id, timeout: beatTimeout)
        }
    }
}

/// The files the director and the UI test pass each other, beside the
/// timeline: `go-<beat>` from the director, `done-<beat>` from the test.
/// The simulator's app and the test runner both see the host's path.
struct PreviewBeatHandshake {
    let directory: URL

    static var current: PreviewBeatHandshake? {
        guard let timeline = ProcessInfo.processInfo.environment["PREVIEW_TIMELINE_FILE"] else { return nil }
        return PreviewBeatHandshake(directory: URL(filePath: timeline + ".beats"))
    }

    func open(_ beat: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(beat.utf8).write(to: directory.appending(path: "go-\(beat)"), options: .atomic)
    }

    func waitUntilDone(_ beat: String, timeout: Duration) async {
        let done = directory.appending(path: "done-\(beat)").path(percentEncoded: false)
        let deadline = ContinuousClock.now + timeout
        while !FileManager.default.fileExists(atPath: done), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
#endif

extension View {
    /// The App Preview director at the root (debug builds only; inert
    /// unless launched with `enable-testing preview-<scenario>`).
    func authPreviewDirector() -> some View {
        #if DEBUG
        modifier(PreviewDirectorModifier(scenarios: AuthPreviewScenes.all))
        #else
        self
        #endif
    }
}
