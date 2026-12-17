# Changelog

## [0.14.0.0] - Unreleased

### Added

* First release. Adds the Velocity Ads MAX adapters to Unity builds: Android adapter 0.14.0.0 and iOS adapter 0.14.0.0, with Velocity Ads SDK 0.14.0.
* On iOS, adds Velocity's ad network IDs to `Info.plist` under `SKAdNetworkItems` and `AdNetworkIdentifiers`.
* Stops the build with a clear message when the project setup is not supported: an Android Gradle template that does not declare the adapter, or an iOS project without the adapter's Swift package.
