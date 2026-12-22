# iOS signing, SDK, and runtime limitations

## Verified cloud build

[GitHub Actions run 50956209823](https://github.com/pranavlal/sightbridge/actions/runs/50956209823) compiled the native app with Xcode 26.6 for `Release-iphoneos` ARM64 and produced an unsigned IPA. Inspection found `com.sightbridge.ios`, iOS 17.2 minimum, and the `MWDATCore`, `MWDATCamera`, and `MWDATMockDevice` frameworks. This verifies compilation and packaging with the updated entitlement request. The workflow also checks the bundle identifier, ARM64 executable, and absence of app signing files before uploading the IPA.

## Free signing and glasses Wi-Fi

[Meta's CameraAccess sample](https://github.com/meta/meta-wearables-dat-ios/tree/main/samples/CameraAccess) includes Hotspot Configuration and Access Wi-Fi Information entitlements. [Meta's SDK guidance in issue #276](https://github.com/meta/meta-wearables-dat-ios/issues/276#issuecomment-3204461412) says both are required for its Wi-Fi camera link and that Xcode will not sign them on a free Personal Team. [Apple confirms that provisioning capabilities depend on membership](https://developer.apple.com/help/account/reference/supported-capabilities-ios/). The repo's unsigned IPA contains entitlement *requests*, not a signed grant. AltStore signing with a free Apple ID has not been verified to preserve them. Therefore the present free-account path cannot be claimed to support real-glasses camera streaming. Connection/registration may still work, but camera frames can stall or fail. Buying a membership is not part of this project.

For a signed test installation, compare its actual signed entitlements with `ios/SightBridge/SightBridge.entitlements` and record the `waitingForDevice`/stream errors and frame count. The unsigned CI artifact cannot settle this question.

## SDK and device behavior

The integration uses Meta DAT 1.2.0 and its supported registration, session, camera stream, and Mock Device Kit APIs. The SDK requires compatible glasses firmware and the glasses-side developer component. [Meta's notes](https://github.com/meta/meta-wearables-dat-ios/issues/236#issuecomment-3221214322) describe refreshing that component by toggling Developer Mode in Meta AI. No physical glasses or signed iPhone were available during this change, so registration callback, Wi-Fi association, camera permission, live frame delivery, Mock Device Kit runtime, and sonification audio routing have not been exercised on-device. The app stops the stream when backgrounded and does not promise background camera or audio.

## Accessibility

All app controls and diagnostics are native SwiftUI text, buttons, toggles, and labeled values with VoiceOver hints where a redirect or audio behavior needs explanation. No on-device VoiceOver audit was possible from the unsigned cloud build. An iPhone test should check focus order, announcement of state changes, Dynamic Type, and speech/audio mixing while sonification runs.
