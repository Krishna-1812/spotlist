# Turning on Google sign-in and email codes

Email and password sign-in already works in the live app. Google sign-in and the
emailed codes (forgot password, confirm email) stay hidden until the pieces below exist.
Nothing needs a new app release on Android. iPhone needs one rebuild, done by me.

## 1. Google Cloud Console (you)

Create the project, then:

**OAuth consent screen** (Google Auth Platform > Branding)
- App name: Spotlist
- User support email: your own email address
- Developer contact email: your own email address
- App home page: https://server-production-124c3b40.up.railway.app
- Privacy policy: https://server-production-124c3b40.up.railway.app/privacy
- Scopes (Data access): `openid`, `.../auth/userinfo.email`, `.../auth/userinfo.profile`.
  These are basic scopes, so Google does not need to review the app.
- Audience: External. Then press **Publish app**. While it is in "Testing",
  only people you add as test users (up to 100) can sign in.

**Three OAuth client IDs** (Google Auth Platform > Clients > Create client)

| Type | What to enter |
|---|---|
| Web application | Name: Spotlist server. No origins or redirect URIs needed. |
| iOS | Bundle ID: `com.krishna.spotlist` (Android keeps the older `app.spotlist.spotlist`) |
| Android | Package: `app.spotlist.spotlist`, SHA-1: `B8:AF:99:F2:1E:37:B3:3A:2A:0C:0A:3D:DD:5E:3A:21:BF:91:71:53` |

Make a second Android client with the debug SHA-1 if you want Google to work on
test builds: `A7:F4:CD:95:AD:D1:03:7E:53:34:25:0F:1D:00:09:36:78:7B:B0:E2`.

When the app goes on Google Play, Play re-signs it. Add one more Android client
with the SHA-1 from Play Console > Test and release > App integrity > App signing.

**Send me the three client IDs** (they end in `.apps.googleusercontent.com`).
They are not secret. You do not need to send any client secret.

## 2. What I do with the IDs

- Set on Railway: `SPOTLIST_GOOGLE_WEB_CLIENT_ID`, `SPOTLIST_GOOGLE_IOS_CLIENT_ID`,
  `SPOTLIST_GOOGLE_ANDROID_CLIENT_ID`. The Google button appears on Android at once.
- Put the iOS ID in `app/lib/config.dart` and its reversed form as a URL scheme
  in `app/ios/Runner/Info.plist`, then rebuild the iPhone app.
- Test a real Google sign-in on the simulator and the Android phone.

## 3. Emailed codes (forgot password, confirm email)

Pick one:

- **Resend** (best for delivery): make an account at resend.com, add a domain you
  own, add the DNS records it shows (SPF, DKIM), create an API key.
  I set `RESEND_API_KEY` and `SPOTLIST_MAIL_FROM` (for example `Spotlist <hello@yourdomain>`).
- **Gmail** (quick, fine for friends): turn on 2-Step Verification on the Gmail
  account, create an App password, then I set `SPOTLIST_SMTP_HOST=smtp.gmail.com`,
  `SPOTLIST_SMTP_PORT=587`, `SPOTLIST_SMTP_USER`, `SPOTLIST_SMTP_PASSWORD`, and
  `SPOTLIST_MAIL_FROM`. Gmail caps sending at about 500 emails a day.

Put the key or app password into Railway Variables yourself, or paste it to me
and rotate it later. Until one is set, the "Forgot password?" link stays hidden.

## 4. Later, before the App Store

Apple requires **Sign in with Apple** in any app that offers Google sign-in.
That needs the paid Apple Developer account ($99 a year). Free Apple ID installs
on your own iPhone are not affected.

## Note on the Google logo

The app uses no third-party logos except one: Google's rules require the
four-colour "G" on a Google sign-in button, so it is drawn there as a vector.
