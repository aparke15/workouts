import Foundation

struct DemoPlayback {
    enum Angle: String, CaseIterable {
        case front = "Front", threeQuarter = "3/4", side = "Side", back = "Back"

        func radians(_ angles: DemoAngles) -> Double {
            switch self {
            case .front: 0
            case .threeQuarter: angles.side * angles.oblique
            case .side: angles.side * .pi/2
            case .back: angles.side * .pi
            }
        }
    }

    let loops: Bool
    let duration: Double
    private let angles: DemoAngles
    private(set) var playing: Bool
    private(set) var progress: Double
    private(set) var angle: Angle? = .threeQuarter
    private(set) var yaw: Double
    private var target: Double
    // Reduce Motion opens on a key pose. A movement that plays once still
    // starts from its setup, even if that pose is partway through.
    private var previewing: Bool
    var needsFrames: Bool { playing || yaw != target }

    init(track: DemoTrack, preview: Double? = nil, reduced: Bool) {
        loops = track.loop != false
        duration = Double(track.durationMs)/1000
        playing = !reduced
        progress = reduced ? (loops ? 0.25 : preview ?? 1) : 0
        previewing = reduced && !loops
        angles = track.angles
        yaw = Angle.threeQuarter.radians(angles)
        target = yaw
    }

    mutating func tick(_ elapsed: TimeInterval) {
        let dt = min(0.1,max(0,elapsed))
        if playing {
            progress += dt / duration
            if loops { progress.formTruncatingRemainder(dividingBy: 1) }
            else if progress >= 1 { seek(1) }
        }
        yaw += (target - yaw) * (1 - exp(-dt / 0.072))
        if abs(target - yaw) < 0.002 { yaw = target }
    }

    mutating func toggle() {
        playing.toggle()
        guard playing else { return }
        if !loops && (previewing || progress >= 1) { progress = 0 }
        previewing = false
    }

    mutating func seek(_ value: Double) {
        progress = min(1,max(0,value))
        playing = false
        previewing = false
    }

    mutating func reduceMotion() {
        playing = false
        yaw = target
    }

    mutating func orbit(_ choice: Angle, reduced: Bool) {
        angle = choice
        let delta = choice.radians(angles) - yaw
        target = yaw + atan2(sin(delta),cos(delta))
        if reduced { yaw = target }
    }

    mutating func drag(_ fraction: Double) {
        angle = nil
        yaw -= fraction * 2 * .pi
        target = yaw
    }
}
