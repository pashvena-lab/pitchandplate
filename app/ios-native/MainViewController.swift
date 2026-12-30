import UIKit
import Capacitor

/// Pitch & Plate main screen. Registers the in-app live streaming plugin.
/// In Main.storyboard, set the Bridge View Controller's Custom Class to `MainViewController`.
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(PPStreamPlugin())
    }
}
