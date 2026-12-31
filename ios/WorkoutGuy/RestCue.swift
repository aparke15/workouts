import AudioToolbox
import AVFoundation
import SwiftUI

/// The end of a rest with the app open: web's three beeps, a vibration and a
/// VoiceOver message. RestAlerts decides when. Once the app has left the
/// screen, the notification does this instead.
@MainActor
final class RestCue {
    private var player: AVAudioPlayer?

    func play() {
        var message = AttributedString("Rest complete")
        // Not dropped when VoiceOver is in the middle of something else.
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
        // Mix with music and respect silent mode, as the interval timer does.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        player = try? AVAudioPlayer(data: TimerTone.data(880, duration: 0.2, repeats: 3))
        player?.play()
        // Unlike the sound, this also works in silent mode.
        Task {
            for pulse in 0..<3 {
                if pulse > 0 { try? await Task.sleep(for: .milliseconds(600)) }
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
    }
}
