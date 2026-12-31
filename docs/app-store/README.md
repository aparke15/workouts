# App Store release

What to enter in App Store Connect for version 1 of the iPhone app. Apple's rules were checked on December 30, 2026.

| Page in App Store Connect | Answers |
| --- | --- |
| App information, version page | [Listing text](listing.md) |
| Screenshots | [How to make them](../../ios/AppStore/README.md), one command |
| App Privacy, age rating, compliance, trader status, content rights | [Answers](answers.md) |
| App Review information | [Review notes and demo account](review.md) |

## Decisions for the owner

| Decision | Recommendation |
| --- | --- |
| **Name** | Not final. It is chosen with the owner, outside this repository |
| **Reviewer sign-in** | A password that works only for the demo accounts. [Comparison](review.md#how-the-reviewer-signs-in) |
| **EU trader status** | The owner declares it. [What Apple asks for](answers.md#eu-trader-status) |
| **Age rating** | Raise the calculated 9+ to 13+, to match the privacy policy. [Answers](answers.md#age-rating) |

## Decided

- Bundle ID `dev.integratedsoftware.workoutguy`, iOS 18 or later, iPhone only.
- Accounts are optional on the iPhone. Signing in adds sync and coaching.

## Blocks submission

Each of these belongs to another part of the release work:

- **Delete account in the iPhone app.** Guideline [5.1.1(v)](https://developer.apple.com/app-store/review/guidelines/#5.1.1). In progress.
- **Sign in with Apple, or an equal.** Guideline [4.8](https://developer.apple.com/app-store/review/guidelines/#login-services) applies because the app offers Google sign-in.
- **Accounts switched on.** `LiveSync.isEnabled` is `false`, so a Release build can't sign in. The listing describes the app with it on. Don't submit the text or screenshots before then.
- **Support and privacy pages live** at the addresses in the listing ([#267](https://github.com/aparke15/workouts/pull/267)).
- **Reporting, withdrawing and blocking for the shared library.** In progress. [Details](answers.md#user-generated-content-rules)

## Still to check

- Whether the hosted sign-in service's bot check blocks a password sign-in from a script or from the app.
