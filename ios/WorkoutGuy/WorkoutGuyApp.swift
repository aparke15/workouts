import SwiftUI

@main
struct WorkoutGuyApp: App {
    #if DEBUG
    private let checkingLaunch = ProcessInfo.processInfo.arguments.contains("-checkOfflineLaunch")

    init() {
        if checkingLaunch {
            precondition(URLProtocol.registerClass(LaunchNetworkGuard.self))
        }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Image(systemName: "dumbbell.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("workout guy")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("home.title")
                    #if DEBUG
                    .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                    #endif
                Text("No workouts yet")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding()
        }
    }
}

#if DEBUG
/// Stop a guarded launch before Foundation can send an HTTP request.
private final class LaunchNetworkGuard: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "https" || request.url?.scheme == "http"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { fatalError("Unexpected HTTP request during offline launch") }
    override func stopLoading() {}
}
#endif
