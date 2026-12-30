// Pitch & Plate iPhone app: main screen + in-app YouTube live streaming with the score overlay.
// Capacitor 9 (SwiftUI) + HaishinKit 2.3.x (products: HaishinKit and RTMPHaishinKit).
// This one file replaces ios/App/App/CapacitorView.swift.
import SwiftUI
import UIKit
import AVFoundation
import VideoToolbox
import AuthenticationServices
import CryptoKit
import Security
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
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ytStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ytSignIn", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ytSignOut", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ytCreateLive", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ytEndLive", returnType: CAPPluginReturnPromise)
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

    // MARK: YouTube account (sign in once, then Go live creates the YouTube event by itself)

    @objc func ytStatus(_ call: CAPPluginCall) {
        let yt = PPYouTube.shared
        call.resolve(["configured": !yt.clientID.isEmpty, "signedIn": yt.isSignedIn, "channel": yt.channelTitle ?? ""])
    }

    @objc func ytSignIn(_ call: CAPPluginCall) {
        Task { @MainActor in
            do {
                PPYouTube.shared.anchor = self.bridge?.viewController?.view.window
                let channel = try await PPYouTube.shared.signIn()
                call.resolve(["channel": channel])
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }

    @objc func ytSignOut(_ call: CAPPluginCall) {
        PPYouTube.shared.signOut()
        call.resolve()
    }

    @objc func ytCreateLive(_ call: CAPPluginCall) {
        let title = call.getString("title") ?? "Pitch & Plate live cricket"
        let privacy = call.getString("privacy") ?? "public"
        Task {
            do {
                let info = try await PPYouTube.shared.createLive(title: title, privacy: privacy)
                call.resolve(info)
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }

    @objc func ytEndLive(_ call: CAPPluginCall) {
        let id = call.getString("broadcastId") ?? ""
        Task {
            await PPYouTube.shared.endLive(broadcastId: id)
            call.resolve()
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
    private var isConnecting = false
    private var wasLive = false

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
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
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
        startSilence()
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

        // iPhone stops the camera when you leave the app. When you come back, restart it and reconnect.
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.addObserver(self, selector: #selector(appWentAway), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appCameBack), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    private var wentAway = false
    private var keepAliveTask: Task<Void, Never>?
    private let silenceEngine = AVAudioEngine()
    private let silencePlayer = AVAudioPlayerNode()
    private var silenceStarted = false

    /// Plays silence on the phone so iPhone keeps the app running when you switch apps.
    private func startSilence() {
        guard !silenceStarted else { return }
        let format = silenceEngine.mainMixerNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) else { return }
        buffer.frameLength = buffer.frameCapacity
        silenceEngine.attach(silencePlayer)
        silenceEngine.connect(silencePlayer, to: silenceEngine.mainMixerNode, format: format)
        do { try silenceEngine.start() } catch { return }
        silencePlayer.scheduleBuffer(buffer, at: nil, options: .loops)
        silencePlayer.play()
        silenceStarted = true
    }

    private func stopSilence() {
        keepAliveTask?.cancel()
        guard silenceStarted else { return }
        silencePlayer.stop()
        silenceEngine.stop()
        silenceStarted = false
    }

    @objc private func appWentAway() {
        guard !stopping, !serverURL.isEmpty else { return }
        wentAway = true
        // The camera and mic stop in the background. Keep sending quiet sound so YouTube doesn't end the live.
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else { return }
            while !Task.isCancelled {
                guard let self, !self.stopping else { return }
                if let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410) {
                    quiet.frameLength = 4_410
                    await self.stream.append(quiet, when: AVAudioTime(hostTime: mach_absolute_time()))
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    @objc private func appCameBack() {
        guard !stopping, !serverURL.isEmpty, wentAway else { return }
        wentAway = false
        keepAliveTask?.cancel()
        report("reconnecting: back in the app")
        Task {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try? session.setActive(true)
            // The camera was cut off by iPhone: switch it fully off and on again so the picture moves.
            await mixer.stopRunning()
            try? await mixer.attachVideo(nil, track: 0)
            try? await mixer.attachVideo(camera(position), track: 0)
            try? await mixer.attachAudio(AVCaptureDevice.default(for: .audio))
            await mixer.startRunning()
            // Still connected (the app kept the sound going in the background)? Then the camera restart is enough.
            if wasLive, await connection.connected {
                report("live")
                return
            }
            // Otherwise start a fresh connection; YouTube carries on in the same live video if it's within a few minutes.
            wasLive = false
            isConnecting = false
            retries = 1          // makes connect() close the old connection first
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
        NotificationCenter.default.removeObserver(self)
        stopSilence()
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
        guard !stopping, !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        if retries > 0 { try? await connection.close() }
        do {
            _ = try await connection.connect(serverURL)
        } catch {
            await reconnect(reason: "Can't reach YouTube: \(Self.describe(error))")
            return
        }
        do {
            _ = try await stream.publish(streamKey)
            retries = 0
            wasLive = true
            report("live")
        } catch {
            await reconnect(reason: "YouTube refused the stream key: \(Self.describe(error))")
        }
    }

    private static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        return text.count > 140 ? String(text.prefix(140)) + "…" : text
    }

    /// If YouTube drops the connection after we were live, try again.
    private func watchConnection() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            guard let self else { return }
            for await status in await self.connection.status {
                if self.stopping { return }
                if self.wasLive, !self.isConnecting,
                   status.code == RTMPConnection.Code.connectClosed.rawValue || status.code == RTMPConnection.Code.connectFailed.rawValue {
                    self.wasLive = false
                    await self.reconnect(reason: "Connection dropped")
                }
            }
        }
    }

    /// Weak signal at the ground: wait, lower the quality, try again (up to 10 times).
    private func reconnect(reason: String) async {
        guard !stopping else { return }
        retries += 1
        if retries > 10 { report("error: \(reason)"); return }
        report("reconnecting: \(reason)")
        var video = await stream.videoSettings
        video.bitRate = min(video.bitRate, 1_500_000)
        try? await stream.setVideoSettings(video)
        try? await Task.sleep(nanoseconds: UInt64(min(retries * 2, 10)) * 1_000_000_000)
        isConnecting = false
        await connect()
    }

    private func report(_ state: String) {
        statusLabel.text = state == "live" ? "● LIVE" : state.prefix(1).uppercased() + state.dropFirst()
        statusLabel.numberOfLines = 3
        statusLabel.adjustsFontSizeToFitWidth = true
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


// MARK: - YouTube sign-in and live events (YouTube Data API v3, OAuth with PKCE, no server needed)

enum PPYTError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

/// Stores the YouTube sign-in safely in the iPhone Keychain.
enum PPKeychain {
    private static let service = "ie.pitchandplate.youtube"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String?, for account: String) {
        SecItemDelete(base(account) as CFDictionary)
        guard let value else { return }
        var add = base(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

final class PPYouTube: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = PPYouTube()

    weak var anchor: UIWindow?
    private var session: ASWebAuthenticationSession?
    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private let defaults = UserDefaults.standard

    /// iOS OAuth client ID from Google Cloud, saved in Info.plist as PPGoogleClientID.
    var clientID: String { (Bundle.main.object(forInfoDictionaryKey: "PPGoogleClientID") as? String ?? "").trimmingCharacters(in: .whitespaces) }
    private var redirectScheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }
    private var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    var isSignedIn: Bool { PPKeychain.get("refresh") != nil }
    var channelTitle: String? { defaults.string(forKey: "pp.yt.channel") }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    // MARK: Sign in / out

    @MainActor
    func signIn() async throws -> String {
        guard !clientID.isEmpty else { throw PPYTError.message("YouTube sign-in is not set up yet (PPGoogleClientID is missing in Info.plist).") }
        let verifier = Self.randomString(64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/youtube"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        guard let authURL = comps.url else { throw PPYTError.message("Could not start sign-in.") }

        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: authURL, callbackURLScheme: redirectScheme) { url, error in
                if let url { cont.resume(returning: url) }
                else { cont.resume(throwing: PPYTError.message("YouTube sign-in was cancelled.")) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            self.session = s
            if !s.start() { cont.resume(throwing: PPYTError.message("Could not open the Google sign-in page.")) }
        }

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value { throw PPYTError.message("Google said: \(err)") }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw PPYTError.message("No sign-in code came back from Google.") }

        let tokens = try await tokenRequest([
            "code": code,
            "client_id": clientID,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": verifier
        ])
        guard let refresh = tokens["refresh_token"] as? String else { throw PPYTError.message("Google did not return a long-term sign-in. Please try again.") }
        PPKeychain.set(refresh, for: "refresh")
        saveAccess(tokens)

        let channel = try await fetchChannelTitle()
        defaults.set(channel, forKey: "pp.yt.channel")
        return channel
    }

    func signOut() {
        PPKeychain.set(nil, for: "refresh")
        accessToken = nil
        accessExpiry = .distantPast
        for key in ["pp.yt.channel", "pp.yt.streamId", "pp.yt.ingest", "pp.yt.key"] { defaults.removeObject(forKey: key) }
    }

    // MARK: Live events

    /// Creates a YouTube live event, links our camera stream to it and returns where to send the video.
    func createLive(title: String, privacy: String) async throws -> [String: Any] {
        var stream = try await reusableStream()
        let start = ISO8601DateFormatter().string(from: Date())
        let broadcast = try await api("POST", "liveBroadcasts", ["part": "snippet,status,contentDetails"], [
            "snippet": ["title": String(title.prefix(100)), "scheduledStartTime": start],
            "status": ["privacyStatus": privacy, "selfDeclaredMadeForKids": false],
            "contentDetails": ["enableAutoStart": true, "enableAutoStop": true, "latencyPreference": "low",
                               "monitorStream": ["enableMonitorStream": false]]
        ])
        guard let broadcastId = broadcast["id"] as? String else { throw PPYTError.message("YouTube did not create the live event.") }
        do {
            _ = try await api("POST", "liveBroadcasts/bind", ["id": broadcastId, "part": "id,contentDetails", "streamId": stream.id], nil)
        } catch {
            // The saved camera stream may have been deleted on YouTube: make a new one and try once more.
            for key in ["pp.yt.streamId", "pp.yt.ingest", "pp.yt.key"] { defaults.removeObject(forKey: key) }
            stream = try await reusableStream()
            _ = try await api("POST", "liveBroadcasts/bind", ["id": broadcastId, "part": "id,contentDetails", "streamId": stream.id], nil)
        }
        return ["url": stream.url, "key": stream.key, "broadcastId": broadcastId, "watchUrl": "https://youtu.be/\(broadcastId)"]
    }

    func endLive(broadcastId: String) async {
        guard !broadcastId.isEmpty else { return }
        _ = try? await api("POST", "liveBroadcasts/transition", ["broadcastStatus": "complete", "id": broadcastId, "part": "status"], nil)
    }

    private func reusableStream() async throws -> (id: String, url: String, key: String) {
        if let id = defaults.string(forKey: "pp.yt.streamId"), let url = defaults.string(forKey: "pp.yt.ingest"), let key = defaults.string(forKey: "pp.yt.key") {
            return (id, url, key)
        }
        let s = try await api("POST", "liveStreams", ["part": "snippet,cdn,contentDetails"], [
            "snippet": ["title": "Pitch & Plate camera"],
            "cdn": ["frameRate": "30fps", "ingestionType": "rtmp", "resolution": "720p"],
            "contentDetails": ["isReusable": true]
        ])
        guard let id = s["id"] as? String,
              let cdn = s["cdn"] as? [String: Any],
              let info = cdn["ingestionInfo"] as? [String: Any],
              let url = info["ingestionAddress"] as? String,
              let key = info["streamName"] as? String else { throw PPYTError.message("YouTube did not return a stream key.") }
        defaults.set(id, forKey: "pp.yt.streamId")
        defaults.set(url, forKey: "pp.yt.ingest")
        defaults.set(key, forKey: "pp.yt.key")
        return (id, url, key)
    }

    private func fetchChannelTitle() async throws -> String {
        let r = try await api("GET", "channels", ["part": "snippet", "mine": "true"], nil)
        let items = r["items"] as? [[String: Any]] ?? []
        guard let snippet = items.first?["snippet"] as? [String: Any], let title = snippet["title"] as? String else {
            throw PPYTError.message("This Google account has no YouTube channel yet. Create one on YouTube first.")
        }
        return title
    }

    // MARK: Network helpers

    private func validAccessToken() async throws -> String {
        if let token = accessToken, accessExpiry > Date().addingTimeInterval(60) { return token }
        guard let refresh = PPKeychain.get("refresh") else { throw PPYTError.message("Sign in to YouTube first.") }
        do {
            let tokens = try await tokenRequest(["client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token"])
            saveAccess(tokens)
        } catch {
            signOut()
            throw PPYTError.message("Your YouTube sign-in has expired. Please sign in again.")
        }
        guard let token = accessToken else { throw PPYTError.message("Sign in to YouTube first.") }
        return token
    }

    private func saveAccess(_ tokens: [String: Any]) {
        accessToken = tokens["access_token"] as? String
        let seconds = (tokens["expires_in"] as? Double) ?? Double(tokens["expires_in"] as? Int ?? 3600)
        accessExpiry = Date().addingTimeInterval(seconds)
    }

    private func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = (comps.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode >= 300 {
            throw PPYTError.message((json["error_description"] as? String) ?? (json["error"] as? String) ?? "Google sign-in failed (\(http.statusCode)).")
        }
        return json
    }

    private func api(_ method: String, _ path: String, _ query: [String: String], _ body: [String: Any]?) async throws -> [String: Any] {
        let token = try await validAccessToken()
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/\(path)")!
        comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode >= 300 {
            let err = json["error"] as? [String: Any]
            var message = (err?["message"] as? String) ?? "YouTube error \(http.statusCode)."
            if message.lowercased().contains("live streaming") || message.lowercased().contains("not enabled") {
                message = "Live streaming is not switched on for this YouTube channel yet. Open YouTube Studio → Create → Go live once (it can take 24 hours the first time)."
            }
            throw PPYTError.message(message)
        }
        return json
    }

    private static func randomString(_ length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
