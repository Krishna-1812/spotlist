# Production readiness audit

Done 2026-12-14 from a cloud session (no Mac, no real phones). Verdict: **ready for the friends test it is in now,
with the server fixes below live since 2026-12-23.** The Google Play version (1.3.0, build 7) is in
section 5; its server is live since the same day. Section 4 lists what is left before many strangers use it.

## 1. What was checked

| Area | How | Result |
|---|---|---|
| Server tests | `uv run pytest` | 158 pass (132 before, plus 26 new) |
| App analysis and tests | `flutter analyze`, `flutter test` | 0 errors or warnings (70 infos, the same kinds as before), 12 tests pass |
| Android | CI: release APK opened on an Android 15 emulator, then the full device test (below) | see section 3 |
| iPhone | CI on macOS: simulator build opened on an iPhone simulator, the full device test, an unsigned release build, share extension version check | see section 3 |
| Server security | Read every route: sign-in, sessions, password reset, rate limits, who can see which place, lists, friends, imports, chat uploads, public pages, media links | one real hole, fixed (2.1) |
| Platform setup | Android manifest, iPhone Info.plist and share extension, permission texts | two fixes (2.2, 2.3) |
| Owner's rules | Searched `lib/` for gradients, coloured shadows, sparkle icons, AI wording, em dashes, raw error text | all clean (see 2.5) |

The **full device test** (`app/integration_test/app_flow_test.dart`) goes through the app as a new person does:
welcome pages, a new account, saving a Google Maps link, the place on the map, a new list, Settings, deleting the
account. It runs against a throwaway server, never the live one.

## 2. Found and fixed

1. **Server could be made to read private addresses (SSRF).** A shared link such as `http://localhost:8080/` or a
   `*.railway.internal` name made the link reader fetch it, redirects included. `backend/app/netguard.py` now refuses
   anything that isn't a public address on port 80 or 443, checked again on every redirect. 25 tests.
   **Live since 2026-12-15.**
2. **Android allowed unencrypted http to any server.** Now only to `10.0.2.2`, `localhost` and `127.0.0.1` (a server
   on the developer's computer). iPhone already blocked it.
3. **Android status bar was invisible on the welcome and sign-in screens** (white on the light background). The app now
   sets a default status bar style that follows the theme.
4. **Security headers** on every server response (no sniffing, no framing, a referrer policy).
5. **A Google Maps link failed to save whenever map search was slow.** Found by the Android device test:
   OpenStreetMap timed out and the save failed with "We couldn't read this link", although the link already holds the
   name and pin. A failed search now counts as "nothing found", so the save uses the link's own pin. **Server change:
   live since 2026-12-15.**
6. **"Continue with Google" was shown although Google sign-in isn't set up**; tapping it only said "opens soon".
   It (and Settings' "Add Google") now appears only once the server has the Google client IDs (SIGN_IN_SETUP.md).
7. **Checked and fine:** passwords (scrypt, limited guesses), per-phone sessions, reset codes (5 tries, 15 minutes),
   sign-up limits, a friend's screenshots and notes staying private, upload size limits, unguessable media and invite
   links, SQLite settings, all iPhone permission texts. All shadows are neutral black. One borderline case: a frosted
   panel in `ui.dart` (`BackdropFilter`) is 96% opaque, so it doesn't read as see-through glass. Left as designed.

## 3. Device test results

Both pass the full device test, start to finish (CI run on commit 98ba1e0, 2026-12-14):

| Step | Android 15 emulator (Pixel 7 profile) | iPhone Air simulator, iOS 26.5 |
|---|---|---|
| App opens, no crash in the log | pass | pass |
| Welcome pages, new account, name | pass | pass |
| Save a Google Maps link: "1 place saved", filed into an automatic list | pass | pass |
| The place on the map and in Saves | pass | pass |
| New list, then back to Home | pass | pass |
| Settings, delete account, back to the welcome page | pass | pass |
| Unsigned release build, share extension version matches | n/a | pass |

Screenshots of every step: the `ci-screens-android` and `ci-screens-ios` branches (`flow/` folder).

**Small glitch seen on both, fixed on 2026-12-22:** after "See on map", the Home panel settled with its greeting cut in
half at the top edge.

**Since then (2026-12-22, on the server since 2026-12-23):** every bug reproduced in a second full check was fixed. Server tests: 294 pass. App
tests: 211 pass, including every screen at three text sizes on two phones. Checked by hand on the iPhone simulator, and
on a blank Android 15 emulator (Home, map, sharing a link in, Back, lists). HANDOFF.md section 6 lists what changed.

## 4. Left before production (strangers or the app stores)

**Must do**
- **Test on real phones.** Nothing here ran on a real Android phone or iPhone. Still unchecked: share-to-Spotlist
  from Instagram and TikTok, the iPhone share extension, voice input, camera and photo picking, location, a link that keeps
  saving after you leave the app, slow or no network.
- **Crash and error reporting.** There is none in the app or on the server, so a crash on a friend's phone goes unseen.
  Sentry has a free tier for both Flutter and Python.
- **Backups off the server's disk.** The daily copies sit on the same Railway volume as the database. Turn on Railway's
  volume backups or copy them elsewhere.
- **Paid place search.** OpenStreetMap's free search is for light use only; real traffic breaks its rules and gets
  blocked. The map itself now comes from OpenFreeMap, which has no such limit.
- **App Store (later):** it needs the paid Apple Developer account, and Sign in with Apple if Google sign-in is switched on.

**Should do**
- Limit votes on public vote links per network address (anyone with the link can vote many times).
- Cap how much each person can upload to Ask (25 MB a file, but no total).
- Move from SQLite to Postgres before many people use it at once (one process and one file today).
- Migrate `railway.json` with `railway config migrate` before 2027-01-01.
- Instagram export import has never been tried with a real export.
- Run the Docker container as a non-root user.

**Not checked from here:** WhatsApp's invite preview, a reel save with real Claude and Apify keys (CI has none),
Google sign-in and emailed codes (switched off until set up), the year recap (hidden until next year), dark mode
screens beyond what the device test passes through. Tablets and sideways: layout tests only, no real device.

## 5. Google Play (2026-12-23, version 1.3.0, build 7)

Everything to upload or paste, with a step-by-step guide, is in `play-store/` (start with its README.md).

| Google's rule | Where we stand |
|---|---|
| Made for Android 16 (API 36) | yes, kept at 36 on purpose: 37 brings a new location button rule |
| 16 KB memory pages, 64-bit, signed .aab | yes, checked by `app/tool/check_upload.py` on the finished file |
| Only the permissions it uses | internet, location (while in use), microphone; three unused ones removed |
| Terms agreed to before making anything | a box to tick for new accounts, one page for older ones |
| Report and block (people, lists, places, Ask answers) | built, with `/admin` to act on reports (needs `SPOTLIST_ADMINS`) |
| Delete account in the app and on the web | yes |
| Privacy page matches the data safety form | yes, answers in `play-store/FORMS.md` |
| Phone backups | sign-in only, and to the cloud only when encrypted |
| Any screen shape (Android 16 ignores the portrait lock on tablets) | 105 layout tests on a tablet and on its side |

Tests on that version: 332 server, 398 app, and the full device test on a blank Android 15 emulator. The .aab was also
installed the way Google Play does it (bundletool) and opened. Not done: a real Android phone, and sharing from the real
Instagram and TikTok apps (step 5 of the guide).

The runs on GitHub for commit 528daa5 failed for reasons of their own (their Android emulator went offline, their iPhone
simulator never started), not because of the app.
