// PreviewDirector.swift — DRSFramer App Preview harness, app side.
//
// Copy into the app target unchanged (DRSFramer templates/preview-harness,
// docs/app-previews.md). Debug-only: nothing here ships in the App Store
// binary.
//
// The app runs the preview's timeline, not the UI test: XCUITest waits for
// idle and taps late, so its timing is not repeatable. The director moves the
// app's own injected state on its own clock and logs every scene boundary.
// `drsframer preview build` finds the magenta start slate in the recording,
// converts every logged mark to a video time, and cuts the scenes.
//
// Wire it once at the root:
//
//     ContentView()
//         .modifier(PreviewDirectorModifier(scenarios: AppPreviewScenes.all))
//
// and write the scenes against the app's own fake services:
//
//     enum AppPreviewScenes {
//         static let all: [String: [PreviewScene]] = ["main": main]
//         static let main: [PreviewScene] = [
//             PreviewScene("tilted") { stage in await stage.hold(3) },
//             PreviewScene("roll") { stage in
//                 await stage.animate(over: 5) { p in model.roll = 2 * (1 - p) }
//             },
//         ]
//     }
//
// iPhone Duo previews (DRSFramer#119) put posture changes BETWEEN scenes:
//
//     static let duo: [PreviewScene] = [
//         PreviewScene("cover") { stage in await stage.hold(4) },
//         .posture(.open),                 // the host unfolds the simulator
//         PreviewScene("inner") { stage in await stage.hold(4) },
//         .posture(.rotatePortrait),
//         PreviewScene("upright") { stage in await stage.hold(4) },
//         .posture(.close),
//         PreviewScene("back") { stage in await stage.hold(3) },
//     ]
//
// The director asks the host (capture.sh → scripts/duo-take-recorder.sh) to
// run `duoctl <posture>`, waits for its answer, then shows a short magenta
// slate so `preview build` can sync the new recording segment. The app keeps
// its state across the fold; the cut lands on the fold.

#if DEBUG
import SwiftUI

/// One scripted scene. `run` changes the app's injected state and returns
/// when the scene is over. Its `id` is what appstore.json `scenes[].id` names.
struct PreviewScene: Sendable {
    let id: String
    let run: @MainActor @Sendable (PreviewStage) async -> Void

    init(_ id: String, run: @escaping @MainActor @Sendable (PreviewStage) async -> Void) {
        self.id = id
        self.run = run
    }
}

/// An iPhone Duo posture: what the host runs as `duoctl -d <udid> <posture>`.
enum PreviewPosture: String, Sendable {
    case close, open, half
    case rotatePortrait = "rotate portrait"
    case rotateLandscape = "rotate landscape"
}

extension PreviewScene {
    /// A posture change between two scenes of an iPhone Duo preview. Not a
    /// scene to name in appstore.json: the cut jumps from the scene before
    /// to the scene after, on the display that is active then.
    static func posture(_ posture: PreviewPosture) -> PreviewScene {
        PreviewScene("posture-\(posture.rawValue.replacing(" ", with: "-"))") { stage in await stage.posture(posture) }
    }
}

/// One logged scene boundary in the director's timeline.
struct PreviewMark: Codable, Sendable {
    let scene: String
    let event: String
    /// Seconds since the start slate ended. Written as `t`, which is what
    /// `drsframer preview build` reads.
    let time: Double

    enum CodingKeys: String, CodingKey {
        case scene, event
        case time = "t"
    }
}

/// The director's clock, slates and log.
@MainActor @Observable
final class PreviewStage {
    typealias Mark = PreviewMark

    struct Timeline: Codable, Sendable {
        let version: Int
        let scenario: String
        let slateSeconds: Double
        let captureSpeed: Double
        let marks: [Mark]
        /// Why the director stopped early (a posture the host did not apply).
        let error: String?
    }

    /// Slow capture (appstore.json `harness.captureSpeed`): every `hold` and
    /// `animate` runs 1/speed times longer, and `drsframer preview build`
    /// speeds the footage back up — fewer frames per second for a busy host
    /// to render. Script durations stay in real-life seconds.
    let captureSpeed: Double = {
        let raw = Double(ProcessInfo.processInfo.environment["PREVIEW_CAPTURE_SPEED"] ?? "") ?? 1
        return min(1, max(0.05, raw))
    }()

    /// Full-screen sync colour while non-nil.
    var slate: Color?
    private(set) var marks: [Mark] = []
    private(set) var error: String?
    private var origin = ContinuousClock.now
    private var cues = 0

    static let slateSeconds = 0.6
    /// How often `animate` steps: every display frame at 60 Hz.
    static let frameInterval = Duration.milliseconds(16)

    var now: Double { (ContinuousClock.now - origin) / .seconds(1) }

    func mark(_ scene: String, _ event: String) {
        marks.append(Mark(scene: scene, event: event, time: now))
    }

    /// Holds the current state for `seconds` of script time.
    func hold(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds / captureSpeed))
    }

    /// Calls `step` with progress 0…1 every frame for `seconds`, on the
    /// director's clock — so the motion is identical in every take. The last
    /// call is always exactly 1.
    func animate(
        over seconds: Double,
        curve: (Double) -> Double = PreviewStage.smoothstep,
        _ step: (Double) -> Void
    ) async {
        let start = now
        let length = seconds / captureSpeed
        while true {
            let progress = min(1, (now - start) / length)
            step(curve(progress))
            if progress >= 1 { return }
            try? await Task.sleep(for: Self.frameInterval)
        }
    }

    /// Asks the host to fold, unfold or rotate the iPhone Duo simulator and
    /// waits for its answer (a file the host writes), then shows the sync
    /// slate for the new recording segment. On no answer the director stops
    /// and the take fails QA — it never hangs. Use `PreviewScene.posture`.
    func posture(_ posture: PreviewPosture) async {
        guard error == nil else { return }
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["PREVIEW_CUE_DIR"].map({ URL(filePath: $0) }) else {
            error = "posture \"\(posture.rawValue)\" needs an iPhone Duo take "
                + "(PREVIEW_CUE_DIR from drsframer preview record)"
            return
        }
        cues += 1
        await closeSegment()
        mark("posture", posture.rawValue)
        do {
            try Data(posture.rawValue.utf8).write(to: dir.appending(path: "cue-\(cues)"), options: .atomic)
        } catch {
            self.error = "cannot write cue \(cues): \(error.localizedDescription)"
            return
        }
        let ack = dir.appending(path: "ack-\(cues)")
        let timeout = Double(env["PREVIEW_CUE_TIMEOUT"] ?? "") ?? 45
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !FileManager.default.fileExists(atPath: ack.path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline else {
                error = "the host did not answer posture \"\(posture.rawValue)\" within \(Int(timeout)) s"
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let answer = (try? String(contentsOf: ack, encoding: .utf8)) ?? ""
        guard answer.hasPrefix("ok") else {
            error = "the host could not apply posture \"\(posture.rawValue)\": \(answer)"
            return
        }
        slate = Color(red: 1, green: 0, blue: 1) // brand-lint: allow no_invented_colour — segment sync slate
        try? await Task.sleep(for: .seconds(Self.slateSeconds))
        slate = nil
        mark("slate", "end")
    }

    /// How long the segment's closing frames stay up (`closeSegment`).
    static let tailSeconds = 0.12

    /// Ends the segment being recorded on fresh frames. `simctl recordVideo`
    /// writes a frame only when the screen changes, and stopping it adds
    /// none, so a recording stopped by a posture cue ends at the screen's last
    /// change: a tool that settled 1.2 s before the cue lost that settled
    /// second (Beacon 1.1.1: the inner Diagnose verdict, 4.4 s of a 5.3 s
    /// segment). After the scene has ended (`tailSeconds` of the settled
    /// screen, so a sync a frame off never cuts into the flash), one yellow
    /// flash and the app again give the settled screen its real length in the
    /// file. Yellow is neither the start (magenta) nor the end (cyan) slate,
    /// and it lies after the scene's end mark, so no cut ever holds it.
    private func closeSegment() async {
        try? await Task.sleep(for: .seconds(Self.tailSeconds))
        slate = Color(red: 1, green: 1, blue: 0) // brand-lint: allow no_invented_colour — segment tail frame
        try? await Task.sleep(for: .seconds(Self.tailSeconds))
        slate = nil
        try? await Task.sleep(for: .seconds(Self.tailSeconds))
    }

    nonisolated static func smoothstep(_ progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// Settle → magenta slate → scenes → cyan slate → write the timeline.
    func run(scenario: String, scenes: [PreviewScene], settle: Double = 1.5) async {
        try? await Task.sleep(for: .seconds(settle))
        slate = Color(red: 1, green: 0, blue: 1) // brand-lint: allow no_invented_colour — start slate
        try? await Task.sleep(for: .seconds(Self.slateSeconds))
        slate = nil
        origin = .now
        mark("slate", "end")
        for scene in scenes where error == nil {
            mark(scene.id, "start")
            await scene.run(self)
            mark(scene.id, "end")
        }
        mark("endslate", "start")
        slate = Color(red: 0, green: 1, blue: 1) // brand-lint: allow no_invented_colour — end slate
        try? await Task.sleep(for: .seconds(Self.slateSeconds))
        let timeline = Timeline(version: 1, scenario: scenario, slateSeconds: Self.slateSeconds,
                                captureSpeed: captureSpeed, marks: marks, error: error)
        let path = ProcessInfo.processInfo.environment["PREVIEW_TIMELINE_FILE"]
        let url = path.map { URL(filePath: $0) } ?? URL.cachesDirectory.appending(path: "drs-preview-timeline.json")
        try? JSONEncoder().encode(timeline).write(to: url, options: .atomic)
    }
}

/// Root modifier: inert unless launched with `enable-testing preview-<scenario>`.
struct PreviewDirectorModifier: ViewModifier {
    let scenarios: [String: [PreviewScene]]
    @State private var stage = PreviewStage()

    /// The one rule for "this launch is an App Preview take": `enable-testing`
    /// and `preview-<scenario>` for a scenario the app has. Everything that
    /// behaves differently in a take (the director here, an app's paced fake
    /// services) asks this, so the two can never disagree.
    nonisolated static func scenario(
        arguments: [String],
        scenarios: [String: [PreviewScene]]
    ) -> (name: String, scenes: [PreviewScene])? {
        guard arguments.contains("enable-testing"),
              let argument = arguments.first(where: { $0.hasPrefix("preview-") }) else { return nil }
        let name = String(argument.dropFirst("preview-".count))
        guard let scenes = scenarios[name] else { return nil }
        return (name, scenes)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if let slate = stage.slate {
                    slate.ignoresSafeArea()
                }
            }
            .task {
                guard let take = Self.scenario(arguments: ProcessInfo.processInfo.arguments,
                                               scenarios: scenarios) else { return }
                await stage.run(scenario: take.name, scenes: take.scenes)
            }
    }
}
#endif
