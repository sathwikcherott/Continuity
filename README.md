![Continuity Banner](docs/media/continuity-banner.svg)

# Continuity

A private, single-phone link between Android and macOS. Both apps talk directly over your local network (Wi-Fi/LAN, USB Tethering, or `adb reverse`) using mutual TLS 1.3 with zero cloud servers.

| Feature | Details |
| --- | --- |
| **Files & Transfers** | Unlimited streaming file transfers (`~/Downloads/Continuity`), drag-and-drop sending, and USB file browsing with image thumbnails |
| **Photos & Videos** | Wireless & USB gallery with `Cmd+Click` multi-select, drag-out to Finder/apps, right-click Copy, arrow-key navigation, and click-outside preview |
| **Messages & Contacts** | SMS conversation viewer/sender and searchable Contacts with one-click hover phone-number copy |
| **Screen Share** | Wireless screen mirroring or low-latency USB `scrcpy` mirroring |
| **Notifications** | Live Android notification mirroring with a per-app push filter toggle list |
| **Device Controls** | Remote **Sound → Vibrate → Mute** ringer toggle, Do Not Disturb toggle, battery/charging status, **Ping** latency check, and Menu Bar quick controls |
| **Clipboard Sync** | Automatic Mac-to-Android clipboard sharing and on-demand clipboard send |

| App | Requirements | Entry point |
| --- | --- | --- |
| Mac | macOS 13+, Swift 6 toolchain for tests | `macOS/Package.swift` |
| Phone | Android 14+, Android SDK 34 and JDK 17 | `android/settings.gradle` |

## Architecture

![Continuity Local Architecture](docs/media/architecture-flow.svg)

## Build locally

On macOS:

```sh
cd macOS
swift test
./build-app.sh
open build/Continuity.app
```

The script signs the app ad hoc for local use. If you already have a local signing identity, pass it as `CONTINUITY_SIGN_IDENTITY` for a consistent signature across builds. The app requests Local Network access when macOS applies that permission.

Open `android/` in Android Studio and select JDK 17 as the Gradle JDK, or use the included Gradle 8.7 wrapper with SDK 34 and JDK 17 installed. First-time dependency resolution needs access to the configured Google and Maven repositories.

```sh
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
```

Use `-PpasteOnly=true` to compile without the optional camera scanner library. Both builds support pasting a pairing code.

If the project lives in a cloud-synced folder, point the app's generated files at a dedicated local directory outside it. This also lets you verify a clean build without touching the existing build outputs. The signed debug APK will be under `outputs/apk/debug/` inside that directory.

```sh
./gradlew "-PcontinuityAppBuildDir=$(mktemp -d)/continuity-android" :app:assembleDebug :app:testDebugUnitTest
```

## Pair and verify on your devices

![3-Step Pairing Flow](docs/media/pairing-flow.svg)

1. Put the phone and Mac on the same network with local discovery enabled. Open both apps.
2. Select **Pair an Android phone** on the Mac. On the phone, use **Scan Mac QR code** or paste the Mac's pairing code into the pairing field. A code expires after two minutes and generating another invalidates the previous code.
3. Send distinct text in each direction and check **Last received** on the other device.
4. Toggle phone Wi-Fi off and on while keeping both apps open. The phone should rediscover the Mac and reconnect with the saved identity. Quit and reopen the Mac app and verify the same behavior.
5. Use **Forget phone** on the Mac to revoke the phone's access. Clear the saved Mac on Android before starting a new pairing.

If Bonjour discovery is blocked by a router or hotspot, Continuity’s pairing code already contains a private Mac address and listener port. On Android, use the **Connection fallback** field to enter or update that `address/port` route (for example, `192.168.1.2/50000`) and choose **Reconnect using this address**. That action tries the entered route first; ordinary reconnects still prefer Bonjour. The TLS certificate pin remains mandatory, so entering an address never bypasses pairing or authentication.

## Notification previews while locked

On Android, open **Device details** and turn on **Mirror notifications**. Grant notification access if prompted. To show private previews on the paired Mac even while the phone is locked, turn on **Show notification content when phone is locked**.

The switch is off by default. When off, private alerts use the public preview supplied by the app, which may be blank. When on, anyone who can see the Mac’s alerts may see private content. Secret notifications are always skipped. Forgetting the Mac resets the switch.

## Automatic clipboard from Mac to Android

Update both paired apps to 0.2.0. Turn on **Sync from Mac clipboard** in the Android app and **Send Mac clipboard automatically** in the Mac app. Once the link is ready, copy text in any Mac app and paste it directly in any Android app. Continuity stays connected in the Android background using a foreground service. Stop sync from its notification or from the switch in the app.

Clipboard sharing starts with the next copy. It sends plain text up to 4,096 UTF-8 bytes over the paired connection, without storing a history or replaying copies made while offline. macOS pasteboard items marked concealed, transient or autogenerated are skipped. Android shows received clipboard text as sensitive to hide its preview.

Android restricts clipboard reads in other apps. This release supports automatic Mac-to-Android sync.

## Send a file

Once the devices are connected, select **Send file** in either app. Continuity has no artificial per-file size limit: the destination filesystem and its available storage are the limits. With an older peer, the limit is 16 MiB. Both apps stream to disk in bounded chunks and save verified files in **Downloads / Continuity**. Each receiver checks known file sizes against free storage before starting and still treats write failures as a failed, unpublished download. macOS may ask for Downloads access. Existing downloads are preserved. The sender reports success after the receiving app confirms the save.

If a connection drops before the receiving app verifies the complete file, the partial transfer is discarded. If the sender did not get a confirmation, check the Downloads folder before retrying. Files do not resume automatically.

Both apps show byte progress. Keep Continuity open on Android for long transfers. Its screen stays awake while a file is moving. Use **Cancel transfer** on the sending device while it is still sending. Android also accepts one file from **Share → Continuity**, then asks you to confirm **Send to Mac**.

### Verify a large transfer

Use a disposable 4 GiB file with at least 4 GiB free at each destination. Send it from the Mac, then send the saved Android copy back. Compare the returned file with the original on the Mac using `shasum -a 256`. Repeat with a fresh file name for cancellation and Wi-Fi interruption. Check that no download with that name appears, the devices reconnect after Wi-Fi returns, and a new small transfer succeeds.

Set `CONTINUITY_TEST_4GIB=1` when running the Swift or Gradle unit tests to exercise each receiver's 4 GiB disk write and checksum locally.

This app runs while the apps are open or the Android process is allowed to run. Android can pause or terminate its process in the background. Reopening the app resumes with the saved pairing. Messages are best effort and held only in the running apps.

See [Protocol v1](protocol/v1.md) for the wire format, authentication and retry behavior.
