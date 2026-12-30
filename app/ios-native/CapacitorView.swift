// Pitch & Plate iPhone app: main screen + in-app YouTube live streaming with the score overlay.
// Capacitor 9 (SwiftUI) + HaishinKit 2.3.x (products: HaishinKit and RTMPHaishinKit).
// This one file replaces ios/App/App/CapacitorView.swift.
import SwiftUI
import UIKit
import AVFoundation
import VideoToolbox
import Capacitor
import HaishinKit
import RTMPHaishinKit

public struct CapacitorView: UIViewControllerRepresentable {
    public func makeUIViewController(context: Context) -> CAPBridgeViewController {
        MainViewController()
    }

    public func updateUIViewController(_ vc: CAPBridgeViewController, context: Context) {}
}

/// Pitch & Plate main screen. Registers the in-app live streaming plugin.
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(PPStreamPlugin())
    }
}

/// The bridge between the web app and the native camera + YouTube streamer.
/// Web side calls: PPStream.start / setOverlay / switchCamera / setMuted / show / stop
/// Web side listens: "status" { state: connecting | live | reconnecting | error: … } and "stopped"
@objc(PPStreamPlugin)
public class PPStreamPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "PPStreamPlugin"
    public let jsName = "PPStream"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setOverlay", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "switchCamera", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setMuted", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "show", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise)
    ]

    private var streamVC: PPStreamViewController?

    @objc func start(_ call: CAPPluginCall) {
        guard let url = call.getString("url"), let key = call.getString("key"), !key.isEmpty else {
            call.reject("Missing YouTube server or stream key"); return
        }
        let bitrate = call.getInt("bitrate") ?? 2_500_000
        DispatchQueue.main.async {
            if self.streamVC != nil { call.reject("Already live"); return }
            let vc = PPStreamViewController()
            vc.onStatus = { [weak self] state in self?.notifyListeners("status", data: ["state": state]) }
            vc.onStopped = { [weak self] in
                self?.streamVC = nil
                self?.notifyListeners("stopped", data: [:])
            }
            vc.modalPresentationStyle = .fullScreen
            self.streamVC = vc
            self.bridge?.viewController?.present(vc, animated: true) {
                vc.startStreaming(url: url, key: key, bitrate: bitrate)
                call.resolve()
            }
        }
    }

    /// png = base64 PNG, 1280x720, transparent, drawn by the web app after every ball.
    @objc func setOverlay(_ call: CAPPluginCall) {
        guard let b64 = call.getString("png"), let data = Data(base64Encoded: b64), let image = UIImage(data: data) else {
            call.reject("Bad overlay image"); return
        }
        DispatchQueue.main.async {
            self.streamVC?.setOverlay(image)
            call.resolve()
        }
    }

    @objc func switchCamera(_ call: CAPPluginCall) {
        DispatchQueue.main.async { self.streamVC?.switchCamera(); call.resolve() }
    }

    @objc func setMuted(_ call: CAPPluginCall) {
        let muted = call.getBool("muted") ?? false
        DispatchQueue.main.async { self.streamVC?.setMuted(muted); call.resolve() }
    }

    /// Bring the camera screen back after the user tapped "Score" (stream keeps running underneath).
    @objc func show(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let vc = self.streamVC else { call.reject("Not live"); return }
            if vc.presentingViewController == nil {
                self.bridge?.viewController?.present(vc, animated: true) { call.resolve() }
            } else { call.resolve() }
        }
    }

    @objc func stop(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.streamVC?.stopStreaming()
            call.resolve()
        }
    }
}

/// Full-screen camera with the Pitch & Plate score bar on top, streamed to YouTube (RTMP).
final class PPStreamViewController: UIViewController {
    var onStatus: ((String) -> Void)?
    var onStopped: (() -> Void)?

    private let mixer = MediaMixer()
    private let connection = RTMPConnection()
    private lazy var stream = RTMPStream(connection: connection)
    private let preview = MTHKView(frame: .zero)
    @ScreenActor private var overlay: ImageScreenObject?
    private var position: AVCaptureDevice.Position = .back
    private var serverURL = ""
    private var streamKey = ""
    private var bitrate = 2_500_000
    private var retries = 0
    private var stopping = false
    private var muted = false
    private var statusTask: Task<Void, Never>?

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
        muteButton.setTitle("Mute", for: .normal)
        style(muteButton)
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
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
        self.bitrate = bitrate
        UIApplication.shared.isIdleTimerDisabled = true

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? session.setActive(true)
        report("connecting")

        Task {
            // Offscreen mode lets us draw the score bar on top of the camera.
            var mixerSettings = await mixer.videoMixerSettings
            mixerSettings.mode = .offscreen
            await mixer.setVideoMixerSettings(mixerSettings)
            await mixer.setSessionPreset(.hd1280x720)
            await mixer.setVideoOrientation(.landscapeRight)
            try? await mixer.setFrameRate(30)
            await configureScreen()

            try? await mixer.attachVideo(camera(position), track: 0)
            try? await mixer.attachAudio(AVCaptureDevice.default(for: .audio))
            await mixer.addOutput(stream)
            await mixer.startRunning()
            await mixer.addOutput(preview)

            // YouTube settings: 1280x720, ~2.5 Mbps, keyframe every 2 s, AAC 128 kbps.
            var video = await stream.videoSettings
            video.videoSize = CGSize(width: 1280, height: 720)
            video.bitRate = bitrate
            video.maxKeyFrameIntervalDuration = 2
            video.profileLevel = kVTProfileLevel_H264_Main_AutoLevel as String
            try? await stream.setVideoSettings(video)
            var audio = await stream.audioSettings
            audio.bitRate = 128 * 1000
            try? await stream.setAudioSettings(audio)

            watchConnection()
            await connect()
        }
    }

    /// The score bar layer: a full-frame transparent picture laid over the camera.
    @ScreenActor
    private func configureScreen() async {
        let screen = await mixer.screen
        screen.size = CGSize(width: 1280, height: 720)
        let image = ImageScreenObject(id: "pp-score")
        image.size = CGSize(width: 1280, height: 720)
        try? screen.addChild(image)
        overlay = image
    }

    func setOverlay(_ image: UIImage) {
        guard let cgImage = image.cgImage else { return }
        let ciImage = CIImage(cgImage: cgImage)
        Task { @ScreenActor in
            self.overlay?.ciImage = ciImage
        }
    }

    func switchCamera() {
        position = position == .back ? .front : .back
        let device = camera(position)
        Task { try? await mixer.attachVideo(device, track: 0) }
    }

    func setMuted(_ value: Bool) {
        muted = value
        muteButton.setTitle(value ? "Unmute" : "Mute", for: .normal)
        Task {
            var settings = await mixer.audioMixerSettings
            settings.isMuted = value
            await mixer.setAudioMixerSettings(settings)
        }
    }

    func stopStreaming() {
        stopping = true
        statusTask?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        Task {
            _ = try? await stream.close()
            try? await connection.close()
            await mixer.stopRunning()
            try? await mixer.attachVideo(nil, track: 0)
            try? await mixer.attachAudio(nil)
            let done: () -> Void = { [weak self] in _ = self?.onStopped?() }
            if self.presentingViewController != nil { self.dismiss(animated: true, completion: done) } else { done() }
        }
    }

    private func connect() async {
        guard !stopping else { return }
        do {
            _ = try await connection.connect(serverURL)
            _ = try await stream.publish(streamKey)
            retries = 0
            report("live")
        } catch {
            await reconnect()
        }
    }

    /// If YouTube drops the connection, try again.
    private func watchConnection() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            guard let self else { return }
            for await status in await self.connection.status {
                if self.stopping { return }
                if status.code == RTMPConnection.Code.connectClosed.rawValue || status.code == RTMPConnection.Code.connectFailed.rawValue {
                    await self.reconnect()
                }
            }
        }
    }

    /// Weak signal at the ground: wait, lower the quality, try again (up to 10 times).
    private func reconnect() async {
        guard !stopping else { return }
        retries += 1
        if retries > 10 { report("error: lost connection"); return }
        report("reconnecting")
        var video = await stream.videoSettings
        video.bitRate = min(video.bitRate, 1_500_000)
        try? await stream.setVideoSettings(video)
        try? await Task.sleep(nanoseconds: UInt64(min(retries * 2, 10)) * 1_000_000_000)
        await connect()
    }

    private func report(_ state: String) {
        statusLabel.text = state == "live" ? "● LIVE" : state.capitalized
        statusLabel.textColor = state == "live" ? UIColor(red: 1, green: 0.3, blue: 0.3, alpha: 1) : .white
        onStatus?(state)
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
