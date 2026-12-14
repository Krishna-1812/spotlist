import os

# Every test signs up from the same address; the sign-up limit gets its own test (test_account.py).
os.environ.setdefault("SPOTLIST_SIGNUPS_HOURLY", "1000000")
os.environ.setdefault("SPOTLIST_SIGNUPS_DAILY", "1000000")
os.environ.setdefault("SPOTLIST_BACKUPS", "off")
