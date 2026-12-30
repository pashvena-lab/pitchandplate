import Foundation
import UIKit
import Capacitor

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
