/// Google sign-in on iPhone needs the iOS OAuth client ID compiled in, because its reversed form must also be
/// a URL scheme in ios/Runner/Info.plist (CFBundleURLTypes). Set both together, then rebuild.
/// Android needs nothing here: it uses the web client ID the server hands out.
const iosGoogleClientId = '';
