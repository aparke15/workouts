import AVFoundation
import SwiftUI
import WorkoutDomain

/// An input aid only. Log set reads the editable field, never the clock.
struct TimedInput: View {
    @Binding var draft: String?
    @Binding var timer: SetTimer
    let goal: Double?
    let perSide: Bool
    let countdown: Int
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var phase

    private func clock(starting: Bool = false) -> Int64 {
        #if DEBUG
        // Freeze a tick in the UUID-scoped UI test without advancing rest or
        // workout time. The real timer still computes countdown and elapsed.
        if TrainingModel.testing, ProcessInfo.processInfo.arguments.contains("-testSetClock") {
            return starting ? 0 : 7250
        }
        #endif
        return Int64(Date.now.timeIntervalSince1970 * 1000)
    }

    private var delay: Int {
        #if DEBUG
        if TrainingModel.testing, ProcessInfo.processInfo.arguments.contains("-testSetCountdown") { return 10 }
        #endif
        return countdown
    }

    private var value: Double? { SetTimer.actual(draft: draft, goal: goal) }

    private var text: Binding<String> {
        Binding(get: { draft ?? RecordValue.numeric(goal ?? 0).entryText }, set: { draft = $0 })
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                step(up: false)
                VStack(spacing: 2) {
                    Text(perSide ? "Seconds per side" : "Seconds").font(.subheadline)
                    TextField("0", text: text)
                        .font(.title2.monospacedDigit()).multilineTextAlignment(.center)
                        .keyboardType(.decimalPad).focused($focused)
                        .accessibilityLabel(perSide ? "Actual seconds per side" : "Actual seconds")
                        .accessibilityIdentifier("actual.seconds")
                }.editsOnTap(reach: 0)
                step(up: true)
            }
            if value == nil {
                Text("Enter 0 to 100000 seconds.").font(.footnote)
            } else if let draft, draft.amount != value, let value {
                Text("Will log \(RecordValue.numeric(value).formatted) seconds.").font(.footnote)
            }
            if value != (goal ?? 0) {
                Button("Reset to goal") { draft = nil }
                    .buttonStyle(.borderless).frame(minHeight: 44)
            }
            if !timer.running {
                Button("Start timer", systemImage: "timer") {
                    focused = false
                    signal(timer.start(at: clock(starting: true), countdown: delay, goal: goal))
                }
                .accessibilityHint("Stop to fill seconds, then log the set.")
            } else if timer.remaining > 0 {
                Button("Get ready · \(timer.remaining) · Cancel") { timer = SetTimer() }
                    .accessibilityLabel("Cancel countdown").accessibilityValue("\(timer.remaining)")
            } else {
                let display = String(format: "%d:%02d", timer.elapsed / 60, timer.elapsed % 60)
                Button("\(display) · Stop timer") {
                    if let elapsed = timer.stop(at: clock()) { draft = String(elapsed) }
                }
                .monospacedDigit()
                .accessibilityLabel("Stop timer").accessibilityValue("\(timer.elapsed) seconds")
                .accessibilityHint("Fills the seconds field. Tap Log set to save.")
                if timer.reached { Label("Goal reached", systemImage: "checkmark.circle") }
                Text("Stop to fill seconds. Log set saves the number above.")
                    .font(.footnote).foregroundStyle(.themeDim)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .task(id: timer.running && phase == .active) {
            while timer.running && phase == .active && !Task.isCancelled {
                signal(timer.tick(at: clock(), goal: goal))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func step(up: Bool) -> some View {
        Button {
            guard let value else { return }
            draft = RecordValue.numeric(SetTimer.step(value, up: up)).entryText
        } label: {
            Image(systemName: up ? "plus" : "minus").frame(minWidth: 24, minHeight: 24)
        }
        .accessibilityLabel(up ? "Add five seconds" : "Subtract five seconds")
        .disabled(value == nil)
    }

    private func signal(_ cues: [SetTimer.Cue]) {
        for cue in cues {
            let message: String
            switch cue {
            case .ready(let n): message = "\(n)"
            case .start: message = "Start"
            case .goal: message = "Goal reached"
            }
            AccessibilityNotification.Announcement(message).post()
            TimerTone.play(Self.tone(cue))
        }
    }

    // Mono 16-bit PCM with the web countdown, start and double goal tones.
    private static func tone(_ cue: SetTimer.Cue) -> Data {
        let frequency = switch cue { case .ready: 660.0; default: 880.0 }
        let duration = cue == .goal ? 0.2 : cue == .start ? 0.45 : 0.12
        return TimerTone.data(frequency, duration: duration, repeats: cue == .goal ? 2 : 1)
    }
}

enum TimerTone {
    // The audio session can block while the system answers, so it stays off
    // the main thread. One queue keeps the cues in order.
    private static let queue = DispatchQueue(label: "TimerTone", qos: .userInitiated)
    /// Keeps the current tone alive while it plays. Used only on `queue`.
    nonisolated(unsafe) private static var player: AVAudioPlayer?

    static func play(_ tone: Data) {
        queue.async {
            // Mix with music and respect silent mode. Sound is optional.
            try? AVAudioSession.sharedInstance().setCategory(.ambient)
            player = try? AVAudioPlayer(data: tone)
            player?.play()
        }
    }

    static func data(_ frequency: Double, duration: Double, repeats: Int = 1) -> Data {
        let rate = 16000
        let frames = Int((duration + Double(repeats - 1) * 0.3) * Double(rate))
        var data = Data()
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        write(UInt32(36 + frames * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16)); write(UInt16(1)); write(UInt16(1))
        write(UInt32(rate)); write(UInt32(rate * 2)); write(UInt16(2)); write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(UInt32(frames * 2))
        for i in 0..<frames {
            let t = Double(i) / Double(rate)
            let offset = repeats > 1 ? t.truncatingRemainder(dividingBy: 0.3) : t
            let envelope = max(0, min(offset / 0.01, 1 - offset / duration))
            write(Int16(10000 * envelope * sin(2 * .pi * frequency * offset)))
        }
        return data
    }
}
