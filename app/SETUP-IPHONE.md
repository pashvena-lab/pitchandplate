# Pitch & Plate iPhone app: in-app live streaming

The Pitch & Plate website wrapped as an iPhone app (Capacitor). The club taps **🔴 Go live on YouTube** and the phone streams its camera with the score bar on top, straight to YouTube. PRISM is not needed.

## How it works

| Part | File | What it does |
|---|---|---|
| Website (the whole app) | `../index.html` | Scoring, clubs and food, plus it **draws the score bar** as a 1280×720 transparent PNG after every ball |
| App shell | `package.json`, `capacitor.config.json`, `copy-web.js` | Packages the website into an iPhone app |
| Plugin bridge | `ios-native/PPStreamPlugin.swift` | Web calls `PPStream.start / setOverlay / switchCamera / setMuted / show / stop` |
| Camera + streamer | `ios-native/PPStreamViewController.swift` | Opens the camera, lays the score PNG on top, and sends it to YouTube with **HaishinKit** |
| Registers the plugin | `ios-native/MainViewController.swift` | Tells Capacitor about the plugin |

Video settings: 1280×720, 30 fps, 2.5 Mbps, keyframe every 2 s, AAC 128 kbps. If the signal drops, it reconnects automatically at 1.5 Mbps.

## What you need

| Item | Notes |
|---|---|
| A Mac with **Xcode** (free, App Store) | Xcode 16 or newer |
| **Node.js** LTS | https://nodejs.org |
| An iPhone and its cable | For testing |
| Apple ID | Free is fine for testing on your own phone. Apple Developer (€99/year) is needed for TestFlight or the App Store. |
| YouTube channel with live streaming switched on | YouTube Studio → Create → Go live. The first time, YouTube asks for phone verification and then takes **24 hours**. |

## One-time setup on the Mac

1. **Get the code**
   ```bash
   git clone https://github.com/pashvena-lab/pitchandplate.git
   cd pitchandplate/app
   ```
2. **Install and create the iPhone project**
   ```bash
   npm install
   npm run web
   npx cap add ios
   npx cap open ios
   ```
   Xcode opens.
3. **Add HaishinKit** (the streaming engine)
   Xcode → **File → Add Package Dependencies…** → paste `https://github.com/shogo4405/HaishinKit.swift` → Dependency rule **Up to Next Minor Version: 1.9.0** → **Add Package** → tick **HaishinKit** for target **App**.
4. **Copy the 3 Swift files into the iPhone project**
   ```bash
   cp ~/Downloads/pitchandplate-main/app/ios-native/*.swift ~/Downloads/pitchandplate-main/app/ios/App/App/
   ```
5. **Use the new main screen and add the permissions** (Capacitor 9 uses SwiftUI, so there is no storyboard). Paste this in Terminal:
   ```bash
   cd ~/Downloads/pitchandplate-main/app/ios/App/App && sed -i '' 's/        CAPBridgeViewController()/        MainViewController()/' CapacitorView.swift && /usr/libexec/PlistBuddy -c "Add :NSCameraUsageDescription string Pitch and Plate uses the camera to stream your match live." Info.plist && /usr/libexec/PlistBuddy -c "Add :NSMicrophoneUsageDescription string Pitch and Plate records ground sound for the live stream." Info.plist && echo DONE
   ```
6. **Add the 3 Swift files to Xcode**: right-click the grey **App** folder → **Add Files to "App"…** → select `MainViewController.swift`, `PPStreamPlugin.swift` and `PPStreamViewController.swift` → target **App** → **Add**.
7. **Signing**
   Click **App** (blue icon) → **Signing & Capabilities** → Team: your Apple ID.
8. **Run on the iPhone**
   Plug in the iPhone, choose it at the top of Xcode, and press **▶ Run**.
   On the iPhone (first time only): **Settings → Privacy & Security → Developer Mode → On**. With a free Apple ID, also go to **Settings → General → VPN & Device Management → Trust**.

## Going live (match day)

1. Open the app → **Club login** → club menu (▾) → **🔴 Go live on YouTube (in app)**.
2. Pick a **score bar style** (Pitch, Night, Amber, Royal, Clean).
3. Paste the **YouTube stream key** once (YouTube Studio → Create → Go live → Stream → Stream key). The phone remembers it.
4. Tap **Start live stream**. The camera opens in landscape, and after about 5 seconds the status says **● LIVE**.
5. Camera screen buttons: **Score** (go back to the app to score; the stream keeps going), **Switch** (front/back), **Mute**, **End**.
6. When you're in the app, the red **● LIVE · Show camera** pill at the top brings the camera back.

The score bar updates by itself every time the scorer taps a ball (from the same phone or another phone). It also shows **FOUR!**, **SIX!** and **WICKET!** pop-ups for 3 seconds.

## After changing the website

```bash
cd pitchandplate && git pull
cd app && npm run web && npx cap copy ios
```
Then press **▶ Run** in Xcode again.

## If something goes wrong

| Problem | Fix |
|---|---|
| Xcode errors in `PPStreamViewController.swift` | Check that HaishinKit is **1.9.x**. Version 2.x changed its API, so choose "Up to Next Minor: 1.9.0". |
| "PPStream is not implemented" | Step 5 was missed: `CapacitorView.swift` must return `MainViewController()` |
| Camera is black | Step 6 was missed, or permission was refused: iPhone **Settings → Pitch & Plate → Camera / Microphone** |
| Status stays on "Connecting" | Wrong stream key, or live streaming isn't enabled on the YouTube channel yet (24 h wait) |
| Stream is choppy | Weak 4G. Move the phone or use 5G or Wi-Fi. The app drops to 1.5 Mbps by itself. |
| Phone gets hot | Use a power bank and keep the phone out of direct sun |

## Next steps (optional)

- **Android**: the same plugin using **RootEncoder** (`RtmpCamera2` + `ImageObjectFilterRender` for the overlay).
- **No stream key**: sign in to YouTube once and create the live event automatically (YouTube Data API `liveBroadcasts.insert` + `liveStreams.insert` + `bind`).
- **App Store**: Apple Developer account → Xcode **Product → Archive** → TestFlight.
