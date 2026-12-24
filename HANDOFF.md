# Spotlist handoff

Last updated 2026-12-24. Read this, then `README.md` (run, deploy and iPhone steps) and `SIGN_IN_SETUP.md` (what is
needed to switch on Google sign-in and emailed codes). This file holds everything that isn't written in the code:
where things live, the rules the owner set, what is finished, what isn't, and the traps already hit.

## 1. What Spotlist is

A personal "save places from reels" app. You share an Instagram reel, TikTok, YouTube video, article or Google Maps
link to Spotlist; the server reads it, works out which places it mentions (Claude), finds them on the map, and files
them into your saves and lists. Friends can see each other's maps, vote on where to go, and rate places they've been.

It is our own app, built after studying a similar travel-saver app's features (notes in `~/glide-re/FINDINGS.md`).
No code, keys, artwork, fonts, name or look from that app may be used, and its look must not be recreated.

Audience today: the owner and a few friends ("friends first"). Android is the main target; the iPhone build runs on
the owner's own phone through a free Apple ID (no $99 developer account, on purpose).

## 2. Where everything is

| Path | What |
|---|---|
| `~/spotlist/backend/` | Python 3.12 FastAPI server, one process, SQLite. `app/main.py` holds most routes. |
| `~/spotlist/app/` | Flutter app. `lib/screens/*` screens, `lib/ui.dart` design components, `lib/theme.dart` colours, `lib/state.dart` app state, `lib/api.dart` server calls. |
| `~/spotlist/dist/Spotlist.apk` | Last APK shared with the owner. Only replace or send it when asked (see rules). |
| `~/spotlist/.toolchain/` | Local Flutter SDK and JDK (4 GB). There is no system Java. |
| `~/glide-re/` | Research notes on the app we studied. Reference only. |

`~/spotlist` is a git repo, pushed on 2026-12-14 to the PUBLIC GitHub repo https://github.com/Krishna-1812/spotlist
(branch `main`, small commits, authored Krishna Ladha). The owner's account also holds 14 unrelated repos: touch only
this one. `.gitignore` keeps out the secrets in section 4, `dist/`, `.toolchain/` and all build output; the Android
signing key (`key.properties`, `spotlist-release.jks`) is deliberately NOT in GitHub, so copy it by hand.
To push, use a fine-grained GitHub token limited to this one repo (Contents: Read and write) saved in
`~/spotlist/.github-token` (chmod 600), passed for one command only so it is never stored in `.git/config`:

```bash
cd ~/spotlist && git -c "http.extraheader=Authorization: Basic $(printf 'x-access-token:%s' "$(cat .github-token)" | base64)" push
```

Only commit or push when the owner asks. Never put a token in a remote URL.

Backend modules worth knowing: `extract.py` (reads a link, asks Claude), `locate.py` + `places.py` (map lookup,
OpenStreetMap Nominatim), `autolist.py` (files saves into lists), `friends.py`, `polls.py` (group votes),
`reader.py` (the queue that reads links, retries the ones that failed for a passing reason, and picks up what a restart
interrupted), `upkeep.py` (tidying at start-up), `ratings.py` (been/loved/rank), `importer.py` (bring in old saves), `chat.py` (Ask), `invite.py` (invite page and
share card image), `account.py` + `identity.py` (passwords, sessions, Google, email codes), `backup.py` (daily DB
copies), `legal.py` (the public /privacy page), `plans.py` (a list's days and dates), `export.py` (CSV and KML).

## 3. Live server (Railway)

- URL: https://server-production-124c3b40.up.railway.app (health: `/api/health`).
- Railway workspace "krishna-1812's Projects" (Pro). Project **spotlist**, service **server**, Singapore region,
  volume at `/data` (SQLite file `/data/spotlist.db`, daily copies in `/data/backups`, 7 kept).
- That workspace also holds 7 unrelated projects. Only ever touch **spotlist**.
- IDs: project `d5d15e79-9b1c-4d2b-a74c-7e51351b82cb`, environment `4893ddac-4f52-4881-9145-815e40d83c63`,
  service `91379c0c-2f18-4e03-bfed-57f91a5282bf`.
- The app listens on Railway's PORT (8080); the public domain targets port 8080.
- Moved on 2026-12-14 from a shared company Railway account. The old URL (`server-production-330c3ce2`) is dead.
  Never deploy to or change anything on that shared account. The app ignores a saved copy of the old URL
  (`_oldRailwayServer` in `lib/state.dart`).

Deploy (from `backend/`):

```bash
cd ~/spotlist/backend && RAILWAY_API_TOKEN=$(cat ~/spotlist/.railway-new-token) railway up --ci -p d5d15e79-9b1c-4d2b-a74c-7e51351b82cb -e 4893ddac-4f52-4881-9145-815e40d83c63 -s 91379c0c-2f18-4e03-bfed-57f91a5282bf
```

The token is a workspace token: `railway whoami` and `railway list` answer "Unauthorized" with it, but `up`, `logs`
(same `-p -e -s` flags) and the GraphQL API (`Authorization: Bearer`) work. The Railway CLI on this Mac may still be
signed in to the shared account; to keep that login untouched, run token commands with `HOME` pointed at a scratch
folder. On 2026-12-23 `railway up --ci` and
`railway logs` hung although the deploy had worked: ask the GraphQL API instead (`deployments` for the status,
`deploymentLogs` for the log). `railway ssh` isn't set up (no SSH key), so fix data through the API, not a shell.

Server variables set on Railway: `ANTHROPIC_API_KEY`, `APIFY_TOKEN`, `SPOTLIST_CONTACT_EMAIL`. For Google Play:
`SPOTLIST_ADMINS` (usernames who may open `/admin` and act on reports), `SPOTLIST_PLAY_URL` (store address for invite
pages, once public), `SPOTLIST_READING=official` (read posts only in ways the sites allow; off by default). Optional ones (all
read in `backend/app/*.py`): spend limits `SPOTLIST_DIG_DAILY` (15/person), `SPOTLIST_DIG_DAILY_ALL` (300),
`SPOTLIST_LINKS_DAILY` (100), `SPOTLIST_LINKS_DAILY_ALL` (1500), `SPOTLIST_CHAT_DAILY` (60/person),
`SPOTLIST_CHAT_DAILY_ALL` (1500); reading speed `SPOTLIST_READERS` (6 at once) and `SPOTLIST_READS_AT_ONCE` (2 per
person); model
`SPOTLIST_MODEL` (default `claude-opus-5-5`), `SPOTLIST_EFFORT` / `SPOTLIST_CHAT_EFFORT` (default low); Google
sign-in `SPOTLIST_GOOGLE_WEB_CLIENT_ID`, `..._IOS_...`, `..._ANDROID_...`; email codes `RESEND_API_KEY` or
`SPOTLIST_SMTP_*` + `SPOTLIST_MAIL_FROM`; `SPOTLIST_SECRET`, `SPOTLIST_OPERATOR`.

Google Maps Platform (two keys, one Cloud project, both set as Railway variables; neither is set today, so the live
server looks places up on OpenStreetMap and the app draws its own map):
- `GOOGLE_PLACES_API_KEY`: allowed only "Places API (New)". Stays on the server. Rating, hours, phone and website are
  fetched when a place is opened (`/api/places/{id}/live`, 300 a person a day) and never stored, as Google's terms ask.
  Google pins are renewed every 25 days (coordinates may be kept 30). See `backend/app/places.py`.
- `GOOGLE_MAPS_TILES_KEY`: allowed only "Map Tiles API". It travels in every tile address, so every signed-in phone can
  see it: give it nothing else, and cap its daily tiles in the Cloud console (100,000 tiles a month are free).
  `SPOTLIST_MAP_REGION` (default `IN`) sets whose borders and names the map shows. See `backend/app/maptiles.py`.
- Google's terms ask that Places data shown on a map is shown on a Google map, so set both together.
- Known gap: strictly, Google's terms let only place IDs be kept for good, but each place's name and address are stored
  too. The owner accepted that on 2026-12-15 while the app is only for them and friends. Revisit before going public.
- On Google's map the app shows Google's official logo (`app/assets/google/`, unaltered) and the data credit Google
  returns for the view (`app/lib/map_tiles.dart`). Phones pick up a change of map at launch, with no app update.

## 4. Secrets: where they are (never print, paste or commit them)

| File (chmod 600) | Holds |
|---|---|
| `~/spotlist/.railway-new-token` | Railway workspace token for deploys. |
| `~/spotlist/.github-token` | GitHub token for pushing the repo (revoke it when the owner says the push is done). |
| `~/spotlist/backend/.env` | Local dev keys: Anthropic, Apify, Google Places. |
| `~/spotlist/app/android/key.properties` + `app/android/spotlist-release.jks` | Android release signing. Losing these means friends must uninstall to update. Keep a private backup. |
| `~/spotlist/.test-accounts.local` | Passwords of the test accounts used on the simulator/emulator (main one: `@iphone_tester`). Read from the file; never type them into chat. |

When checking that a secret works, print only its length. In curl, keep secrets in a header file
(`-H @file`) rather than on the command line.

## 5. Build, run and test

Environment for every Flutter command (they need the sandbox off in Claude Code):

```bash
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 PATH=$HOME/spotlist/.toolchain/flutter/bin:$PATH
# Android builds also need:
export JAVA_HOME=$HOME/spotlist/.toolchain/jdk/Contents/Home ANDROID_HOME=$HOME/Library/Android/sdk
```

| Task | Command |
|---|---|
| Server tests (355) | `cd ~/spotlist/backend && uv run pytest -q` |
| Server locally | `cd ~/spotlist/backend && uv run uvicorn app.main:app --host 0.0.0.0 --port 8787 --env-file .env --reload` |
| App checks | `cd ~/spotlist/app && flutter analyze` (baseline: 79 infos, 0 warnings/errors) and `flutter test` (526 pass; the layout half alone: `test/*fit*_test.dart`) |
| Upload file for Google Play, built and checked (~5 min) | `bash ~/spotlist/app/tool/make_upload.sh` |
| iPhone simulator build (~2 min) | `flutter build ios --simulator --debug --dart-define=SPOTLIST_SERVER=https://server-production-124c3b40.up.railway.app` then launch `app/build/ios/iphonesimulator/Runner.app` |
| Android release APK (~4 min) | `flutter build apk --release --dart-define=SPOTLIST_SERVER=https://server-production-124c3b40.up.railway.app` |
| Install on emulator | `$ANDROID_HOME/platform-tools/adb install -r build/app/outputs/flutter-apk/app-release.apk`, launch with `adb shell monkey -p app.spotlist.spotlist -c android.intent.category.LAUNCHER 1`, screenshot with `adb exec-out screencap -p > shot.png` |

Devices: iOS simulator "iPhone 17" (UDID `558287C2-2379-458E-8FD0-0B8BDD917F33`, iOS 27), Android emulator AVD
`glide` (start: `$ANDROID_HOME/emulator/emulator -avd glide -no-boot-anim -gpu host -no-audio`). The emulator has the
release-signed app, so debug APKs won't install over it: test with `--release`. It also has a screen lock now, so
for a quick check make a blank AVD of your own instead (config.ini pointing at the same system image). App id `app.spotlist.spotlist`,
version `1.4.1+9` (keep `appVersionLabel` in `lib/ui.dart` in step with `pubspec.yaml`).

Simulator driving tips: the debug build sits on the splash screen for ~20 s after launch; the first tap after a
launch or screen change is often dropped (tap again, duration 0.2); screenshot or pause between typing and tapping
submit, or Flutter can submit a half-typed field; `simctl openurl` shows an "Open in Spotlist?" prompt to tap.

### GitHub Actions (CI) and cloud sessions

Every push that touches `app/` runs two workflows (or start them by hand from the Actions tab):

| Workflow | Runs on | What it does |
|---|---|---|
| `.github/workflows/android.yml` | Linux | `flutter analyze --no-fatal-infos`, `flutter test`, release APK, then opens it on an API 35 emulator (`app/tool/ci/android_smoke.sh`): screenshot, and fails on a crash or `E/flutter` in the log. Then the full device test (below), then the share test (`app/tool/ci/android_share.sh`): a link shared while Settings is in front must reach the test server with Spotlist staying in the background, and signed out the same share must open Spotlist. |
| `.github/workflows/ios.yml` | macOS (`macos-26`) | Simulator debug build opened on the newest iPhone simulator (`app/tool/ci/ios_smoke.sh`) with a screenshot and a check that the share extension's version matches the app's, then the full device test, then an unsigned release build (`--no-codesign`) to prove the release target and share extension compile. |

The full device test is `app/integration_test/app_flow_test.dart`: welcome pages, a new account ("Skip for now"),
saving a Google Maps link (Eiffel Tower), the place on the map, a new list, Settings, then deleting the account,
with a screenshot at each step (`screens/flow/` on the screens branches). It runs against a throwaway server started
on the runner (`app/tool/ci/start_test_server.sh`: empty database, no Claude or Apify keys), never the live one.
Run it yourself the same way: start that script, then

```bash
cd app && flutter drive --driver=test_driver/integration_test.dart --target=integration_test/app_flow_test.dart --dart-define=SPOTLIST_SERVER=http://10.0.2.2:8787
```

(`http://127.0.0.1:8787` on the iPhone simulator). On a Linux machine with no phone, `flutter create --platforms=linux .`
(don't commit `app/linux/`) and `xvfb-run flutter test integration_test/app_flow_test.dart -d linux` runs the same
flow; the test fakes the share plugin and location there.

- Screens and logs are force-pushed to the branches `ci-screens-android` and `ci-screens-ios` (one commit, replaced
  each run; the README there names the commit and run). Read them with `git fetch origin ci-screens-android`.
- The CI APK is signed with a throwaway debug key (the release key is never in GitHub), so it won't install over a
  friend's copy. It's a 7-day run artifact for checking only; ship APKs built on the Mac.
- CI only ever talks to the throwaway server on the runner (the share test included), so it doesn't write to the live
  server or spend money.
- macOS minutes count 10x against GitHub's free allowance for private repos; that's why iPhone runs only on `app/` changes.
- Cloud Claude sessions (claude.ai/code) can clone this repo, run `uv run pytest`, `flutter analyze`, `flutter test`
  and build the APK, but have no KVM (no emulator) and no Mac, so they rely on CI for both devices. The Actions
  API is blocked from those sessions, hence the screens branches.

## 6. What is built (all live unless marked)

**Version 1.4.1 (9), 2026-12-24: the map redrawn** (branch `map-look`; app only, the server is unchanged; tried on the
iPhone simulator and an Android emulator, day and night; on the owner's iPhone since the same day, expires 2026-12-30;
`play-store/` still holds 1.4.0 and pictures of the old map). See "The map's look" in section 7.

**Version 1.4.0 (8), 2026-12-24: what the best rival apps have and people ask for. Server live since 2026-12-24 11:53 IST
(rehearsed on test data, back to the old version too); the app is on the owner's iPhone since the same day (expires 2026-12-30). Not pushed yet.**
- Trips: a list can be planned over days (`plans.py`, `lib/plan.dart`, `lib/screens/plan.dart`): day chips, numbered stops
  joined on a map, drag to reorder, walking time between stops (a guess from the straight line, not a real route), "Best
  order" with Undo, dates, and "Open route" in Google Maps (9 stops between at most) or Apple Maps. `rev` on a plan stops
  two people overwriting each other. A ticket on Saves counts down to the next trip. The invite web page shows the days.
- Saves: "To try" filter, sorting (`lib/saves.dart`), "Pick for me" (`lib/screens/pick.dart`), names under the stamps once
  zoomed in (`roomForNames` in `lib/map_pins.dart` leaves out any that would overlap).
- Own places (`lib/screens/own_place.dart`): press on the map, or "Put the pin there yourself" in search. The address comes
  from `GET /api/places/at`; a road's or area's name is never offered as the place's name.
- You > "Take your places with you": CSV or KML (`GET /api/me/export`).
- Left out on purpose: tags (lists do that), public profiles and feeds, photo journals, home-screen widgets.

**Google Play version, 1.3.0 (7). Server live since 2026-12-23 12:22 IST; the app itself is NOT on any phone and nothing
is pushed to GitHub yet:** see `play-store/README.md`.
- Terms, help, child safety and `/admin` pages (`legal.py`, `admin.py`, `safety.py`); reports and blocks tables.
- App: agree box and `TermsGate` for older accounts, report and block (`lib/screens/safety.dart`), Blocked people.
- Older app versions keep working with the new server: the terms are asked for by the app, not forced by the server.
- Android: unused permissions removed, private backups, Android 16's back gesture, target kept at API 36.
- Store pictures come from `app/tool/make_store_art.py`; `app/tool/check_upload.py` checks a finished .aab.

**The other version's features, joined on 2026-12-23 on the branch `combined`. Live, and on the owner's phone (1.2.0), since the same day:**
- Sharing a link saves it without leaving the app you're in:
  - iPhone: the share card posts to `/api/share` with a random key, shows a tick and closes. Until 2026-12-24 the first
    share had to open Spotlist to hand that key over. Now the app and the card share it through the keychain
    (`ios/Shared/ShareKey.swift`), the app registers it at every start and sign-in (`AppState._sendShareKey`,
    `PUT /api/me/share-key`), and the card never opens Spotlist unless someone taps its button. The old hand-off
    (`spotlist://share?text=...&key=...`) is only what that button does. The card's server is `SpotlistServer` in
    `ios/ShareExtension/Info.plist`.
  - The app takes a key from such a link only when the share card also left its marker on the clipboard. Without that, any
    web page could open `spotlist://share?...&key=` with a key of its own and later save things into this account.
  - Android: `ShareActivity` (no screen) queues the link for `ShareWorker` (WorkManager, `POST /api/links` with the
    sign-in from Flutter's preferences: `flutter.token`, `flutter.share_server`) and shows a "Saved to Spotlist" toast.
    Signed out, or for a Spotlist link, it opens the app as before.
- Friends' feed: a button on each stamp saves that place in one tap, and says what you already have (`yours_too`,
  `also_mine`).
- One YouTube video is one link, however it was shared (`extract.py`).
- A connection the server had closed no longer shows "You're offline": such requests are tried again (`api.dart`).
- Google rating, hours, phone and website on the place page, and Google's map: off until the keys in section 3 are set.
- Left out on purpose, because the phone's look leads: its bottom bar, home map, cities page, stamp icons, text sizes and
  welcome page, and the "@creator" line under each save.

**Built on 2026-12-22. Live, and on the owner's phone, since 2026-12-23:**
- Saves: links are read in a queue that survives restarts; a failure that passes (busy, out of credit) says so and
  retries itself; places a post names but the map can't find are listed (`missed`) so you can search for them; an
  unsure pin asks "Is this the right spot?" (`unsure`), and a pin can be moved (`POST /api/places/{id}/relocate`).
- Pictures: a save keeps its post's cover (`photo`), shown on stamps, map pins and the album. Each cover adds about
  50 to 90 KB to the database, and so to each of the 7 daily copies.
- Shared lists: refresh themselves every 15 s, show who added what (`added_by`), and the owner can take someone out
  (`DELETE /api/collections/{id}/members/{uid}`) or stop an old invite (`POST /api/collections/{id}/invite/reset`).
- Lists: each keeps its own colour (`collections.tone`, handed out by `db.next_tone`), used on the card in the app and
  on the share picture.
- Offline: the app opens with the last copy of everything, and comes back by itself.
- `/api/health` has `ai_problem` when Claude refuses (no credit, bad key).

- Saving: links from Instagram, TikTok, YouTube, articles, Google Maps. Instagram comment reading via Apify (sends
  `"isNewestComments": false`, because the default is newest-first and skips the creator's old "location" replies).
  A link already saved returns the saved result without paying again.
- Auto lists, lists shared with friends, invite page `/i/{code}` with a 1200x630 card image.
- Friends' maps (`spotlist://friend` link; verdicts and ranks stay private), group vote links (`/v/{code}`).
- Been / rating: verdict band (loved 7-10, fine 4-6.9, meh 0-3.9) then "which did you like more?" ranking.
- Year recap: built but hidden until next year (Home banner and Settings row removed; backend left in place).
- "Bring in old saves" import (Instagram export, Google Maps lists, screenshots, pasted links). The Instagram export
  format was never tested against a real export.
- Accounts: username + optional password, per-phone sessions, sign-up/login rate limits, delete account in app and
  on the web (`/account/delete`), public `/privacy` page (must stay true to the code).
- Email + Google sign-in: built and deployed but hidden until the owner supplies the three Google OAuth client IDs
  and picks Resend or Gmail SMTP (checklist: `SIGN_IN_SETUP.md`).
- Ask (chat about your saves): saved chats, pin/rename/search/delete, photo and PDF questions, follow-up chips,
  voice input (speech_to_text) and read-aloud (flutter_tts). Lives in the Home search pill ("Ask" chip).
- Daily database backups on the volume; `/api/health` shows `backup_age_h`.

## 7. Look and feel (current design)

- Flat, muted, "postage stamp / travel scrapbook" style. Components in `lib/ui.dart`: `Stamp` / `Stamp.type` /
  `paperStamp` (perforated stamp shape, slight tilt by id via `stampTilt`), `Ticket` (two halves, dashed tear line,
  side notches), `RubberStamp` ("BEEN HERE" / "LOVED IT" ink mark), `tagStyle` (small-caps labels), `MainButton`.
- Map pins are white paper stamps; place rows, list postcards, the place sheet ticket, the Settings "SPOTLIST
  PASSPORT", a friend's map ticket and Ask's compass stamp all use this language.
- Fonts bundled: Bricolage Grotesque (display) + Plus Jakarta Sans. Colours: mint brand, muted "postage ink" type
  colours (`typeColors`, `nameColor()` in `theme.dart`), `danger` for errors (never mint, which reads as success).
- Maps: drawn on the phone by MapLibre (`flutter_map_maplibre`) from OpenFreeMap, which is free, needs no key and has
  no usage limit. Our colours are in `lib/map_style.dart`, pins in `lib/map_pins.dart`. Tests skip the map engine.
- The map's look (1.4.1): `lib/map_style.dart` is the whole style, day (`dayInk`) and night (`nightInk`). Everything is
  flat: water and buildings are "paper cut" by drawing the same shape twice, once shifted, in two flat tones. Don't
  draw lines on top of water shapes: they show the edges of the map's tiles. Our own letters (Bricolage Grotesque,
  Plus Jakarta Sans), trees, waves, signs, 41 landmark drawings and the whales and boats are made by
  `python3 app/tool/make_map_art.py` (add `--drawings` to leave the letters alone) into `app/assets/map/`.
  `lib/map_sights.dart` says where each landmark stands. The map engine only reads files, so `lib/map_kit.dart` copies
  all of it to a folder on the first launch after `assets/map/stamp.txt` changes; if that fails, the map falls back to
  standard letters without drawings. Every pin on a map uses `MapStampPainter` in `lib/ui.dart`.
- Share pictures (invite, vote, friend, recap) are flat postcards in the same colours (`backend/app/invite.py`).
- "More" menus use `menuItem()` in `ui.dart`; anything that removes something is red.
- Large text: `ReaderScaler` (`theme.dart`) lets small text double and headings grow a third as much; `WholeWords`
  (`ui.dart`) shrinks a label just enough that no word is cut in two. `test/screens_fit_test.dart` opens 27 screens on
  2 phones at 3 text sizes and fails on anything that spills or is cut. A new screen belongs in its list.
- Not restyled: the hidden recap.

## 8. The owner's rules (follow every time)

1. **No gradients anywhere in the app.** Flat, subtle colours only. Coloured glows, blurred blobs, shine sweeps and
   see-through frosted glass count as gradients. Shadows are neutral black at low alpha. After UI work, grep `lib/`
   for `LinearGradient`, `RadialGradient`, `SweepGradient`, `ShaderMask` and coloured `BoxShadow`.
2. **It must look hand-built, not AI-made.** User-facing copy never mentions AI, Claude or models. No sparkle icons
   (`auto_awesome`) or ✨.
3. **Never send the APK unless the owner asks for it** in that message. Build and check it on the emulator, then just
   report what changed.
4. **No em dashes** in anything written (UI copy, docs, messages). Use commas, colons or full stops.
5. British spelling in the app (locale `en_GB`: "favourite", "licences").
6. Errors shown to people go through `friendlyError()` / `ApiException` (`lib/api.dart`), never raw `e.toString()`.
7. Never print or paste secrets; never put the owner's email on public pages without asking.
8. Only the Google "G" may appear as a third-party logo (on the Google button). No Instagram or other logos. The one
   exception: Google's terms require its "Google Maps" logo on maps drawn from its tiles (section 3).
9. Check changes on the iPhone simulator and the Android emulator before saying they're done, and say plainly what
   wasn't checked.
10. Ask before anything destructive or outward-facing (deleting data, deploying something risky, messaging people).

## 9. Open items

- **The two versions are joined** (2026-12-23, branch `combined` on the Mac, pushed to GitHub's `main` the same day).
  GitHub's `main` had 38 commits from a cloud session that this Mac never pulled, and the 2026-12-22 redesign was built
  without them (branch `mac-2026-12-22`). The owner chose the phone's
  look, so its screens lead and the other version's features came over (section 6). `combined` has both as parents, so
  `main` moved to it without a force-push. The server went live on 2026-12-23 (upgrade and going back both
  rehearsed on a database made by the old code: nothing lost), and the app (1.2.0) went on the owner's iPhone the same
  day.
- **Google places**: start-up clears the rating, hours, phone and website stored on places with `provider = 'google'`
  (they are fetched live now). Live has always used OpenStreetMap, so there should be none.
- **Always** `git fetch` and compare with `origin/main` before starting work or deploying. Never force-push `main`.
- **Pushing from this Mac**: its `gh` login (`ai-positon2`) only has read access, so a push needs a token from the owner,
  used once and deleted (Contents and Workflows: read and write). The first push of `mac-2026-12-22` skipped the automatic
  checks on purpose, because each run replaces the screenshots on `ci-screens-*`. Let them run when `combined` is pushed.
- **Production readiness:** `PRODUCTION_READINESS.md` (audit of 2026-12-14) lists what was checked, fixed and is
  still left.
- **Anthropic key**: the old one ran out of credit; the owner put a new one on Railway on 2026-12-22 and it works. The
  copy in `backend/.env` on the Mac was still the old one that evening, so local reading fails until it's replaced.
- **Real reading, measured 2026-12-22** with the new code and the new key: 6 real posts named 29 places; 25 were
  pinned (7 of them marked unsure) and 4 listed as not found. A five-place video takes about 23 s alone, nearly all of
  it OpenStreetMap's one question a second, shared by everybody: a paid place search is what makes this fast. TikTok
  can't be tested from the owner's Mac, which can't connect to it: try it on the live server.
- **Nobody has saved a link on the live server since the deploy**: share one from a phone and watch the logs.
- **Voice input on a real iPhone** is untested (the simulator's audio crashes on the second mic tap; simulator-only).
- **iPhone install on the owner's phone**: version 1.2.0 (6) installed on 2026-12-23, expires 2026-12-30 07:22 IST.
  Free-ID installs last 7 days. To renew: the phone plugged in and unlocked, then the README command. If it says
  "No Accounts" or "No profiles", the command line can't see Xcode's sign-in: in Xcode, sign in under Settings > Apple
  Accounts, choose the iPhone at the top, press Run, and stop it once two files appear in
  `~/Library/Developer/Xcode/UserData/Provisioning Profiles`. The command works after that. (Run alone makes a debug
  build, which doesn't open from the Home Screen.) The phone may ask to trust the developer again.
- **Google sign-in and email codes**: waiting on the owner (see `SIGN_IN_SETUP.md`). Apple's App Store would also
  require Sign in with Apple.
- Not verified: WhatsApp rendering the invite preview; a fresh reel save showing "Filed in" on production; the
  Instagram export import against a real export.
- Turn on Railway's own volume backups (the app's copies live on the same disk).
- Before opening to strangers: paid place search (OpenStreetMap's free search is for light use), possibly Postgres instead of SQLite.
- Railway warns that `railway.json` (config as code) stops being read on 2027-01-01: migrate with
  `railway config migrate` before then.

## 10. Traps already hit (don't repeat them)

- `theme.dart` sets `showDragHandle: true` for all sheets; sheets that draw their own handle pass
  `showDragHandle: false`.
- In sheets, unfocus with `FocusManager.instance.primaryFocus?.unfocus()`, not `FocusScope.of(context).unfocus()`
  (the keyboard reopens when a child sheet closes).
- The Ask chat list builds lazily, so jumping to the bottom repeats until `maxScrollExtent` stops changing.
- A motion curve fed a value outside 0..1 once broke every place-sheet button: `test/motion_test.dart` guards it.
- Transparent app bars read as dark to Flutter; `AppBarTheme` sets `systemOverlayStyle` by brightness.
- Android build fixes are in place for file_picker (Kotlin plugin applied in `android/build.gradle.kts`) and
  image_picker (lint off for release). Don't remove them.
- Pillow draws colour emoji only from the bundled CBDT `NotoColorEmoji.ttf` (`backend/app/assets`).
- Railway rewrites `X-Real-IP`, so the server trusts it for rate limits.
- `flutter build apk --no-pub` straight after an iPhone debug build fails on `integration_test`: the plugin list is left
  over from the debug build. Leave `--no-pub` out.
- `URLComponents` leaves "+" alone and Dart reads "+" as a space, so a shared Google Maps search lost all but its first
  word. The share card now sends `%2B`.
- An idle Flutter app draws no frames, so `addPostFrameCallback` alone waits until someone touches the screen (a link
  shared into the open app did nothing). Use `afterFrame()` in `ui.dart`, which asks for the frame too.
- The four Home tabs share one scrolling panel: `_toTop()` whenever the tab changes.
- Friends "same place" match radius is 300 m (150 m missed real duplicates).
- Removing a place is instant with a 5 s Undo; pending removals sit in `_pendingRemoval` (`state.dart`).
- iOS 27 drops the share sheet unless `share_plus` gets a `sharePositionOrigin`.
- Android CI: the runner ran out of disk installing the emulator image, then shut down mid-boot because the Gradle
  and Kotlin daemons (8 GB allowed by `gradle.properties`) were still resident on a 7 GB machine. The workflow frees
  disk, caps Gradle at 3 GB through `~/.gradle/gradle.properties` and stops the daemons before the emulator starts.
- Cloud sessions: Maven Central answers HTTP 429 to Gradle there. A local `~/.gradle/init.d` script pointing
  `repo.maven.apache.org` at Google's mirror (`maven-central.storage-download.googleapis.com/maven2/`) fixes it;
  don't commit that to the project.
- Android status bar: screens without an app bar (welcome, sign-in) set no style, so Android drew white icons on
  the light background. `MaterialApp.builder` in `main.dart` now sets a default that follows the theme.
- Plain http: Android allows it only to `10.0.2.2`, `localhost` and `127.0.0.1`
  (`res/xml/network_security_config.xml`), for a server on the developer's computer. Pointing a real phone at the
  Mac's LAN address over http no longer works; use the emulator or https.
- Link reading refuses private addresses (`backend/app/netguard.py`, on every redirect too), so a shared link can't
  make the server read localhost, Railway's private network or cloud metadata.

## 11. Continuing on a different Mac

Clone the GitHub repo (section 2), then copy the hidden files in section 4 privately (AirDrop or an encrypted drive, not
chat or a public repo): none of them are in GitHub. Then install Xcode (for iPhone), Android Studio's SDK + an emulator, and `uv`
(Python). The `.toolchain` folder holds Flutter and the JDK; if it doesn't copy cleanly, install Flutter stable and a
JDK 17+ and update the paths in section 5. Install the Railway CLI to deploy.
