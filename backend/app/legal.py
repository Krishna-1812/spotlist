"""Public pages about the person's data: the privacy page and the web page for deleting an account.

Every sentence on the privacy page describes what the code actually does. When the code changes what it keeps or
who it sends things to, change this page in the same edit (tests/test_api.py checks the main promises).
"""
from html import escape

UPDATED = "22 December 2026"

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
input:focus { outline: 2px solid var(--mint); outline-offset: 1px; }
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


def _contact(email: str, operator: str) -> str:
    if not email:
        return ""
    who = f"{escape(operator)} runs Spotlist. " if operator else ""
    return (f"<section>\n<h2>Questions</h2>\n<p>{who}Write to <a href=\"mailto:{escape(email)}\">{escape(email)}</a> "
            "about anything on this page, to get a copy of your data, or to have it deleted.</p>\n</section>")


def privacy(email: str = "", operator: str = "", google_places: bool = False) -> str:
    mapping = ("Google (Places), and OpenStreetMap's Nominatim service" if google_places
               else "OpenStreetMap's Nominatim service")
    return _page("Privacy", f"""<h1>Privacy</h1>
<p class="lede">Spotlist keeps the places you save so you can find them again. Here is exactly what that involves, in plain words.</p>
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
</ul>
<p>When you bring in an Instagram or Google export, we read the saves in it and keep those. We don't keep the file.</p>
<p>When you ask Spotlist a question or look for what's near you, your location is used for that one answer and not stored. If you speak a question instead of typing it, the speech service built into your phone (Apple's or Google's) turns it into text. We only receive the text, never the recording. Answers read aloud are spoken by your phone itself.</p>
<p>To stop abuse, such as one person making hundreds of accounts, we count sign-ups and sign-in attempts from each network. We keep a scrambled form of your internet address for this, never the address itself, and delete it within a day or so. We also count how many links each account has read in a day. Our own record of requests holds no internet addresses, locations or searches.</p>
<p>We keep your data until you delete it or your account. Daily copies of our database, kept for a week, protect it against mistakes; anything you delete is gone from those copies within 7 days.</p>
</section>
<section>
<h2>Who sees it</h2>
<ul>
<li><b>Friends</b> see what you choose in <b>What friends see</b>: all your saves, only your lists, or nothing.</li>
<li><b>People in a shared list</b> see the places in that list.</li>
<li><b>Anyone with a vote link</b> sees the places in that vote and the names people typed when voting.</li>
<li><b>Your notes, screenshots, chats and password</b> are never shown to anyone else.</li>
</ul>
</section>
<section>
<h2>Services that help us</h2>
<p>These companies do some of the work. Each gets only what its step needs.</p>
<ul>
<li><b>Anthropic</b> reads the text, cover pictures and screenshots of the posts you save to find the places in them, and suggests which of your lists a new save belongs in, so it sees the names of your lists. When you ask Spotlist a question, it gets your question, any photo or PDF you attach, the earlier messages in that chat, your saves with their notes, lists and ratings, the names of friends who added places to your shared lists, and your location if you allowed it, so it can answer. Under its terms for business customers, it does not train its models on this.</li>
<li><b>Apify</b> fetches a post's public comments when the place is hidden there. It gets the post's link, nothing about you.</li>
<li><b>{mapping}</b> turn place names and addresses into points on the map. They get the place name and area, nothing about you. When you search for a place yourself, they also get the rough part of the country you're in (to about 10 km), so nearby places come first.</li>
<li><b>OpenFreeMap</b> supplies the map you see in the app, drawn from OpenStreetMap's data. Your phone downloads it directly, so OpenFreeMap's servers see your internet address and which area you are looking at, as with any website.</li>
<li><b>Google</b> confirms who you are when you choose to continue with Google.</li>
<li><b>Apple or Google</b> turn the questions you speak into text, through your phone's own speech service and under your phone's privacy terms. Spotlist never gets the recording.</li>
<li><b>Our email service</b> sends the sign-in and password codes you ask for. It gets your email address and the code, nothing else.</li>
<li><b>Railway</b> hosts our servers and the database where your data is stored.</li>
</ul>
<p>There are no ads in Spotlist, no tracking or analytics tools inside the app, and we don't sell or share anything about you for advertising.</p>
</section>
<section>
<h2>Deleting your account</h2>
<p>In the app, go to <b>You</b>, then <b>Delete account</b>. If you no longer have the app, sign in on our <a href="/account/delete">delete account page</a> with your email or username and your password. Your saves, lists, screenshots, chats, votes and friendships are deleted straight away and cannot be brought back. Places you added to a friend's shared list stay in their list, without your notes or ratings.</p>
<p>Deleting the app on its own does not delete your account.</p>
</section>
<section>
<h2>Children</h2>
<p>Spotlist is not meant for children under 13, and we don't knowingly keep data about them.</p>
</section>
{_contact(email, operator)}
<p class="foot">Last updated {UPDATED}.</p>""")


def delete_form(error: str = "", username: str = "", email: str = "") -> str:
    err = f'<p class="bad" role="alert">{escape(error)}</p>' if error else ""
    no_password = ("<p class=\"note\">Never set a password, or you sign in with Google? Open Spotlist and go to "
                   "<b>You</b>, then <b>Delete account</b>."
                   + (f" If you no longer have the app, write to <a href=\"mailto:{escape(email)}\">{escape(email)}</a>."
                      if email else "") + "</p>")
    return _page("Delete your account", f"""<h1>Delete your account</h1>
<p class="lede">This deletes your saves, lists, screenshots, votes and friendships straight away. It cannot be undone.</p>
<section>
<form method="post" action="/account/delete">
<label for="u">Email or username</label>
<input id="u" name="username" autocomplete="username" autocapitalize="none" spellcheck="false" required value="{escape(username)}">
<label for="p">Password</label>
<input id="p" name="password" type="password" autocomplete="current-password" required>
{err}
<button type="submit">Delete my account</button>
</form>
{no_password}
</section>
<p class="foot"><a href="/privacy">Privacy</a></p>""")


def delete_done() -> str:
    return _page("Account deleted", """<h1>Your account is deleted</h1>
<p class="lede">Everything in it is gone. If Spotlist is still on a phone, it will ask you to set up again the next time it opens.</p>""")
