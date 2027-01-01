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
- The support and privacy pages are live at the addresses in the listing ([#316](https://github.com/aparke15/workouts/pull/316)).
- Shared exercises can be reported, withdrawn and their sender blocked. [Details](answers.md#user-generated-content-rules)

## Blocks submission

Each of these belongs to another part of the release work:

- **Sign in with Apple set up.** Guideline [4.8](https://developer.apple.com/app-store/review/guidelines/#login-services) applies because the app offers Google sign-in. The code is done. The [setup at Apple and in Supabase](../../ios/docs/apple-sign-in.md#setup) needs the company's developer account.
- **Accounts checked on test phones.** They are on in the code. The owner does [these checks](../../ios/docs/auth-sync.md#checks-on-the-test-phones) with a signed build before it is merged.
- **Account settings on the Mac that archives.** Without [`ios/Accounts.xcconfig`](../../ios/docs/account-settings.md) the archive fails.
- **Leaving and deleting a space on the server.** Production needs [the last part of `schema.sql`](../../ios/docs/auth-sync.md#before-the-app-store). Until then the app sends people to the web for both, and the review notes say they work in the app.
- **Demo accounts.** The owner makes them, following [these steps](review.md#set-up-the-demo-accounts).
