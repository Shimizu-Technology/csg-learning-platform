# iOS SDK readiness draft

**Expo SDK 57 / React Native 0.86 can use Xcode 27 with UIKit scene support enabled.** This repository declares `expo ~57.0.34` and React Native `0.86.3`, above Expo's `57.0.23` cutoff for scene support. The rename branch lacks the scene plugin opt-in, so it is not ready for an Xcode 27 release as configured. Expo says iOS 27 SDK apps using the application-based lifecycle fail to launch correctly on iOS 27. [Expo SDK 57 changelog](https://expo.dev/changelog/sdk-57#building-with-xcode-27-and-the-ios-27-sdk), [Expo scene lifecycle guidance](https://github.com/expo/fyi/blob/main/ios-scene-lifecycle.md).

| Release path | EAS image and prerequisites |
| --- | --- |
| Current SDK 57 rename candidate | Keep the current build profile on Expo's default `auto` selection. Expo documents `sdk-57` (Xcode 26.6) as an explicit option for SDK 57 apps prior to scene migration. |
| Stay on SDK 57 for the April requirement | In a follow-up, install the compatible current `expo-build-properties` with scene support and set `ios.enableSceneSupport: true`. Generate native code with the scene manifest, then use `macos-tahoe-26.6-xcode-27.2` for the iOS production profile. |
| Upgrade before release | SDK 58 enables the scene lifecycle by default. An upgrade is optional if the SDK 57 opt-in works with this app's native dependencies. Use a pinned Xcode 27 image after validating the chosen SDK and plugins. |

[Expo EAS build infrastructure and image versions](https://docs.expo.dev/build-reference/infrastructure/).

Starting April 2027, Apple requires iOS and iPadOS uploads to use the iOS and iPadOS 27 SDK or later and target iOS 15 or later. This is an upload requirement. Confirm the selected archive's SDK and deployment target. An Xcode 27.2 archive also needs the April iPhone Duo screenshot set. [Apple upload requirements](https://developer.apple.com/app-store/submitting/), [Apple screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications).

For the follow-up build, verify cold launch, Clerk Google callback, old and new links, notification opens, and background/foreground transitions on iOS 27. Exercise the folded and expanded Duo layouts and iPad. This draft is based on the checked-in config and Expo documentation. Native compilation and device launch remain to be verified.
