# Spotlist

Save places from Instagram reels, TikToks, YouTube videos, articles and Google Maps links onto one map.
Our own app, built from the feature teardown of a similar travel-saver app (see `~/glide-re/FINDINGS.md`).
No code, keys, artwork or branding from that app are used.

## Parts

| Folder | What it is |
|---|---|
| `backend/` | Python FastAPI + SQLite. Reads links, asks Claude which places a post mentions, finds them on the map. |
| `app/` | Flutter app (Android first). Map, saves by city, lists you share with friends, share-to-app. |

## Run the backend

```bash
cd ~/spotlist/backend
uv run uvicorn app.main:app --host 0.0.0.0 --port 8787 --env-file .env --reload
```

Settings go in `backend/.env` (private, not committed):

| Name | What it turns on |
|---|---|
| `ANTHROPIC_API_KEY` (in `backend/.env`) | Reading reels, videos and articles with Claude. Without it only Google Maps links work. |
| `GOOGLE_PLACES_API_KEY` (in `backend/.env`) | Google Places for place lookup (ratings, hours, phone). Without it, OpenStreetMap Nominatim is used (1 request/second, light use only). |
| `APIFY_TOKEN` (in `backend/.env`) | Reading Instagram comments when a caption hides the place ("Comment 'loc'"). Uses Apify's Instagram comment reader with replies on (creators answer "loc" as replies): 15 comments a post, about 12 seconds and $0.07, and only for posts that feature one unnamed place. Change the count with `SPOTLIST_COMMENT_LIMIT`. Without it, those posts go straight to the web search. |
| `SPOTLIST_DB` | Where the SQLite file lives (default `backend/spotlist.db`). |

Tests: `cd backend && uv run pytest -q`

## Run the app

```bash
cd ~/spotlist/app
flutter run
```

The Android emulator reaches the Mac at `10.0.2.2`, so the default server is `http://10.0.2.2:8787`.
Change it in the app under You > Spotlist server, or build with `--dart-define=SPOTLIST_SERVER=https://...`.

The map is drawn on the phone from OpenFreeMap (free, no key), in our own colours from `app/lib/map_style.dart`. Keep the OpenStreetMap attribution.

## Not built yet

- Google sign-in and emailed codes are built but switched off until the OAuth client IDs and a mail service are set
  (see `SIGN_IN_SETUP.md`). Username + password sign-in works.
- Push notifications when a link finishes, and background "you're near a save" alerts.

## Hosting (friends test)

The server runs on Railway: project **spotlist**, service **server**, at https://server-production-124c3b40.up.railway.app,
in the user's own workspace "krishna-1812's Projects" (moved from a shared company account on 2026-12-14),
Singapore region (asia-southeast1-eqsg3a). Project d5d15e79-9b1c-4d2b-a74c-7e51351b82cb, environment
4893ddac-4f52-4881-9145-815e40d83c63, service 91379c0c-2f18-4e03-bfed-57f91a5282bf. The app listens on Railway's PORT (8080),
so the public domain targets port 8080.
The SQLite database lives on the service's volume at `/data`, so saves survive redeploys. `ANTHROPIC_API_KEY` and
`APIFY_TOKEN` are set in the service's Variables (not uploaded from `.env`; `.railwayignore` keeps `.env` and the local
database out of uploads).

Deploy server changes. The workspace token lives in `~/spotlist/.railway-new-token` (chmod 600, never commit it);
`railway whoami` and `railway list` say Unauthorized with a workspace token, but deploys, logs and the API work:

```bash
cd ~/spotlist/backend && RAILWAY_API_TOKEN=$(cat ~/spotlist/.railway-new-token) railway up --ci -p d5d15e79-9b1c-4d2b-a74c-7e51351b82cb -e 4893ddac-4f52-4881-9145-815e40d83c63 -s 91379c0c-2f18-4e03-bfed-57f91a5282bf
```

Build the Android app for the hosted server (the APK lands in `app/build/app/outputs/flutter-apk/app-release.apk`;
a copy for sharing is in `dist/Spotlist.apk`):

```bash
cd ~/spotlist/app && flutter build apk --release --dart-define=SPOTLIST_SERVER=https://server-production-124c3b40.up.railway.app
```

Spend guards (Railway Variables, optional): `SPOTLIST_DIG_DAILY` (15) deep searches per person a day,
`SPOTLIST_DIG_DAILY_ALL` (300) for everyone together, `SPOTLIST_LINKS_DAILY` (100) new links per person a day. A
"deep search" is the paid comment + web lookup for posts that hide the place. Sharing a link that's already saved
(even with a different `?igsh=` share tag) returns the saved result without paying again.

Android release signing: `app/android/key.properties` and `app/android/spotlist-release.jks`. Back both up
somewhere safe (not in chat or a public repo). Without them a new build can't update installed copies: friends would
have to uninstall (losing their sign-in) and reinstall.

Before opening it to strangers: real sign-in and a daily limit per person (each hidden-location reel costs about
$0.10), Postgres instead of SQLite, and a paid place-search provider (OpenStreetMap's free search is for light use only).

## iPhone (free Apple ID, your own phone)

The iOS project is in `app/ios`: the app (`Runner`) plus a share extension (`ShareExtension`) that puts Spotlist in
the share sheet: a tick over Instagram that says the link is saved and goes away about a second later. It never opens
Spotlist by itself. (iOS shows every share extension on a full-height sheet of its own; that can't be made smaller.)

It saves with a key that can only add links to your account. The app and the extension keep that key in one spot of the
iPhone's keychain that both can open (`ios/Shared/ShareKey.swift`, the `keychain-access-groups` entitlement on both
targets: a free Apple ID allows it). The app gives the key to the server at every start and after every sign-in, so
sharing works from the first time.

Needs Xcode (Mac App Store). With a free Apple ID, Xcode installs the app over a cable and it runs for 7 days, then
needs reinstalling the same way. Friends' iPhones need the $99/year Apple Developer Program (TestFlight).

1. Xcode > Settings > Accounts: add your Apple ID.
2. Open `app/ios/Runner.xcworkspace`. For both the Runner and ShareExtension targets, Signing & Capabilities: tick
   "Automatically manage signing" and pick your "(Personal Team)". If Xcode says the bundle ID is taken, change
   `app.spotlist.spotlist` to something of your own on both (keep `.ShareExtension` on the extension's).
3. Plug in the iPhone, trust the Mac, and turn on Developer Mode (Settings > Privacy & Security).
4. Build and install:

```bash
cd ~/spotlist/app && flutter run --release --dart-define=SPOTLIST_SERVER=https://server-production-124c3b40.up.railway.app
```

5. On the iPhone: Settings > General > VPN & Device Management > your Apple ID > Trust.
6. In Instagram: Share > More (the "..." at the end of the app row) > turn on Spotlist, then pick it.

If nobody is signed in to Spotlist, the sheet says so and offers two buttons: "Not now", and "Open Spotlist", which opens
`spotlist://share?text=...` (an undocumented route that may stop working in a future iOS). The link also waits on the
clipboard for an hour under a private marker, and so does one shared without a network: when you next open Spotlist it
asks "Save the link you just shared?" (`lib/share_inbox.dart`, `ShareInbox` in `ios/Runner/AppDelegate.swift`).
