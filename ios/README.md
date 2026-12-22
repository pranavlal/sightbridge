# SightBridge iOS development

This is a native SwiftUI iPhone app. Android remains in `app/`. `project.yml` is the source of truth for the Xcode project; the project is generated with XcodeGen on GitHub Actions. A local Mac is not needed to create or download the unsigned IPA.

## Build and download

1. Push a change under `ios/`, or run **iOS unsigned IPA** from the repository's Actions tab.
2. Open the successful run and download the **SightBridge-unsigned-iOS** artifact. Extract the artifact ZIP to get `SightBridge-unsigned.ipa`.
3. The workflow selects Xcode 26.6 on `macos-26`, resolves the official Meta Wearables DAT 1.2.0 Swift package, builds `Release-iphoneos` for `arm64` with code signing disabled, and zips the resulting `.app` into `Payload/SightBridge.app`.
4. If compilation fails, download **ios-build-log** from the same run. The unsigned IPA is only a packaging format; iOS will not install it until a compatible signer signs it.

## Install using AltStore Classic on Windows

1. Follow [AltStore's Windows setup](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows): install Apple's direct-download iTunes and iCloud, install AltServer, connect and trust the iPhone, enable Wi-Fi sync, and install AltStore Classic through AltServer.
2. On iOS 16 or later, enable iPhone **Settings > Privacy & Security > Developer Mode**. Trust your Apple ID app profile in **Settings > General > VPN & Device Management** if prompted.
3. Copy the unsigned IPA to the iPhone (for example, with iCloud Drive). In AltStore Classic, open **My Apps**, tap **+**, select the IPA, and sign/install it with your own free Apple ID. Keep AltServer available for refresh. [AltStore says free sideloaded apps expire after seven days](https://faq.altstore.io/altstore-classic/your-altstore); refresh before expiry.
4. In the Meta AI app, pair supported glasses and turn on **Developer Mode** for the glasses. In SightBridge, choose **Connect to Meta AI**, then **Start glasses session**, then **Start camera stream**. Grant camera access in Meta AI if redirected. The app's callback URL is `sightbridge://`.
5. For testing without glasses, choose **Enable mock devices** and **Pair mock glasses**. Grant iOS camera permission for the phone camera feed. Then start the session and stream. Keep the app in the foreground.

## Entitlements and free signing

The [Meta iOS getting started guidance](https://github.com/meta/meta-wearables-dat-ios/blob/main/plugins/mwdat-ios/skills/getting-started/SKILL.md) and [CameraAccess sample](https://github.com/meta/meta-wearables-dat-ios/tree/main/samples/CameraAccess) require Bluetooth and local network usage descriptions, Bonjour, and the **Hotspot Configuration** entitlement for glasses Wi-Fi camera transport. `SightBridge.entitlements` requests Hotspot Configuration and Access Wi-Fi Information, matching Meta's [Wi-Fi troubleshooting guidance](https://github.com/meta/meta-wearables-dat-ios/issues/276#issuecomment-3204461412). The app avoids the additional Wi-Fi Aware entitlement and Bluetooth Classic/MFi settings. It also avoids recording microphone audio and its permission.

[Apple documents Hotspot Configuration as an entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.hotspotconfiguration). An unsigned cloud build proves compilation only. [Meta states](https://github.com/meta/meta-wearables-dat-ios/issues/276#issuecomment-3204461412) that Xcode does not sign the two Wi-Fi entitlements on a free Personal Team. AltStore with a free Apple ID has not been shown to grant them either. As a result, real-glasses camera streaming cannot currently be promised under the no-paid-membership constraint, even when registration and Bluetooth connection work. The app and unsigned IPA build require no paid service or membership. Mock mode may still work; its runtime behavior has not been tested on a signed iPhone. See [the separate limitations record](../docs/IOS_LIMITATIONS.md).

Developer Mode accepts an empty Meta App ID per [Meta's setup guidance](https://github.com/meta/meta-wearables-dat-ios/blob/main/plugins/mwdat-ios/skills/getting-started/SKILL.md). The `META_APP_ID`, `CLIENT_TOKEN`, and `DEVELOPMENT_TEAM` build settings are intentionally unset in this initial development build. Non-Developer-Mode distribution requires separately registered Meta credentials and is outside this build.

## Functionality and limits

The interface uses native labeled controls and text, supports Dynamic Type, and exposes registration, device, session, stream, frame count, frame rate, last-frame time, and a bounded diagnostic log to VoiceOver. Events are also sent to the iOS system log. Streaming stops when the app backgrounds. The app receives raw DAT camera frames and can optionally turn each sampled image into a half-second stereo brightness sweep. Vertical position controls pitch and horizontal position controls sweep timing and stereo balance. The sonifier is an independent Swift implementation informed by [raspivoice's image-to-sound concepts](https://github.com/seeingwithsound/raspivoice); its source code was not copied. It is an experimental sensory output, not an obstacle detector or mobility aid. The existing vOICe web application is untouched.

The first implementation does not claim device-tested VoiceOver behavior, Meta glasses streaming, AltStore entitlement preservation, or background audio. Those require a signed installation and physical testing. Mock Device Kit can simulate registration and a camera source but cannot validate glasses transport. See [Meta's Mock Device Kit guidance](https://github.com/meta/meta-wearables-dat-ios/blob/main/plugins/mwdat-ios/skills/mockdevice-testing/SKILL.md).
