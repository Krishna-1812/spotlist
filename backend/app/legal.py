"""Public pages: privacy, terms, child safety, deleting an account and reporting something from the web.

Every sentence on the privacy page describes what the code actually does. When the code changes what it keeps or
who it sends things to, change this page in the same edit (tests/test_api.py checks the main promises).
"""
from html import escape

UPDATED = "24 December 2026"
MIN_AGE = 18  # also said in the app when someone joins, and in the stores' age questions: change all of them together

CSS = """<style>
:root { color-scheme: light dark; --ink: #17151A; --soft: #55525C; --bg: #F4FAF7; --card: #fff; --line: #E3EEE9; --mint: #0A9470; }
@media (prefers-color-scheme: dark) { :root { --ink: #F1F1F3; --soft: #A6A4AD; --bg: #0D0E12; --card: #181A20; --line: #262932; --mint: #3DD9B8; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 17px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
main { max-width: 640px; margin: 0 auto; padding: 56px 22px 64px; }
.mark { width: 44px; height: 44px; border-radius: 13px; background: #12B886; display: grid; place-items: center; }
h1 { font-size: 38px; line-height: 1.1; letter-spacing: -.02em; margin: 22px 0 6px; }
.lede { color: var(--soft); margin: 0 0 30px; font-size: 18px; }
section { background: var(--card); border: 1px solid var(--line); border-radius: 22px; padding: 6px 22px 10px; margin: 14px 0; }
h2 { font-size: 19px; margin: 18px 0 4px; }
p, li { color: var(--soft); }
ul { padding-left: 20px; margin: 6px 0 14px; }
li { margin: 4px 0; }
b { color: var(--ink); }
.foot { font-size: 14px; color: var(--soft); margin-top: 26px; }
form { margin: 8px 0 18px; }
label { display: block; font-size: 14px; font-weight: 600; color: var(--ink); margin: 14px 0 6px; }
input { width: 100%; font: inherit; color: var(--ink); background: var(--bg); border: 1px solid var(--line); border-radius: 14px; padding: 12px 14px; }
textarea { width: 100%; min-height: 110px; resize: vertical; font: inherit; color: var(--ink); background: var(--bg); border: 1px solid var(--line); border-radius: 14px; padding: 12px 14px; }
.pick { display: flex; gap: 12px; align-items: center; font-weight: 500; font-size: 16px; margin: 0; padding: 9px 0; }
.pick input { width: 20px; height: 20px; flex: none; accent-color: var(--mint); }
.links a { margin-right: 14px; }
textarea:focus, input:focus { outline: 2px solid var(--mint); outline-offset: 1px; }
button { margin-top: 18px; width: 100%; font: inherit; font-weight: 700; color: #fff; background: #E5484D; border: 0; border-radius: 14px; padding: 13px; cursor: pointer; }
.note { font-size: 15px; }
.bad { color: #E5484D; font-weight: 600; }
a { color: var(--mint); }
</style>"""

MARK = """<div class="mark"><svg width="22" height="22" viewBox="0 0 24 24" fill="#fff" aria-hidden="true"><path d="M12 2a7 7 0 0 0-7 7c0 5.2 7 13 7 13s7-7.8 7-13a7 7 0 0 0-7-7Zm0 9.6A2.6 2.6 0 1 1 12 6.4a2.6 2.6 0 0 1 0 5.2Z"/></svg></div>"""


def _page(title: str, body: str) -> str:
    return ("<!DOCTYPE html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">\n"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">\n"
            f"<title>{escape(title)} · Spotlist</title>\n<meta name=\"theme-color\" content=\"#12B886\">\n"
            f"<meta name=\"robots\" content=\"noindex\">\n{CSS}</head><body><main>\n{MARK}\n{body}\n</main></body></html>\n")


def _mail(email: str, subject: str = "") -> str:
    from urllib.parse import quote
    return f'<a href="mailto:{escape(email)}{"?subject=" + quote(subject) if subject else ""}">{escape(email)}</a>'


def _runs(operator: str) -> str:
    return f"{escape(operator)} runs Spotlist. " if operator else ""


def _contact(email: str, operator: str) -> str:
    if not email:
        return ""
    return (f"<section>\n<h2>Questions</h2>\n<p>{_runs(operator)}Write to {_mail(email)} "
            "about anything on this page, to get a copy of your data, to correct it, or to have it deleted. "
            "We answer within 30 days, and usually much sooner.</p>\n</section>")


FOOT = ('<p class="foot links"><a href="/privacy">Privacy</a><a href="/terms">Terms</a><a href="/help">Help</a>'
        '<a href="/child-safety">Child safety</a><a href="/account/delete">Delete your account</a></p>')


def privacy(email: str = "", operator: str = "", google_places: bool = False, google_maps: bool = False) -> str:
    tiles = ("<b>Google Maps</b> supplies the map you see in the app. Your phone downloads it directly, so Google sees your "
             "internet address and which area you are looking at, under the <a href=\"https://policies.google.com/privacy\">"
             "Google privacy policy</a>." if google_maps else
             "<b>OpenFreeMap</b> supplies the map you see in the app, drawn from OpenStreetMap's data. Your phone downloads "
             "it directly, so OpenFreeMap's servers see your internet address and which area you are looking at, as with any "
             "website.")
    mapping = ("Google (Places), and OpenStreetMap's Nominatim service" if google_places
               else "OpenStreetMap's Nominatim service")
    return _page("Privacy", f"""<h1>Privacy</h1>
<p class="lede">Spotlist keeps the places you save so you can find them again. Here is exactly what that involves, in plain words.</p>
<p class="note">This covers the Spotlist app for Android and iPhone, and Spotlist's web pages.</p>
<section>
<h2>What we keep</h2>
<ul>
<li><b>Your name and username</b>, so friends know who they are adding.</li>
<li><b>Your email address</b>, if you sign up with one or continue with Google, so you can sign in and reset your password. We only email you sign-in codes you asked for. No newsletters.</li>
<li><b>Your password</b>, if you set one, scrambled so that nobody, us included, can read it.</li>
<li><b>If you continue with Google</b>, Google tells us your account number with Google, your name and your email address. That is all we ask for. We never see your Google password, your contacts or anything else in your Google account.</li>
<li><b>What you save:</b> the links you share and any text you add, what the post says about each place and a small copy of its cover picture, the places themselves, and your notes, ratings, lists and votes.</li>
<li><b>Screenshots you bring in</b>, shrunk to a small copy so you can see where a place came from.</li>
<li><b>Your chats with Ask Spotlist</b>: your questions, the answers and any photos or PDFs you attach, so you can go back to them. You can delete one chat or all of them from the chat history.</li>
<li><b>Reports and blocks:</b> who you blocked, and what you report to us with a small copy of it, so we can look into it.</li>
<li><b>That you agreed to our terms</b>, and when.</li>
</ul>
<p>You can take a copy of your places whenever you like: in the app, go to <b>You</b>, then <b>Take your places with you</b>.</p>
<p>When you bring in an Instagram or Google export, we read the saves in it and keep those. We don't keep the file.</p>
<p>When you ask Spotlist a question or look for what's near you, your location is used for that one answer and not stored. We only ever get it while you are using Spotlist, only after you say yes on your phone, and everything else works without it. If you speak a question instead of typing it, the speech service built into your phone (Apple's or Google's) turns it into text. We only receive the text, never the recording. Answers read aloud are spoken by your phone itself.</p>
<p>To stop abuse, such as one person making hundreds of accounts, we count sign-ups and sign-in attempts from each network. We keep a scrambled form of your internet address for this, never the address itself, and delete it within a day or so. We also count how many links each account has read in a day. Our own record of requests holds no internet addresses, locations or searches.</p>
<p>Everything travels between your phone and our server over an encrypted connection. We keep your data until you delete it or your account. Daily copies of our database, kept for a week, protect it against mistakes; anything you delete is gone from those copies within 7 days. We keep a report for a year after it comes in, so we notice when the same thing happens again.</p>
</section>
<section>
<h2>Who sees it</h2>
<ul>
<li><b>Friends</b> see what you choose in <b>What friends see</b>: all your saves, only your lists, or nothing.</li>
<li><b>People in a shared list</b>, and anyone who has its invite link, see the places in that list and, if you planned it as a trip, its days and dates.</li>
<li><b>Anyone with a vote link</b> sees the places in that vote and the names people typed when voting.</li>
<li><b>Your notes, screenshots, chats and password</b> are never shown to other people on Spotlist.</li>
<li><b>If you report something</b>, the person who looks after reports sees it and who sent it. If you report an answer from Ask, that includes your question. The person you reported is never told who it was.</li>
</ul>
</section>
<section>
<h2>Services that help us</h2>
<p>These companies do some of the work. Each gets only what its step needs.</p>
<ul>
<li><b>Anthropic</b> reads the text, cover pictures and screenshots of the posts you save to find the places in them, and suggests which of your lists a new save belongs in, so it sees the names of your lists. When you ask Spotlist a question, it gets your question, any photo or PDF you attach, the earlier messages in that chat, your saves with their notes, lists and ratings, the names of friends who added places to your shared lists, and your location if you allowed it, so it can answer. Under its terms for business customers, it does not train its models on this.</li>
<li><b>Apify</b> fetches a post's public comments when the place is hidden there. It gets the post's link, nothing about you.</li>
<li>Place names and addresses are turned into points on the map by <b>{mapping}</b>, with the place name and area and nothing about you. When you search for a place yourself, that includes the rough part of the country you're in (to about 10 km), so nearby places come first. When you put a pin on the map yourself, OpenStreetMap's Nominatim gets that spot, to tell you its address.</li>
<li>{tiles}</li>
<li><b>Google</b> confirms who you are when you choose to continue with Google.</li>
<li><b>Apple or Google</b> turn the questions you speak into text, through your phone's own speech service and under your phone's privacy terms. Spotlist never gets the recording.</li>
<li><b>Our email service</b> sends the sign-in and password codes you ask for. It gets your email address and the code, nothing else.</li>
<li><b>Railway</b> hosts our servers and the database where your data is stored.</li>
</ul>
<p>Some of these companies work in other countries, the United States included, so your data may be handled there.</p>
<p>There are no ads in Spotlist, no tracking or analytics tools inside the app, and we don't sell or share anything about you for advertising.</p>
</section>
<section>
<h2>Deleting your account</h2>
<p>In the app, go to <b>You</b>, then <b>Delete account</b>. If you no longer have the app, sign in on our <a href="/account/delete">delete account page</a> with your email or username and your password. Your saves, lists, screenshots, chats, votes and friendships are deleted straight away and cannot be brought back. Places you added to a friend's shared list stay in their list, without your notes or ratings.</p>
<p>Deleting the app on its own does not delete your account.</p>
</section>
<section>
<h2>Children</h2>
<p>Spotlist is for people aged {MIN_AGE} and over, and we don't knowingly keep data about anyone younger. If you think a child has an account, tell us and we will delete it.</p>
</section>
{_contact(email, operator)}
<p class="foot">Last updated {UPDATED}.</p>
{FOOT}""")


def terms(email: str = "", operator: str = "", google_maps: bool = False) -> str:
    maps = ("""<p>Some maps and place details come from Google Maps. Using them is covered by the <a href="https://maps.google.com/help/terms_maps.html">Google Maps terms</a> and the <a href="https://policies.google.com/privacy">Google privacy policy</a>.</p>"""
            if google_maps else "")
    reach = f"write to {_mail(email)}" if email else "tell us in the app"
    return _page("Terms of use", f"""<h1>Terms of use</h1>
<p class="lede">The rules for using Spotlist, kept short. By using Spotlist you agree to them.</p>
<section>
<h2>Who can use Spotlist</h2>
<p>You need to be {MIN_AGE} or older. Keep your password to yourself: what happens in your account is up to you. One person, one account.</p>
</section>
<section>
<h2>What you add is yours</h2>
<p>Your saves, notes, lists, photos and questions belong to you. You let us store them and show them to the people you share them with, because that is how Spotlist works. That ends when you delete them.</p>
<p>Only add things you are allowed to add. Posts, photos and captions made by other people stay theirs: Spotlist keeps the place they mention and a small preview for you, with a link back to the original.</p>
</section>
<section>
<h2>What is not allowed</h2>
<p>Names, lists, notes in shared lists, votes, photos and anything else other people can see must not contain or be used for:</p>
<ul>
<li>anything that sexualises, exploits or endangers a child. We remove it, close the account and tell the authorities</li>
<li>nudity, pornography or anything else sexual</li>
<li>bullying, harassment, threats or stalking, and sharing someone's home or private details without their yes</li>
<li>hate against people for their race, caste, religion, gender, sexuality, disability, age or where they come from</li>
<li>violence, terrorism, self-harm, or helping anyone do something dangerous or illegal</li>
<li>drugs, weapons or other illegal goods</li>
<li>spam, scams, or pretending to be somebody you are not</li>
<li>work that belongs to somebody else, without their permission</li>
</ul>
<p>Please don't try to break into Spotlist, copy it in bulk, overload it or get around its limits, and don't use Ask Spotlist to make any of the things above.</p>
</section>
<section>
<h2>If something is wrong</h2>
<p>You can report a person, a place, a list, a vote or an answer from its menu in the app, or from the link at the bottom of a shared page. You can also block a person: you then can't add, invite or see each other. They are not told.</p>
<p>We look at every report, most within two days and anything about a child first. We remove what breaks these rules, and we may suspend or close the account behind it. If we got it wrong, {reach} and a person will look again.</p>
<p>If something on Spotlist uses your work without permission, send us the link, say what is yours, and we will take it down if you are right.</p>
</section>
<section>
<h2>Check before you go</h2>
<p>Places close, move and change their prices. Spotlist finds places by reading posts and asking map services, and Ask Spotlist writes its answers by computer. Both can be wrong. Check anything that matters, such as opening times, allergies, prices, safety and travel rules, with the place itself or an official source.</p>
{maps}
</section>
<section>
<h2>The small print</h2>
<p>Spotlist is offered as it is. We work to keep it running and your saves safe, but we can't promise it will always work or never make a mistake, and parts of it may change or stop. If we ever close it, we will give you time to take your saves with you.</p>
<p>As far as the law allows, we are not responsible for losses that come from relying on what Spotlist shows. Nothing here takes away rights that the law where you live gives you.</p>
<p>You can stop at any time by <a href="/account/delete">deleting your account</a>. When these terms change in a way that matters, the app shows you and asks again.</p>
</section>
{_contact(email, operator)}
<p class="foot">Last updated {UPDATED}.</p>
{FOOT}""")


def child_safety(email: str = "", operator: str = "") -> str:
    contact = (f"<p>{_runs(operator)}For anything about child safety, write to {_mail(email, 'Child safety')}. A person reads "
               "it and can act on it.</p>" if email else "")
    return _page("Child safety", f"""<h1>Child safety</h1>
<p class="lede">Spotlist has no tolerance for child sexual abuse or exploitation, in any form.</p>
<section>
<h2>Our standards</h2>
<ul>
<li>Spotlist is for people aged {MIN_AGE} and over.</li>
<li>Nobody may use Spotlist to share, ask for, link to or describe child sexual abuse material, or to groom, sexualise, exploit or endanger a child. That includes drawings and pictures made by a computer.</li>
<li>It makes no difference whether it is in a name, a list, a note, a photo, a vote or a question to Ask Spotlist.</li>
</ul>
</section>
<section>
<h2>How to report it</h2>
<p>In the app, open the menu on a person, place, list, vote or answer, choose <b>Report</b>, then <b>Harms a child</b>. On a shared Spotlist page, use the <b>Report this page</b> link at the bottom.</p>
<p>If a child is in danger right now, call your local emergency number first.</p>
</section>
<section>
<h2>What we do</h2>
<p>Reports about children are looked at before all others. We remove the content, close the account, keep what the law asks us to keep, and report it to the National Center for Missing and Exploited Children or to the authorities where it happened. We follow the child safety laws that apply to us.</p>
{contact}
</section>
<p class="foot">Last updated {UPDATED}.</p>
{FOOT}""")


def help_page(email: str = "", operator: str = "") -> str:
    write = (f"""<section>
<h2>Write to us</h2>
<p>{_runs(operator)}For anything at all, write to {_mail(email, 'Spotlist help')}. A person answers, usually within a few days.</p>
</section>""" if email else "")
    return _page("Help", f"""<h1>Help</h1>
<p class="lede">Something not working, or someone bothering you? Start here.</p>
{write}
<section>
<h2>A link gave no place</h2>
<p>Some posts never say where they were filmed. Copy the caption, or a comment that names the place, and paste it together with the link. A screenshot of the post works too.</p>
</section>
<section>
<h2>A pin is in the wrong spot</h2>
<p>Open the place, scroll to <b>Details</b> and tap <b>Wrong spot? Move this pin</b>.</p>
</section>
<section>
<h2>Someone or something is not OK</h2>
<p>Open the menu on a person, place, list, vote or answer and choose <b>Report</b>. To stop someone from finding or adding you, choose <b>Block</b>. You can undo it under <b>You, Blocked people</b>.</p>
</section>
<section>
<h2>What friends can see</h2>
<p>You decide under <b>You, What friends see</b>: every save, only the ones in your lists, or nothing. Notes are always private.</p>
</section>
<section>
<h2>Leaving Spotlist</h2>
<p>In the app: <b>You, Delete account</b>. Without the app: <a href="/account/delete">delete your account here</a>.</p>
</section>
{FOOT}""")


_REPORTING = {"vote": "this vote", "list": "this list", "person": "this person"}


def report_form(what: str, code: str, kind: str, error: str = "", reason: str = "", note: str = "") -> str:
    from .safety import REASONS
    picks = "".join(f'<label class="pick"><input type="radio" name="reason" value="{k}" required'
                    f'{" checked" if k == reason else ""}>{escape(v)}</label>'
                    for k, v in REASONS.items() if k != "wrong")
    err = f'<p class="bad" role="alert">{escape(error)}</p>' if error else ""
    return _page("Report", f"""<h1>What's wrong?</h1>
<p class="lede">Tell us about {_REPORTING[kind]}. A person looks at every report, and we never say who sent it.</p>
<section>
<form method="post" action="/report/{escape(what)}/{escape(code)}">
{picks}
<label for="n">Anything else we should know? You can leave this empty.</label>
<textarea id="n" name="note" maxlength="1000">{escape(note)}</textarea>
{err}
<button type="submit">Send report</button>
</form>
</section>
<p class="note">If someone is in danger, call your local emergency number first.</p>
{FOOT}""")


def report_done() -> str:
    return _page("Thank you", f"""<h1>Thank you</h1>
<p class="lede">We got it, and a person will look at it. If it breaks our <a href="/terms">terms</a>, we take it down.</p>
{FOOT}""")


def report_gone() -> str:
    return _page("Not here", f"""<h1>This isn't here anymore</h1>
<p class="lede">It was deleted, or the link was copied wrong. There is nothing left to report.</p>
{FOOT}""")


def delete_form(error: str = "", username: str = "", email: str = "") -> str:
    err = f'<p class="bad" role="alert">{escape(error)}</p>' if error else ""
    by_email = (f"""<li>If you no longer have the app, write to {_mail(email, "Delete my Spotlist account")} with your name and username in Spotlist. We check it is really you, delete the account within 30 days and tell you when it is done.</li>"""
                if email else "")
    return _page("Delete your account", f"""<h1>Delete your Spotlist account</h1>
<p class="lede">This deletes your Spotlist account and what is in it straight away. It cannot be undone.</p>
<section>
<h2>With your password</h2>
<form method="post" action="/account/delete">
<label for="u">Email or username</label>
<input id="u" name="username" autocomplete="username" autocapitalize="none" spellcheck="false" required value="{escape(username)}">
<label for="p">Password</label>
<input id="p" name="password" type="password" autocomplete="current-password" required>
{err}
<button type="submit">Delete my account</button>
</form>
</section>
<section>
<h2>Without a password</h2>
<p>For when you never set one, or you sign in with Google.</p>
<ul>
<li>In the app, tap your picture, scroll to the end of <b>You</b> and choose <b>Delete account</b>.</li>
{by_email}
</ul>
</section>
<section>
<h2>What is deleted</h2>
<ul>
<li>Your name, username, email address and password</li>
<li>Your saves, notes, ratings, lists and votes</li>
<li>Your screenshots, photos, PDFs and chats with Ask Spotlist</li>
<li>Your friendships and blocks</li>
</ul>
<h2>What stays</h2>
<ul>
<li>Places you added to a friend's shared list stay in their list, without your name, notes or ratings.</li>
<li>Copies of our database are deleted within 7 days.</li>
<li>If you were reported for breaking our terms, we keep that report for a year.</li>
</ul>
<p>To delete only some of it, such as one save, one list or your chats, use the app: your account stays.</p>
</section>
{FOOT}""")


def delete_done() -> str:
    return _page("Account deleted", """<h1>Your account is deleted</h1>
<p class="lede">Everything in it is gone. If Spotlist is still on a phone, it will ask you to set up again the next time it opens.</p>""")
