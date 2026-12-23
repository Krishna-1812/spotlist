# Play Console forms: every answer

All of these are under **Test and release > App content** (Google may show some in a different order or move them). The
answers were checked against the app's code and its privacy page on 23 December 2026. If the app changes what it collects,
change the privacy page and these answers together: Google compares them.

Web addresses used below (they work once the new server is live):

| What | Address |
|---|---|
| Privacy policy | `https://server-production-124c3b40.up.railway.app/privacy` |
| Delete account | `https://server-production-124c3b40.up.railway.app/account/delete` |
| Terms | `https://server-production-124c3b40.up.railway.app/terms` |
| Help | `https://server-production-124c3b40.up.railway.app/help` |
| Child safety standards | `https://server-production-124c3b40.up.railway.app/child-safety` |

## 1. Privacy policy

Paste the privacy policy address.

## 2. Ads

**No**, my app does not contain ads.

## 3. App access

Choose **All or some functionality in my app is restricted** (the app starts with a sign-up page), and add one instruction:

| Field | Answer |
|---|---|
| Name | `No sign-in details needed` |
| Username, password | leave empty, and tick "No other information is required" if it is offered |
| Instructions | the text below |

```text
You don't need an account from us. Open the app, tap "Next" twice, "Get started", then "Skip for now". Type any name, tick the box, and tap "Start saving". This makes a new account with no email and no password.

To see the main feature: tap the + button, paste this link and tap "Find the places":
https://www.google.com/maps/place/Eiffel+Tower/@48.8583701,2.2944813,17z

Reporting and blocking: answers in Ask have a flag button under them. To report or block a person, open them from the Friends tab and use the menu at the top right (this needs a second account that you add as a friend). Blocked people are listed under You.

Delete account: tap the round picture at the top right, scroll down, "Delete account".
```

If Google asks for a username and password anyway, make a normal account in the app yourself (any username, with a
password), save a few places in it and enter those details here.

## 4. Content rating (questionnaire)

Category: **All other app types**. Contact email: the public one from the listing.

| Question | Answer |
|---|---|
| Violence, blood, fear | No |
| Sexual content or nudity | No |
| Bad language | No |
| Drugs, alcohol, tobacco: does the app feature or encourage them | No (a saved place can be a bar, chosen by the user) |
| Gambling, real or pretend | No |
| Can users interact or exchange content | **Yes** (shared lists, friends' maps, votes) |
| Is that the app's main purpose | No |
| Can users block other users or their content | **Yes** |
| Can users report other users or their content | **Yes** |
| Is there moderation | **Yes**, a person reviews every report (that person is you: see step 2 of the guide) |
| Is interaction limited to invited friends | **Yes** (friends you accepted, and people you invited to a list or a vote; there is no messaging) |
| Does the app share the user's current physical location with other users | No (friends see places someone saved, never where they are) |
| Can users buy digital goods | No |
| Cash rewards, NFTs, crypto | No |
| Is it a web browser or search engine | No |
| Is it a news or educational product | No |

## 5. Target audience and content

| Question | Answer |
|---|---|
| Target age groups | **18 and over** only |
| Could the store listing unintentionally appeal to children | No |

If it offers "Restrict minor access", you can switch it on: it matches our terms.

## 6. Data safety

### Overview

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types | **Yes** |
| Is all of the user data encrypted in transit | **Yes** |
| How can people create an account | **Username and password**, and **Other** (a name only, with no password). Tick OAuth only after Google sign-in is switched on |
| Delete account address | the delete account address above |
| Can users ask for some data to be deleted without deleting the account | **Yes** (each place, list, chat and import can be deleted in the app); use the help address |
| Independent security review | No |

### Data types to tick

For every one of these: **Collected: yes. Shared: no. Processed ephemerally: no.**

(Shared is "no" because the companies in our privacy page work for us as service providers, and what friends see is shown
because the user chose it. Google leaves both out of "sharing".)

| Group | Type | Required or optional | Purposes to tick |
|---|---|---|---|
| Location | Approximate location | Optional | App functionality |
| Location | Precise location | Optional | App functionality |
| Personal info | Name | Required | App functionality, Account management |
| Personal info | Email address | Optional | Account management |
| Personal info | User IDs | Required | App functionality, Account management, Fraud prevention, security and compliance |
| Photos and videos | Photos | Optional | App functionality |
| Files and docs | Files and docs | Optional | App functionality |
| App activity | In-app search history | Optional | App functionality |
| App activity | Other user-generated content | Optional | App functionality, Personalisation |

### Leave these unticked, and why

| Type | Why |
|---|---|
| Audio | The phone's own speech service turns speech into text. We never get the recording. |
| Messages | There is no messaging between people. Ask is covered by "Other user-generated content". |
| Contacts, calendar, health, financial info | Never asked for. |
| App info and performance (crash logs, diagnostics) | There is no crash or analytics tool in the app. |
| Device or other IDs | None are read or sent. The app only says "Android" when signing in. |
| App interactions, installed apps, web browsing | Not recorded. |

## 7. Everything else on that page

| Form | Answer |
|---|---|
| Advertising ID | **No**, the app does not use an advertising ID |
| Government apps | No |
| Financial features | My app doesn't provide any financial features |
| Health | My app doesn't have any health features |
| News | No |
| Photo and video permissions | Not needed: the app uses Android's own photo picker and asks for no photo permission |
| Foreground service, exact alarm, full-screen intent, all-files access, background location | Not needed: none is in the app |
| Child safety standards | Only shown for Social and Dating apps. If you are asked: our standards are at the child safety address above, reports are made inside the app, and the contact is the public email |

## 8. Countries

Pick **India** first, or every country where you have testers. You can add more at any time. For the European Union, Google
also asks whether you are a **trader**. For a free app you make as a hobby the answer is usually "non-trader", but that is
your legal statement to make; a trader's address and phone number are shown on the store page.

## 9. When you apply for production (after the 14 days)

Google asks these in its own words. Answer honestly, from what really happened. Drafts to start from:

```text
How did you recruit testers? Friends and family who save places from social media, invited by email.

How did testers use the app? They saved places from links, made and shared lists, voted on where to eat and used Ask. [Add what you saw.]

What feedback did you get, and what did you change? [List two or three real things.]

Who is the app for? Adults who find places to go in videos and articles, and want them on one map to plan trips with friends.

What makes it useful? It turns one shared link into places on a map, files them in lists, and lets friends decide together.

How do you know it's ready? Automated tests cover the server and every screen at several text and screen sizes; testers used it for 14 days; the bugs they found are fixed.
```
