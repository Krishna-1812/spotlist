# Starter prompt for a new Claude session

Open Claude Code with `~/spotlist` as the working folder, then paste everything between the two lines below as your
first message.

---

I'm continuing work on Spotlist, my app in ~/spotlist (a Flutter app in app/ and a Python FastAPI + SQLite server in
backend/, hosted on Railway). Another Claude session built it with me; you're picking it up.

Before doing anything else:
1. Read ~/spotlist/HANDOFF.md in full. It has the hosting details, build and test commands, what is built, the open
   items, the traps already hit, and my rules.
2. Then read ~/spotlist/README.md and ~/spotlist/SIGN_IN_SETUP.md.
3. Save my rules (HANDOFF.md section 8) and the key project facts to your memory so future sessions keep them.
4. Reply with a short summary of the app, where it's hosted and how you'll deploy and test, and the open items you
   see. Don't change any code until I ask.

The rules that matter most, in case you only skim:
- No gradients anywhere in the app: flat, subtle colours only. Coloured glows, blurred blobs, shine and see-through
  frosted glass count as gradients.
- It must look hand-built, not AI-made: user-facing copy never mentions AI, Claude or models, and no sparkle icons
  or ✨.
- Never send me the APK unless I ask for it in that message. Build it and check it on the emulator, then just tell me
  what changed.
- No em dashes in anything you write.
- Never print, paste or commit secrets (Railway token, API keys, signing key, test passwords). HANDOFF.md section 4
  says where they live; when checking one works, show only its length.
- Railway: only touch the "spotlist" project in my workspace. Deploy with the command in HANDOFF.md section 3. My
  workspace has other projects; leave them alone.
- Check every change on the iPhone simulator and the Android emulator before calling it done, and say plainly what
  you couldn't check.
- Ask me before anything destructive or outward-facing.
- ~/spotlist is not a git repo; don't commit unless I ask.

---
