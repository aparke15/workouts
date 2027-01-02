# App Store Connect answers

Answers for version 1 with accounts, sync and coaching on. Apple's pages were read on December 30, 2026.

## App Privacy

Apple's [definitions](https://developer.apple.com/app-store/app-privacy-details/) and [form](https://developer.apple.com/help/app-store-connect/reference/app-information/app-privacy/). These match the [privacy manifest](../../ios/WorkoutGuy/PrivacyInfo.xcprivacy), and the policy and the table in [#267](https://github.com/aparke15/workouts/pull/267), read at commit `c335850`. **Compare them again before submitting**, since sign-in, account and library work is still being merged.

- Do you or your partners collect data from this app? **Yes**
- Every type below: linked to the person **yes**, used for tracking **no**, purpose **App Functionality** only

| Data type | What it is here |
| --- | --- |
| Name | From Google sign-in, from the first Apple sign-in on the web, and the name a trainer gives a client's space |
| Email Address | Sign-in, or the private address Apple makes for someone who hides theirs. A client also sees their trainer's address |
| User ID | The account ID, and Google's or Apple's for those sign-ins |
| Emails or Text Messages | Workout notes and a trainer's replies. Apple counts private messages between users even when they aren't SMS |
| Health | Body weight, body fat, weekly check-ins |
| Fitness | Programs, exercises, goals, workouts, logged sets and times |
| Other User Content | Workout notes, a trainer's replies, check-in text, exercises suggested for the shared library |
| Other Data Types | Account type, settings, saved timers, trainer links, a record of leaving or deleting a space, invite codes, sharing choices, the link to the Google picture, IP address and device details in the providers' logs |

Not collected: location, contacts, photos, audio, browsing or search history, purchases, device ID, usage data, advertising data, crash and performance data. Two points behind that:

- **IP address.** The providers keep it for a short time in logs for security. It isn't used for location or as a device ID, so it's under Other Data Types.
- **Support email.** Optional, rare and sent by the person from their own mail app, which fits Apple's optional disclosure rules.

Sign in with Apple adds no new type. The iPhone app asks Apple for the address only. The name comes from the web, where Supabase always asks for it.

## Age rating

[How to answer](https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating/), [definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/).

| Question | Answer | Why |
| --- | --- | --- |
| Health or Wellness Topics | **Yes** | Apple's examples include exercise recommendations. This alone gives 9+ |
| Messaging and Chat | **Yes** | Clients and trainers write to each other in workout notes |
| User-Generated Content | **Yes** | Apple means broad distribution, and an approved shared exercise reaches everyone who is signed in |
| Social Media | No | No feed, likes or sharing to many people |
| Unrestricted Web Access | No | The demo search opens the browser or the YouTube app, outside this app |
| Medical or Treatment Information | None | |
| Parental Controls, Age Assurance | No | |
| Advertising, Shared Location, Dating | No | |
| Contests, Gambling, Simulated Gambling, Loot Boxes | None or No | |
| Violence, weapons, profanity, horror, alcohol, drugs, sexual content, nudity, mature themes | None | |

Calculated rating: 9+. **Override it to 13+**, because the privacy policy says the app isn't for children under 13. Brazil rates messaging apps separately, and its rating may be higher.

"Yes" to user-generated content doesn't raise the rating. It does bring in guideline 1.2.

### User-generated content rules

[Guideline 1.2](https://developer.apple.com/app-store/review/guidelines/#user-generated-content) asks for four things. Not all of this is on `main` yet.

| Apple asks for | What the app has | In progress |
| --- | --- | --- |
| "A method for filtering objectionable material from being posted" | A person approves every shared exercise, on the web, before anyone but its author sees it. The database enforces it. Names allow only letters, numbers and simple punctuation, muscles and equipment come from fixed lists, and there are daily limits. No pictures or links. Notes reach one person, who chose to connect | |
| "A mechanism to report offensive content and timely responses" | **Report a problem** by the coaching screens and notes starts an email to support (`feat/leave-and-delete-spaces`) | The same link on shared exercises |
| "The ability to block abusive users from the service" | A client can leave and a trainer can delete the client's space. After that neither can write to the other, and the old invite code doesn't work | Withdrawing an approved exercise, and steps to block a sender |
| "Published contact information" | The support page and the address in the app (#267) | |

Compare this table with the final build before submitting.

## Regulated medical device

**No.** Apple asks because the category is Health & Fitness ([page](https://developer.apple.com/help/app-store-connect/manage-app-information/declare-regulated-medical-device-status/)). The app records training and doesn't diagnose, treat or measure anything. The listing says it isn't medical advice.

## Export compliance

- Does the app use encryption? **Yes, only what Apple's system provides**: HTTPS through URLSession, the Keychain, and SHA-256 from CryptoKit.
- Documents to upload: **none** ([Apple's table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)).
- `ITSAppUsesNonExemptEncryption` is set to `NO` in the Xcode project, so App Store Connect won't ask on each upload.

A search of `ios/` found no other encryption and no third-party packages. Check again before adding any.

## EU trader status

**Trader.** The owner declares this for Integrated Software, LLC, and version 1 is sold in the EU too. The declaration is needed even without the EU ([Apple's page](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/)).

A trader's address, phone number and email appear on the app's page in the EU. For a company, the address comes from its D-U-N-S record. Apple checks the phone number and email with a code, and asks for a document.

## Content rights

App Store Connect asks whether the app contains, shows or accesses third-party content. The answer is prepared with the owner, outside this repository.
