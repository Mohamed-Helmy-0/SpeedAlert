import AVFoundation
import UserNotifications

/// The alert sound. play() uses media audio, so the silent switch does not mute it.
/// It uses the media volume. Music gets quieter while it sounds.
/// Use from the main thread only.
final class Buzzer: NSObject, AVAudioPlayerDelegate {
    private let session = AVAudioSession.sharedInstance()
    private var player: AVAudioPlayer?
    private var playerTone: Tone?

    /// The same tone for a notification, which follows the silent switch.
    func notificationSound(_ tone: Tone) -> UNNotificationSound {
        // iOS looks for notification sounds in Library/Sounds.
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds")
        let name = "tone-\(tone.rawValue).wav"
        let file = folder.appendingPathComponent(name)
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Must be readable while the phone is locked.
                try toneSound(tone).write(to: file, options: [.atomic, .noFileProtection])
            }
            return UNNotificationSound(named: UNNotificationSoundName(name))
        } catch {
            return .default
        }
    }

    /// Returns false if iOS refused to play it, for example during a phone call.
    func play(_ tone: Tone) -> Bool {
        do {
            // Mixing with other audio is what lets it start while the phone is locked.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
            if playerTone != tone { player?.stop(); player = nil }
            let p = try player ?? AVAudioPlayer(data: toneSound(tone))
            p.delegate = self
            p.volume = 1
            p.currentTime = 0
            player = p
            playerTone = tone
            if p.play() { return true }
        } catch { }
        stop()
        return false
    }

    func stop() {
        player?.stop()
        player = nil
        release()
    }

    /// Lets other audio return to its normal volume.
    private func release() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { if self.player?.isPlaying != true { self.release() } }
    }
}
