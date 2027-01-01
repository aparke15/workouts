# Device setup and maintainer decisions

[Back to the iPhone guide](../README.md)

## Maintainer decisions

**iOS 18.0 is the minimum**, decided for version 1. It covers the SwiftUI
and concurrency APIs used here while keeping iPhones that cannot move to
iOS 26 eligible. Test the oldest supported device before release.

For device builds, provide an Apple account with access to the signing team,
the team ID, a development certificate with its private key
and a provisioning profile covering the test phone. Xcode can manage the
certificate and profile automatically. Pair and trust the phone, enable
Developer Mode and select the team in Xcode. Keep credentials out of Git.
Confirm the distribution method separately before beta.

A phone build also needs the [account settings](account-settings.md). That page
has the commands for a test phone.

A phone that has the app under its old bundle ID needs
[its own steps](privacy-and-release.md#bundle-id-and-the-phone-with-the-old-one).

The median times in the [performance budgets](../../docs/specs/iphone-cutover.md#performance-budgets)
were approved on January 1, 2027. That page says how to measure each one. On
the oldest supported and a current phone, compare median and worst times for
ten cold launches, ten space switches with typical and year-long histories,
and a 100-set offline workout as described in the [iPhone plan](../../docs/specs/iphone-plan.md).

## App icon

`WorkoutGuy/Assets.xcassets/AppIcon.appiconset/AppIcon.png` is the web icon
([icon.svg](../../public/icon.svg)) at 1024 px, with square corners and no
transparency because iOS rounds the corners itself. Update both together.
