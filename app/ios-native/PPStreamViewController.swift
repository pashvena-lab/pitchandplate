import UIKit
import AVFoundation
import HaishinKit

/// Full-screen camera with the Pitch & Plate score bar on top, streamed to YouTube (RTMP).
/// Built for HaishinKit 1.9.x (Swift Package: https://github.com/shogo4405/HaishinKit.swift, "Up to Next Minor" from 1.9.0).
final class PPStreamViewController: UIViewController {
    var onStatus: ((String) -> Void)?
    var onStopped: (() -> Void)?

    private let connection = RTMPConnection()
    private lazy var stream = RTMPStream(connection: connection)
    private let preview = MTHKView(frame: .zero)
    private let overlay = ImageScreenObject()
    private var position: AVCaptureDevice.Position = .back
    private var serverURL = ""
    private var streamKey = ""
    private var retries = 0
    private var stopping = false
    private var muted = false

    private let statusLabel = UILabel()
    private let muteButton = UIButton(type: .system)

    // Landscape only, like a TV camera.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        preview.videoGravity = .resizeAspect
        preview.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            preview.topAnchor.constraint(equalTo: view.topAnchor),
            preview.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        statusLabel.text = "Connecting…"
        statusLabel.textColor = .white
        statusLabel.font = .boldSystemFont(ofSize: 15)
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        statusLabel.layer.cornerRadius = 14
        statusLabel.clipsToBounds = true
        statusLabel.textAlignment = .center

        let scoreButton = makeButton("Score", #selector(minimize))
        let switchButton = makeButton("Switch", #selector(switchTapped))
        muteButton.setTitle("Mute", for: .normal); style(muteButton); muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
        let endButton = makeButton("End", #selector(endTapped))
        endButton.backgroundColor = UIColor(red: 0.85, green: 0.11, blue: 0.24, alpha: 1)

        let bar = UIStackView(arrangedSubviews: [statusLabel, scoreButton, switchButton, muteButton, endButton])
        bar.axis = .horizontal
        bar.spacing = 10
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 110)
        ])
    }

    // MARK: - Streaming

    func startStreaming(url: String, key: String, bitrate: Int) {
        serverURL = url
        streamKey = key
        UIApplication.shared.isIdleTimerDisabled = true

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)

        // YouTube settings: 1280x720, 30 fps, ~2.5 Mbps, keyframe every 2 s, AAC 128 kbps.
        stream.sessionPreset = .hd1280x720
        stream.frameRate = 30
        stream.videoOrientation = .landscapeRight
        var video = stream.videoSettings
        video.videoSize = CGSize(width: 1280, height: 720)
        video.bitRate = bitrate
        video.maxKeyFrameIntervalDuration = 2
        stream.videoSettings = video
        var audio = stream.audioSettings
        audio.bitRate = 128 * 1000
        stream.audioSettings = audio

        stream.attachAudio(AVCaptureDevice.default(for: .audio))
        stream.attachCamera(camera(position))
        preview.attachStream(stream)

        // The score bar layer: a full-frame transparent PNG laid over the camera.
        overlay.size = CGSize(width: 1280, height: 720)
        try? stream.screen.addChild(overlay)

        connection.addEventListener(.rtmpStatus, selector: #selector(rtmpStatus(_:)), observer: self)
        connection.addEventListener(.ioError, selector: #selector(rtmpError(_:)), observer: self)
        report("connecting")
        connection.connect(serverURL)
    }

    func setOverlay(_ image: UIImage) {
        overlay.cgImage = image.cgImage
    }

    func switchCamera() {
        position = position == .back ? .front : .back
        stream.attachCamera(camera(position))
    }

    func setMuted(_ value: Bool) {
        muted = value
        stream.hasAudio = !value
        muteButton.setTitle(value ? "Unmute" : "Mute", for: .normal)
    }

    func stopStreaming() {
        stopping = true
        stream.close()
        connection.close()
        stream.attachCamera(nil)
        stream.attachAudio(nil)
        connection.removeEventListener(.rtmpStatus, selector: #selector(rtmpStatus(_:)), observer: self)
        connection.removeEventListener(.ioError, selector: #selector(rtmpError(_:)), observer: self)
        UIApplication.shared.isIdleTimerDisabled = false
        let done = { [weak self] in self?.onStopped?() }
        if presentingViewController != nil { dismiss(animated: true, completion: done) } else { done() }
    }

    @objc private func rtmpStatus(_ notification: Notification) {
        let event = Event.from(notification)
        guard let data = event.data as? ASObject, let code = data["code"] as? String else { return }
        switch code {
        case RTMPConnection.Code.connectSuccess.rawValue:
            retries = 0
            stream.publish(streamKey)
        case RTMPStream.Code.publishStart.rawValue:
            report("live")
        case RTMPConnection.Code.connectFailed.rawValue, RTMPConnection.Code.connectClosed.rawValue:
            reconnect()
        default:
            break
        }
    }

    @objc private func rtmpError(_ notification: Notification) { reconnect() }

    /// Weak signal at the ground: wait, lower the quality, try again (up to 10 times).
    private func reconnect() {
        guard !stopping else { return }
        retries += 1
        if retries > 10 { report("error: lost connection"); return }
        report("reconnecting")
        var video = stream.videoSettings
        video.bitRate = min(video.bitRate, 1_500_000)
        stream.videoSettings = video
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(retries * 2, 10))) { [weak self] in
            guard let self = self, !self.stopping else { return }
            self.connection.connect(self.serverURL)
        }
    }

    private func report(_ state: String) {
        DispatchQueue.main.async {
            self.statusLabel.text = state == "live" ? "● LIVE" : state.capitalized
            self.statusLabel.textColor = state == "live" ? UIColor(red: 1, green: 0.3, blue: 0.3, alpha: 1) : .white
            self.onStatus?(state)
        }
    }

    // MARK: - Buttons

    @objc private func minimize() { dismiss(animated: true) }          // stream keeps running; web calls PPStream.show() to come back
    @objc private func switchTapped() { switchCamera() }
    @objc private func muteTapped() { setMuted(!muted) }
    @objc private func endTapped() {
        let alert = UIAlertController(title: "End the live stream?", message: "The video stays on YouTube.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep streaming", style: .cancel))
        alert.addAction(UIAlertAction(title: "End", style: .destructive) { [weak self] _ in self?.stopStreaming() })
        present(alert, animated: true)
    }

    private func camera(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    private func makeButton(_ title: String, _ action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        style(b)
        b.addTarget(self, action: action, for: .touchUpInside)
        return b
    }

    private func style(_ b: UIButton) {
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .boldSystemFont(ofSize: 15)
        b.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        b.layer.cornerRadius = 14
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
    }
}
