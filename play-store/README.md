# Putting Spotlist on Google Play

Everything to upload or paste is in this folder:

| File | What it is |
|---|---|
| `upload/spotlist-1.4.0-8.aab` | The app itself, signed. This is the file Google Play wants (not an APK). |
| `LISTING.md` | Name, descriptions, picture descriptions, release notes: copy and paste. |
| `FORMS.md` | The answer to every question Play Console asks. |
| `icon-512.png`, `feature-graphic.png`, `screenshots/` | The store pictures (taken from 1.3.0: trips and "Pick for me" aren't in them yet). |

Google renames and moves its menus now and then. If one isn't where this guide says, use the search box at the top of Play
Console.

Google's own waiting times decide when it's public: a new personal account has to run a test with 12 people for 14 days in
a row first, and then Google reviews the app.

## Before you start: three things to know

1. **The package name is for ever.** The first upload fixes `app.spotlist.spotlist` to this app. It can't be changed later.
2. **Back up the signing key now.** Copy `app/android/spotlist-release.jks` and `app/android/key.properties` somewhere
   private that isn't this Mac (a password manager is ideal). Every later update must be signed with it.
3. **Friends who already have the old APK** must delete it before installing from Google Play, because Google signs its
   copies with its own key. Saves live on the server, but someone who tapped "Skip for now" must first tap the round
   picture, then **Keep your account safe**, and add an email and password. Otherwise they start with an empty account.

## Step 1. Put the new server live (done on 23 December 2026)

The app needs pages and buttons that only the new server has: terms, help, child safety, reporting and blocking. They are
live now.

Open these on your phone and read them once, because they speak in your name: `/privacy`, `/terms`, `/help`, `/child-safety` and
`/account/delete`, each after `https://server-production-124c3b40.up.railway.app`.

## Step 2. Make yourself the person who gets the reports

1. In the app, look up your username (round picture at the top right).
2. On [railway.com](https://railway.com) open the project **spotlist**, then the service **server**, then **Variables**.
3. Add `SPOTLIST_ADMINS` with your username as the value, without the @. Railway restarts the server by itself.
4. If your account has no password yet, add one in the app: round picture, then **Keep your account safe**.
5. Open `https://server-production-124c3b40.up.railway.app/admin` and sign in. Reports show up here. Look every few days:
   Google expects you to act on them.

## Step 3. Open a Play Console account

1. Go to [play.google.com/console/signup](https://play.google.com/console/signup) with the Google account that should own
   the app for good.
2. Choose **Yourself** (personal). Choose **An organisation** only if you have a registered company with a D-U-N-S number:
   it skips the 14-day test in step 7.
3. Pay the one-time US$25, and confirm your identity with an ID in your own legal name.
4. Install the Play Console app on a real Android phone when it asks, to prove you have one. A friend's phone will do.

Your developer name, legal name, country and developer email will be public on the store page.

## Step 4. Create the app

**Home > Create app**:

| Field | Answer |
|---|---|
| App name | `Spotlist: Places to Go` |
| Default language | English (United Kingdom) |
| App or game | App |
| Free or paid | Free (a free app can never become paid) |
| Declarations | read them, then tick them yourself |

## Step 5. Upload it for yourself first (internal testing)

1. **Test and release > Testing > Internal testing > Create new release**.
2. **App signing:** keep "Google-generated key", which is the default.
3. Drag in `upload/spotlist-1.4.0-8.aab`. Paste the release notes from `LISTING.md`.
4. **Testers:** make a list with your own email address and one friend's, then save and publish.
5. Open the opt-in link on an Android phone, install, and try the five things that were only tested on a computer so far:
   - share a reel from Instagram, and a video from TikTok or YouTube, to Spotlist
   - speak a question in Ask
   - add a photo in Ask
   - the location button on the map
   - save a link, then leave the app before it finishes

## Step 6. Fill in the store page and the forms

- **Grow users > Store presence > Main store listing:** paste from `LISTING.md`, and add the pictures in order.
- **Store settings:** category Travel & Local, and the contact details from `LISTING.md`.
- **Test and release > App content:** work through `FORMS.md` from top to bottom.

The Dashboard keeps a list of what is still missing. When it's all ticked, send it for review.

## Step 7. The 14-day test (personal accounts)

1. **Testing > Closed testing > Create track**, and add the same release ("Add from library").
2. Pick your countries.
3. Add at least 12 testers by email. **Invite 15 to 20**, because the count must not drop below 12.
4. Send them the opt-in link. Each one has to open it, tap **Become a tester**, and install the app from Google Play.
5. The 14 days start once 12 people have opted in. They must stay in for 14 days in a row. Ask them to really use it, and
   write down what they tell you: Google asks about it in the next step.

## Step 8. Ask for production

1. **Dashboard > Apply for production**. Drafts for the questions are at the end of `FORMS.md`. Google says it usually
   answers within 7 days.
2. Once you have access: **Production > Create new release**, add the same file from the library, pick countries, and send
   it for review.
3. When it's public, add one more Railway variable, so invite pages link to the store:
   `SPOTLIST_PLAY_URL` = `https://play.google.com/store/apps/details?id=app.spotlist.spotlist`

## Sending an update later

1. Raise the version in `app/pubspec.yaml` (`1.4.0+8` becomes `1.4.1+9`) and `appVersionLabel` in `app/lib/ui.dart`.
2. Build and check it (about 5 minutes):

```bash
bash ~/spotlist/app/tool/make_upload.sh
```

3. Upload the new file from `play-store/upload/` as a new release.

New pictures: `app/tool/make_store_art.py` draws them all from raw screenshots.

## What could still make Google say no

- **How Instagram posts are read.** The server reads public posts and comments without Instagram's permission, partly through
  a company called Apify. Google Play's rules don't allow an app to use another service against its terms. Many apps do
  this, but it is the biggest risk here, and Instagram could also object directly. Setting `SPOTLIST_READING` to
  `official` on Railway switches it off. The price is real: Instagram links are then not opened at all (people paste the
  caption or share a screenshot instead), and TikTok and YouTube give only their caption or title, so fewer places are
  found. Articles and map links work as before.
- **Place search at scale.** Places are looked up on OpenStreetMap's free service, which is for light use. It's fine for a
  test with friends. Before many people use it, switch to a paid search (Google Places or similar).
- **The legal texts** (terms, child safety, privacy) are written to match what the app does, but no lawyer has read them.
  They set a minimum age of 18, and say that child abuse material is reported to the authorities. Make sure you're happy
  to stand by both.
- **Someone must look at reports.** See step 2.
