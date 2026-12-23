"""Checks a Google Play upload file (.aab) before it is uploaded, against what Google asks for.

    backend/.venv/bin/python app/tool/check_upload.py play-store/upload/<file>.aab
Uses only what Flutter already put on this Mac: Google's bundletool from Gradle's cache, and the Android NDK.
"""
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
JAVA = ROOT / ".toolchain/jdk/Contents/Home/bin"
SDK = Path.home() / "Library/Android/sdk"
CACHE = Path.home() / ".gradle/caches/modules-2/files-2.1"
LIVE = b"https://server-production-124c3b40.up.railway.app"
ALLOWED = {"INTERNET", "ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION", "RECORD_AUDIO", "WAKE_LOCK",
           "ACCESS_NETWORK_STATE", "RECEIVE_BOOT_COMPLETED", "DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"}
bad = []


def say(ok: bool, what: str) -> None:
    print("ok  " if ok else "BAD ", what)
    if not ok:
        bad.append(what)


def run(*args) -> str:
    return subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=120).stdout


def jars() -> str:
    names = ["com.android.tools.build/bundletool", "com.google.guava/guava", "com.google.guava/failureaccess",
             "com.google.protobuf/protobuf-java", "com.google.protobuf/protobuf-java-util", "com.google.dagger/dagger",
             "javax.inject/javax.inject", "org.bitbucket.b_c/jose4j", "org.slf4j/slf4j-api",
             "com.android.tools.build/aapt2-proto", "com.google.code.gson/gson"]
    found = [sorted((CACHE / n).rglob("*.jar"))[-1] for n in names if (CACHE / n).exists()]
    return ":".join(map(str, found))


def main(aab: Path) -> None:
    out = run(JAVA / "java", "-cp", jars(), "com.android.tools.build.bundletool.BundleToolMain", "dump", "manifest",
              f"--bundle={aab}")
    get = lambda k: (re.search(rf'{k}="([^"]*)"', out) or [None, ""])[1]
    say(get("package") == "app.spotlist.spotlist", f"package {get('package')}")
    print("    ", f"version {get('android:versionName')} ({get('android:versionCode')})")
    say(get("android:targetSdkVersion") == "36", f"made for Android 16 (API {get('android:targetSdkVersion')}), "
                                                 f"runs from API {get('android:minSdkVersion')}")
    asks = {p.rsplit(".", 1)[1] for p in re.findall(r'<uses-permission[^>]*android:name="([^"]+)"', out)}
    say(bool(asks) and asks <= ALLOWED, "permissions: " + ", ".join(sorted(asks)))
    needed = [f for f in re.findall(r"<uses-feature[^>]*>", out) if 'required="false"' not in f]
    say(not needed, "no hardware is required, so no device is shut out" if not needed else str(needed))
    say('android:debuggable="true"' not in out, "not a debugging build")

    cert = run(JAVA / "keytool", "-printcert", "-jarfile", aab)
    say("SHA256" in cert and "Android Debug" not in cert,
        "signed: " + (re.search(r"Owner: (.*)", cert) or [None, "NOT SIGNED"])[1])
    print("    ", "until " + (re.search(r"until: (.*)", cert) or [None, "?"])[1])

    readelf = next((SDK / "ndk").rglob("llvm-readelf"))
    with zipfile.ZipFile(aab) as z, tempfile.TemporaryDirectory() as tmp:
        say(z.testzip() is None, f"the file is whole ({aab.stat().st_size / 1e6:.0f} MB)")
        libs = [n for n in z.namelist() if n.startswith("base/lib/") and n.endswith(".so")]
        say({n.split("/")[2] for n in libs} == {"arm64-v8a", "armeabi-v7a", "x86_64"}, "64-bit and 32-bit phones")
        small, unstripped = [], []
        for n in libs:
            f = Path(z.extract(n, tmp))
            if "armeabi" not in n:
                loads = re.findall(r"LOAD.*?(0x[0-9a-f]+)$", run(readelf, "-lW", f), re.M)
                if not loads or any(int(a, 16) < 16384 for a in loads):
                    small.append(n)
            if ".debug_info" in run(readelf, "-SW", f):
                unstripped.append(n)
        say(not small, f"16 KB memory pages, all {len(libs)} libraries" if not small else f"not 16 KB: {small}")
        say(not unstripped, "libraries carry no debugging data" if not unstripped else f"not stripped: {unstripped}")
        dex = sum(i.file_size for i in z.infolist() if i.filename.endswith(".dex"))
        say(dex < 10e6, f"Java/Kotlin code is {dex / 1e6:.1f} MB (Google's limit for this is 10 MB)")
        say(any("proguard.map" in n for n in z.namelist()) and any(n.endswith(".sym") for n in z.namelist()),
            "crash reports in Play Console will be readable (mapping and symbols are inside)")
        app = z.read("base/lib/arm64-v8a/libapp.so")
        say(LIVE in app and b"10.0.2.2" not in app, "talks to the live server")
        names = "\n".join(z.namelist())
        say(not re.search(r"\.env|key\.properties|\.jks|google-services", names), "no key files inside")
    print("\nReady to upload." if not bad else f"\nDON'T upload: {len(bad)} thing(s) to fix.")
    sys.exit(bool(bad))


main(Path(sys.argv[1]))
