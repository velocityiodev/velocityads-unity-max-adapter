# Velocity Ads – AppLovin MAX Adapter (Unity)

This Unity package adds the Velocity Ads custom network adapters for AppLovin MAX to your Android and iOS builds. You keep using the AppLovin MAX Unity API. The package brings in the native adapters, so you do not edit the exported Gradle or Xcode projects.

## Supported ad formats

| Format | Supported |
|---|---|
| Interstitial | ✓ |
| Rewarded | ✓ |
| Banner / MREC / Leaderboard | ✓ |

## Requirements

| Requirement | Version |
|---|---|
| Unity | 6000.3 (Unity 6.3 LTS) or later |
| AppLovin MAX Unity plugin | 9.7.1 or later, with its iOS SDK installed through Swift Package Manager |
| External Dependency Manager | The version the MAX plugin includes (1.2.190 tested). If the project also uses the Google Mobile Ads plugin, Unity's `com.unity.external-dependency-manager` replaces it (2.2.0 tested) |
| Android | API 25 (Unity 6.3's minimum), with **Custom Main Gradle Template** and **Custom Gradle Properties Template** turned on |
| iOS | iOS 15.0, and Xcode with Swift Package Manager |

CocoaPods is not supported. The Velocity Ads iOS adapter is published through Swift Package Manager only.

## Compatibility

Each package version pins exact native versions. The first three segments of the package version are the Velocity Ads SDK version. The fourth segment counts the Unity package releases for that SDK version.

| Unity package | Android adapter | iOS adapter | Velocity Ads SDK |
|---|---|---|---|
| 0.14.0.0 | 0.14.0.0 | 0.14.0.0 | 0.14.0 |

## Installation

Install the AppLovin MAX Unity plugin first. Then add this package in **one** of the two ways below. Do not use both, because two copies of the package give duplicate assets.

### Option 1: `.unitypackage`

1. Download `VelocityAdsMaxAdapter-<version>.unitypackage` from the [Releases](https://github.com/velocityiodev/velocityads-unity-max-adapter/releases) page.
2. In Unity, choose **Assets > Import Package > Custom Package…** and import the file.

The files are added under `Assets/VelocityAdsMaxAdapter/`.

### Option 2: Package Manager (git URL)

In **Window > Package Manager**, choose **+ > Install package from git URL…** and enter:

```
https://github.com/velocityiodev/velocityads-unity-max-adapter.git?path=Assets/VelocityAdsMaxAdapter#0.14.0.0
```

Or add this line to `dependencies` in `Packages/manifest.json`:

```json
"io.velocity.ads.max-adapter": "https://github.com/velocityiodev/velocityads-unity-max-adapter.git?path=Assets/VelocityAdsMaxAdapter#0.14.0.0"
```

### Updating

Update the package the way you installed it:

- `.unitypackage`: import the new version's `.unitypackage`. It replaces the files under `Assets/VelocityAdsMaxAdapter/`.
- Git URL: change the version after `#` in the `io.velocity.ads.max-adapter` line of `Packages/manifest.json`.

Then build as usual. On iOS you can export with **Append** over a project exported with an earlier version: the package sets the adapter's Swift package in the Xcode project to the new version.

### Android setup

1. In **Project Settings > Player > Android > Publishing Settings**, turn on **Custom Main Gradle Template** and **Custom Gradle Properties Template**. The resolver enables Jetifier in the properties template, and resolution fails without it.
2. Choose **Assets > External Dependency Manager > Android Resolver > Force Resolve**.

The resolver adds `io.velocity:max-mediation` to the Gradle template. If the template does not declare it, the build stops with a message that says what to turn on.

### iOS setup

1. Open **Assets > External Dependency Manager > iOS Resolver > Settings** and check that **Swift Package Manager Integration** is on.
2. In the same window, keep **Podfile Generation** on. The resolver reads Swift package dependencies only when Podfile Generation is on or **Cocoapods Integration** is not **None**, so with both off it adds no Swift packages, AppLovin's included. You can set Cocoapods Integration to **None**, since no pods are needed.
3. Build for iOS.

If the project also uses the Google Mobile Ads plugin, Unity's External Dependency Manager takes over, and these settings move to **Edit > Project Settings > External Dependency Manager > iOS Resolver**. Installing Google Mobile Ads resets **Cocoapods Integration** and **Auto Install Cocoapod Tools in Editor** to their defaults, so set Cocoapods Integration back to **None** and turn auto install off.

When you build for iOS, the package does the following:

- It adds the Velocity Ads MAX adapter's Swift package to the app target, at the exact version that the Unity package pins.
- On an **Append** export over an earlier export, it sets every reference to the adapter's Swift package to the pinned version. The External Dependency Manager adds the package again on each export and leaves the older reference, and Xcode cannot resolve two versions of one package.
- It adds Velocity's ad network IDs to `Info.plist`, under `SKAdNetworkItems` and `AdNetworkIdentifiers`. IDs that are already there are kept and not added twice. See [SKAdNetwork](https://docs.velocity.io/ios/skadnetwork).
- It stops the build with a message if the Xcode project does not reference the adapter, for example because Swift Package Manager Integration is off.

## MAX dashboard setup

1. Log in to the [AppLovin MAX dashboard](https://dash.applovin.com).
2. Go to **MAX > Mediation > Manage > Networks** and click **Click here to add a Custom Network**.
3. Fill in the form:

   | Field | Value |
   |---|---|
   | Network Type | SDK |
   | Name | Velocity Ads (or any label) |
   | Android Adapter Class Name | `com.applovin.mediation.adapters.VelocityAdsMediationAdapter` |
   | iOS Adapter Class Name | `VelocityAdsMaxAdapter` |

4. Open your ad units and add a waterfall line for **Velocity Ads**.
5. Set the **App ID** field to your Velocity Ads app key, and the **Placement ID** field to the Velocity Ads ad unit ID. Use one Velocity app key per app.
6. Activate the line and save.

The adapter initializes the Velocity Ads SDK when MAX initializes it. You do not call the Velocity Ads SDK yourself.

## Privacy

The adapters forward the consent and do-not-sell values that you set through the MAX Unity API (`MaxSdk.SetHasUserConsent`, `MaxSdk.SetDoNotSell`) to the Velocity Ads SDK. No extra call is needed.

## Troubleshooting

| Symptom | Fix |
|---|---|
| The Android build stops with "mainTemplate.gradle does not declare io.velocity:max-mediation" | Turn on **Custom Main Gradle Template** and **Custom Gradle Properties Template** (see Android setup), check that **Patch mainTemplate.gradle** is on in the Android Resolver settings, then run **Force Resolve**. |
| The iOS build stops with "does not reference the Velocity Ads MAX adapter's Swift package" | Turn on **Swift Package Manager Integration** and **Podfile Generation** (see iOS setup), then check the Console for resolver errors. |
| The iOS build logs "Failed to install CocoaPods for the current user" or a `pod install` error, after adding Google Mobile Ads to the project | Installing Google Mobile Ads reset the iOS Resolver settings. Set **Cocoapods Integration** back to **None** and turn off **Auto Install Cocoapod Tools in Editor** (see iOS setup). |
| Unity warns about duplicate assets or GUIDs | The package is installed twice. Keep either `Assets/VelocityAdsMaxAdapter/` or the Package Manager entry, not both. |
| The MAX Mediation Debugger does not list Velocity Ads | This is expected: the Mediation Debugger does not support custom SDK networks. Check `NetworkName` in the MAX ad loaded callback instead. |
| MAX never loads an ad from Velocity Ads | Check the adapter class names, the App ID and the Placement ID in the dashboard. On Android, check that `io.velocity:max-mediation` appears in `Assets/Plugins/Android/mainTemplate.gradle` after **Force Resolve**. |

## License

Apache License 2.0. See [LICENSE](LICENSE).
