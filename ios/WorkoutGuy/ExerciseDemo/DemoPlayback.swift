import Foundation

struct DemoPlayback {
    enum Angle: String, CaseIterable {
        case front = "Front", threeQuarter = "3/4", side = "Side", back = "Back"
        var radians: Double {
            switch self {
            case .front: 0
            case .threeQuarter: .pi/4
            case .side: .pi/2
            case .back: .pi
            }
        }
    }

    let loops: Bool
    let duration: Double
    private(set) var playing: Bool
    private(set) var progress: Double
    private(set) var angle: Angle? = .threeQuarter
    private(set) var yaw = Angle.threeQuarter.radians
    private var target = Angle.threeQuarter.radians
    var needsFrames: Bool { playing || yaw != target }

    init(track: DemoTrack, reduced: Bool) {
        loops = track.loop != false
        duration = Double(track.durationMs)/1000
        playing = !reduced
        progress = reduced ? (loops ? 0.25 : 1) : 0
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
        if !playing && !loops && progress >= 1 { progress = 0 }
        playing.toggle()
    }

    mutating func seek(_ value: Double) {
        progress = min(1,max(0,value))
        playing = false
    }

    mutating func reduceMotion() {
        playing = false
        yaw = target
    }

    mutating func orbit(_ choice: Angle, reduced: Bool) {
        angle = choice
        let delta = choice.radians - yaw
        target = yaw + atan2(sin(delta),cos(delta))
        if reduced { yaw = target }
    }

    mutating func drag(_ fraction: Double) {
        angle = nil
        yaw -= fraction * 2 * .pi
        target = yaw
    }
}
