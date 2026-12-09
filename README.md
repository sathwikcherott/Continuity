<p align="center"><img src="docs/media/project-banner.svg" width="100%" alt="Continuity — A private local link between your Android phone and Mac."></p>

<h1 align="center">Continuity</h1>
<p align="center">A private local link between your Android phone and Mac.</p>
<p align="center"><kbd>macOS 13+</kbd> &nbsp; <kbd>Android 14+</kbd> &nbsp; <kbd>Swift</kbd> &nbsp; <kbd>Kotlin</kbd></p>

Continuity pairs one Android phone with a Mac and connects them directly over your local network or USB. Its core supports pinned TLS 1.3 pairing and reconnection, bidirectional unlimited plain-text clipboard sync, streamed file transfers, notification mirroring, SMS, contacts, gallery browsing, and USB/Wi-Fi screen mirroring — with no cloud relay.

## What this source supports

| Capability | Behavior and limits |
| --- | --- |
| Pairing & reconnect | QR or pasted offer code, short-lived pairing tokens, pinned TLS 1.3 identity, Bonjour/NSD discovery, and manual IP/port fallback |
| Files | Bidirectional chunked streaming with no app file-size limit, SHA-256 verification, progress, cancellation, and saving to `Downloads / Continuity` |
| Clipboard | Unlimited bidirectional plain-text sync (single-frame ≤ 4 KB, chunked streaming above 4 KB); Android upload via focused sync, Quick Settings tile, or **Copy to Mac** selection action |
| Screen mirroring | **USB** (`scrcpy` helper with docked window controls) and **Wi-Fi** (dedicated macOS popup window via `MediaProjection` + volume controls, with optional Android Accessibility service for remote touch/keys) |
| Photos & video | USB ADB and wireless MediaStore gallery browsing, thumbnails, original downloads, and temporary video preview playback |
| Phone integration | Live notification mirroring/dismissal, desktop banners, SMS viewing & direct sending (permission-gated), local contact sync, battery readout, and Do Not Disturb control |
| UI | Material 3 / Google Workspace-inspired Light & Dark UI across macOS (SwiftUI/AppKit) and Android (Jetpack Compose) |

## Connection and transfer architecture

```mermaid
flowchart TD
    Pair["QR or pasted pairing code"] --> Trust["Saved identity and certificate pin"]
    Discover["Bonjour or explicit address"] --> TLS["Authenticated local TLS connection"]
    Trust --> TLS
    TLS --> Text["Text, SMS, notifications, and chunked clipboard"]
    TLS --> Mirror["Wi-Fi screen frames and remote input"]
    TLS --> Files["Chunked file transfer"]
    Files --> Verify["Size and checksum verification"]
    Verify --> Save["Downloads / Continuity"]
```

Everything moves directly between the paired devices on your local network or USB link without any cloud backend. Interrupted file transfers discard partial data and do not resume automatically.

## Requirements

| App | Requirements | Entry point |
| --- | --- | --- |
| Mac | macOS 13+, Homebrew `sdl3` & `ffmpeg` (for `build-app.sh` scrcpy helper), Swift 6 toolchain for Swift Testing | `macOS/Package.swift` |
| Phone | Android 14+, Android SDK 34 and JDK 17 | `android/settings.gradle` |

## Build locally

On macOS:

```sh
brew install sdl3 ffmpeg
cd macOS
swift test
./build-app.sh
open build/Continuity.app
```

The script downloads checksum-pinned scrcpy 5.0.1 assets, compiles the native mirroring helper, and signs `Continuity.app` ad hoc for local use. Pass `CONTINUITY_SIGN_IDENTITY` for a consistent signing identity across builds. The app requests Local Network access when macOS applies that permission.

Open `android/` in Android Studio and select JDK 17 as the Gradle JDK, or use the included Gradle 8.7 wrapper with SDK 34 and JDK 17 installed. First-time dependency resolution needs access to the configured Google and Maven repositories.

```sh
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
```

Use `-PpasteOnly=true` to compile without the optional camera scanner library. Both builds support pasting a pairing code.

If the project lives in a cloud-synced folder (like iCloud `Documents`), point the app's generated files at a dedicated local directory outside it:

```sh
./gradlew "-PcontinuityAppBuildDir=$(mktemp -d)/continuity-android" :app:assembleDebug :app:testDebugUnitTest
```

## Pair and verify on your devices

1. Put the phone and Mac on the same network with local discovery enabled. Open both apps.
2. Select **Create pairing code** on the Mac. On the phone, tap **Scan Mac QR code** or paste the Mac's pairing code into the pairing field. A code expires after two minutes and generating another invalidates the previous code.
3. Toggle **Clipboard** and **Alerts** on the home screen, or tap **Share screen** to open the **Continuity · Phone Screen** window on your Mac.
4. If Bonjour discovery is blocked by a router or hotspot, enter the Mac's private `address/port` route (for example, `192.168.1.2/50000`) under **Device details → Connection** on Android and tap **Reconnect**. The TLS certificate pin remains mandatory.

## Clipboard sync

Turn on **Clipboard** in the Android app and **Clipboard sharing** in the Mac app. Short copies (≤ 4,096 UTF-8 bytes) travel in one frame, and larger plain-text copies stream automatically in 12 KB chunks (`clipboard-start` / `clipboard-chunk` / `clipboard-end`) with no artificial Continuity character cap.

macOS pasteboard items marked concealed, transient, or autogenerated stay on the Mac. Because Android restricts background clipboard reads from other apps, use **Auto-send to Mac** (while Continuity is open), the **Clipboard** Quick Settings tile, or the **Copy to Mac** text-selection action to push copies from Android.

## Send a file

Once connected, select **Send file** in either app or drop a file anywhere onto the Mac window. Continuity has no artificial per-file size limit: the destination filesystem and its available storage are the limits. Both apps stream to disk in bounded chunks and save verified files in **Downloads / Continuity**.

See [Protocol v1](protocol/v1.md) for the wire format, authentication, and retry behavior.
