import AppKit
import AVFoundation

/// Ein Video-Wallpaper: nahtlose Schleife ohne Ton, bildfüllend.
///
/// Zeigen mehrere Monitore dasselbe Video, teilen sie sich eine Wiedergabe (`SharedVideoPlayback`): das Video wird
/// nur einmal decodiert, jede Ansicht hat nur ihre eigene Ebene, die es zeigt.
final class VideoWallpaperView: NSView, WallpaperContent {
    private let playerLayer = AVPlayerLayer()
    private let videoURL: URL
    /// Die gemeinsame Wiedergabe, solange die Ansicht in einem Fenster liegt.
    private var playback: SharedVideoPlayback?
    private var paused = false

    init(wallpaper: Wallpaper, frame: NSRect) {
        videoURL = wallpaper.root.appendingPathComponent(wallpaper.entry)
        super.init(frame: frame)
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        layer = root
        wantsLayer = true

        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.frame = bounds
        playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        root.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("nicht aus einem Nib")
    }

    deinit {
        // Ein geschlossenes Fenster gibt seine Ansicht frei, ohne sie vorher aus dem Fenster zu nehmen
        guard let playback else { return }
        let id = ObjectIdentifier(self)
        MainActor.assumeIsolated { playback.release(id) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, playback == nil {
            let shared = SharedVideoPlayback.acquire(videoURL, for: self, paused: paused)
            playback = shared
            playerLayer.player = shared.player
        } else if window == nil, let shared = playback {
            playerLayer.player = nil
            shared.release(ObjectIdentifier(self))
            playback = nil
        }
    }

    func setPaused(_ paused: Bool) {
        self.paused = paused
        playback?.setPaused(paused, for: self)
    }

    func setFPSLimit(_ fps: Int) {
        // Videos laufen mit ihrer eigenen Bildrate.
    }

    func mouse(_ type: String, x: CGFloat, y: CGFloat, buttons: Int) {
        // Videos reagieren nicht auf die Maus.
    }

    func media(_ kind: String, _ payload: [String: Any]) {
        // Videos zeigen keinen Titel an.
    }

    func properties(_ values: [String: Any]) {
        // Videos haben keine Einstellungen.
    }

    func still(completion: @escaping (Data?) -> Void) {
        // Ein Bild vom Anfang der Schleife, in voller Auflösung des Videos
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: videoURL))
        generator.appliesPreferredTrackTransform = true
        generator.generateCGImageAsynchronously(for: CMTime(seconds: 0.5, preferredTimescale: 600)) { image, _, _ in
            let data = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) }
            DispatchQueue.main.async { completion(data) }
        }
    }

    func diagnose(force: Bool, completion: @escaping ([String: Any]) -> Void) {
        guard let playback else { return completion(["status": "kein Fenster"]) }
        let player = playback.player
        let item = player.currentItem
        completion([
            "status": item?.status == .readyToPlay ? "readyToPlay" : (item?.error?.localizedDescription ?? "not ready"),
            "rate": player.rate,
            "seconds": player.currentTime().seconds,
            "size": item.map { "\(Int($0.presentationSize.width))x\(Int($0.presentationSize.height))" } ?? "",
            "loops": playback.loopCount,
            "sharedBy": playback.userCount,
            "paused": paused,
        ])
    }
}

/// Eine Wiedergabe je Videodatei, gezählt nach den Ansichten, die sie zeigen. Ein AVPlayer darf mehrere
/// AVPlayerLayer bedienen; decodiert wird dabei nur einmal. Sie läuft, solange mindestens eine Ansicht nicht
/// pausiert ist, und wird mit der letzten Ansicht aufgelöst.
@MainActor
private final class SharedVideoPlayback {
    private static var all: [URL: SharedVideoPlayback] = [:]

    let player = AVQueuePlayer()
    private let url: URL
    private var looper: AVPlayerLooper?
    /// Ansicht → pausiert
    private var users: [ObjectIdentifier: Bool] = [:]

    var loopCount: Int { looper?.loopCount ?? 0 }
    var userCount: Int { users.count }

    private init(url: URL) {
        self.url = url
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        player.isMuted = true
        // Ein Hintergrundvideo darf den Ruhezustand der Monitore nicht verhindern
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    static func acquire(_ url: URL, for view: AnyObject, paused: Bool) -> SharedVideoPlayback {
        let playback = all[url] ?? SharedVideoPlayback(url: url)
        all[url] = playback
        playback.users[ObjectIdentifier(view)] = paused
        playback.update()
        return playback
    }

    func release(_ view: ObjectIdentifier) {
        users[view] = nil
        guard users.isEmpty else { return update() }
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        Self.all[url] = nil
    }

    func setPaused(_ paused: Bool, for view: AnyObject) {
        guard users[ObjectIdentifier(view)] != nil else { return }
        users[ObjectIdentifier(view)] = paused
        update()
    }

    private func update() {
        if users.values.contains(false) {
            if player.rate == 0 { player.play() }
        } else {
            player.pause()
        }
    }
}
