import AVFoundation
import UserNotifications

/// The alert sound. play() uses media audio, so the silent switch does not mute it.
/// It uses the media volume. Music gets quieter while it sounds.
/// Use from the main thread only.
final class Buzzer: NSObject, AVAudioPlayerDelegate {
    private let session = AVAudioSession.sharedInstance()
    private var player: AVAudioPlayer?

    /// The same buzzer for a notification, which follows the silent switch.
    let notificationSound: UNNotificationSound

    override init() {
        // iOS looks for notification sounds in Library/Sounds.
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds")
        let name = "buzzer.wav"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Must be readable while the phone is locked.
            try buzzerSound().write(to: folder.appendingPathComponent(name), options: [.atomic, .noFileProtection])
            notificationSound = UNNotificationSound(named: UNNotificationSoundName(name))
        } catch {
            notificationSound = .default
        }
        super.init()
    }

    /// Returns false if iOS refused to play it, for example during a phone call.
    func play() -> Bool {
        do {
            // Mixing with other audio is what lets it start while the phone is locked.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
            let p = try player ?? AVAudioPlayer(data: buzzerSound())
            p.delegate = self
            p.volume = 1
            p.currentTime = 0
            player = p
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
