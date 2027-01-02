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
Developer Mode. Keep credentials out of Git.
Confirm the distribution method separately before beta.

A phone build also needs the [account settings](account-settings.md).

**With a personal team, build only with
[the commands for a test phone](account-settings.md#install-on-a-test-phone).**
Don't pick that team in Xcode and press Run on a phone: Xcode would register the
app's final bundle ID for it, and
[the company could lose that ID](privacy-and-release.md#the-final-id-waits-for-the-companys-team).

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
