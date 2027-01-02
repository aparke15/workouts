# Sending sign-in codes from our own domain

For the owner of the Supabase project. These steps move the sign-in emails from
Gmail to `integratedsoftware.dev`, sent by [Resend](https://resend.com). Both apps
use the new sender as soon as step 5 is saved. Nobody has to update anything.

## Switch

1. **Add the domain.** Create a Resend account, then [Domains](https://resend.com/domains)
   → **Add domain** → `integratedsoftware.dev`. Leave **Receiving** off, because
   Cloudflare already forwards the mail people send us.
2. **Add its DNS records.** Choose **Sign in to Cloudflare** and allow it. Resend adds
   records under `send` and `resend._domainkey`. Wait until the domain says **Verified**.
   Then check in Cloudflare that the old `MX` records are still there.
3. **Add DMARC.** In Cloudflare's DNS records add a `TXT` record with the name `_dmarc`
   and the content `v=DMARC1; p=none`, unless there is one by now.
4. **Create a key.** Resend → [API keys](https://resend.com/api-keys) → **Create API key**,
   permission **Sending access**, only for this domain. Resend shows it once. Copy it
   straight into step 5 and nowhere else: not into this repository, a note or a chat.
5. **Enter it in Supabase.** [SMTP settings](https://supabase.com/dashboard/project/_/auth/smtp).
   Write down the old host, port, user and sender first.

   | Field | Value |
   | --- | --- |
   | Sender email | `support@integratedsoftware.dev`, so that answers reach us |
   | Sender name | `workout guy` |
   | Host | `smtp.resend.com` |
   | Port | `465` |
   | Username | `resend` |
   | Password | the key from step 4 |

6. **Test it on the website.** Use one address that has no account yet and one that has,
   because they get different templates. Try two mail providers. Each email comes from
   the new sender, isn't in the spam folder, and shows a code and no link.
7. **Publish the privacy policy** that names Resend, on the same day.
8. **Clean up** after a few days without problems: delete the Gmail app password.

If codes stop arriving, look in Resend under **Emails** and in Supabase's Auth logs. To
go back, enter the old settings and a Gmail app password again.

## Before the release

- **Limits.** Supabase starts at 30 emails an hour (**Authentication → Rate Limits**).
  Resend's free plan stops at 100 a day and 3,000 a month, and the email isn't sent
  later. Choose both for the number of people you expect.
- **Hidden Apple addresses.** Register the new sender with Apple, or people who hide
  their address get no codes: [step 6](../ios/docs/apple-sign-in.md#setup).
