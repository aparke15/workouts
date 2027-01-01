import AudioToolbox
import SwiftUI

/// The end of a rest with the app open: web's three beeps, a vibration and a
/// VoiceOver message. RestAlerts decides when. Once the app has left the
/// screen, the notification does this instead.
@MainActor
final class RestCue {
    func play() {
        var message = AttributedString("Rest complete")
        // Not dropped when VoiceOver is in the middle of something else.
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
        TimerTone.play(TimerTone.data(880, duration: 0.2, repeats: 3))
        // Unlike the sound, this also works in silent mode.
        Task {
            for pulse in 0..<3 {
                if pulse > 0 { try? await Task.sleep(for: .milliseconds(600)) }
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
    }
}
