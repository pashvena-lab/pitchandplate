# Pitch & Plate iPhone app: in-app live streaming

The Pitch & Plate website wrapped as an iPhone app (Capacitor). The club taps **🔴 Go live on YouTube** and the phone streams its camera with the score bar on top, straight to YouTube. PRISM is not needed.

## How it works

| Part | File | What it does |
|---|---|---|
| Website (the whole app) | `../index.html` | Scoring, clubs and food, plus it **draws the score bar** as a 1280×720 transparent PNG after every ball |
| App shell | `package.json`, `capacitor.config.json`, `copy-web.js` | Packages the website into an iPhone app |
| Plugin bridge | `ios-native/CapacitorView.swift` | Web calls `PPStream.start / setOverlay / switchCamera / setMuted / show / stop` |
| Camera + streamer | `ios-native/CapacitorView.swift` | Opens the camera, lays the score PNG on top, and sends it to YouTube with **HaishinKit** |
| Registers the plugin | `ios-native/CapacitorView.swift` | Tells Capacitor about the plugin |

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
3. **Add HaishinKit 2** (the streaming engine)
   Xcode → **File → Add Package Dependencies…** → paste `https://github.com/shogo4405/HaishinKit.swift` → Dependency Rule **Up to Next Major Version: 2.3.3** → **Add Package** → set **HaishinKit** and **RTMPHaishinKit** to target **App** (all others **None**).
   HaishinKit 1.9 does not build with Xcode 26, so use 2.3 or newer.
4. **Put in the streaming code and the camera/mic permissions** (paste in Terminal):
   ```bash
   cd ~/Downloads/pitchandplate-main/app && cp ios-native/CapacitorView.swift ios/App/App/CapacitorView.swift && cd ios/App/App && plutil -insert NSCameraUsageDescription -string "Pitch and Plate uses the camera to stream your match live." Info.plist ; plutil -insert NSMicrophoneUsageDescription -string "Pitch and Plate records ground sound for the live stream." Info.plist ; echo DONE
   ```
   `ios-native/CapacitorView.swift` is one file with everything: the main screen, the plugin and the camera streamer.
5. **Build**: in Xcode press **⌘B**. It should say **Build Succeeded**.
6. **Signing**
   Click **App** (blue icon) → **Signing & Capabilities** → Team: your Apple ID.
7. **Run on the iPhone**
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
| "Command SwiftCompile failed" inside HaishinKit | HaishinKit 1.9 is too old for Xcode 26. Remove it and add **2.3.3** (Up to Next Major) with **HaishinKit** + **RTMPHaishinKit**. |
| "PPStream is not implemented" | Step 5 was missed: `CapacitorView.swift` must return `MainViewController()` |
| Camera is black | Step 6 was missed, or permission was refused: iPhone **Settings → Pitch & Plate → Camera / Microphone** |
| Status stays on "Connecting" | Wrong stream key, or live streaming isn't enabled on the YouTube channel yet (24 h wait) |
| Stream is choppy | Weak 4G. Move the phone or use 5G or Wi-Fi. The app drops to 1.5 Mbps by itself. |
| Phone gets hot | Use a power bank and keep the phone out of direct sun |

## Next steps (optional)

- **Android**: the same plugin using **RootEncoder** (`RtmpCamera2` + `ImageObjectFilterRender` for the overlay).
- **No stream key**: sign in to YouTube once and create the live event automatically (YouTube Data API `liveBroadcasts.insert` + `liveStreams.insert` + `bind`).
- **App Store**: Apple Developer account → Xcode **Product → Archive** → TestFlight.

## Keep the stream alive when you leave the app

iPhone pauses the camera in the background. This keeps the connection and sound going so YouTube doesn't end the live; the camera resumes when you come back:
```bash
plutil -insert UIBackgroundModes -json '["audio"]' ~/Downloads/pitchandplate-main/app/ios/App/App/Info.plist
```

## YouTube sign-in (Go live with one tap, no stream key)

1. Open **console.cloud.google.com** with the Google account that owns the YouTube channel → create a project **Pitch and Plate**.
2. **APIs & Services → Library** → search **YouTube Data API v3** → **Enable**.
3. **Google Auth Platform → Branding**: app name *Pitch & Plate*, support email. **Audience**: External, then under **Test users** add every Google account that will sign in (up to 100).
4. **Clients → Create client** → type **iOS** → Bundle ID `ie.pitchandplate.app` → **Create** → copy the **Client ID** (ends in `.apps.googleusercontent.com`).
5. Add it to the app (Terminal):
   ```bash
   plutil -insert PPGoogleClientID -string "PASTE-CLIENT-ID" ~/Downloads/pitchandplate-main/app/ios/App/App/Info.plist
   ```
6. Press **▶ Run** in Xcode. In the app: **▾ menu → Go live → Sign in with YouTube**.

While the Google project is in **Testing**, Google asks clubs to sign in again every 7 days. Publishing the project (Google verification of the YouTube permission) removes that.
