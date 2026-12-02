# Privacy

Mova runs entirely on the iPhone. It has no account, no analytics, no crash reporting, no third-party code, and makes no network requests of its own. Apple's frameworks may download language models when you ask them to. That download goes through Apple, and the text you translate is not part of it.

## What Mova keeps

| Data | Where | For how long |
|---|---|---|
| Translations (original, translated, languages, time, source) | Memory, in `RetentionStore` | Your retention setting. **Default: 15 minutes.** |
| Translations under *24 hours* or *Keep everything* | An encrypted file in Application Support (AES-GCM; the key is in the Keychain, this device only), with complete file protection and excluded from backups | Until they expire or you delete them |
| Screen frames and audio | Memory only, while being processed | Discarded immediately. Never written to disk. |
| Text recognized during an iOS 26 broadcast | The App Group shared by Mova and its broadcast extension, one file per item, with complete file protection (unreadable while locked) and excluded from backups. Not separately encrypted. | Until Mova reads it (it deletes each item as it reads), or until it passes the retention window. At most 200 items, never more than 24 hours. |
| The dashboard password | The Keychain, as a salted PBKDF2-HMAC-SHA256 hash. The plain password is shown to you once and not stored. | Until you change it or wipe |
| Dashboard sign-ins | Memory, as SHA-256 hashes of random tokens | 12 hours, or 30 days if you choose "Keep me signed in". Ends on revoke, sign out all, password change or wipe. |
| Preferences | UserDefaults | Until you delete the app |

## Retention modes

| Mode | Behavior |
|---|---|
| Zero history | Only the line on screen now. Nothing earlier is kept. |
| 5 min, **15 min (default)**, 30 min, 1 hour | Rolling window in memory |
| 24 hours | Encrypted on device |
| Session only | Cleared when you stop translating |
| Keep everything | Encrypted on device until you delete it. Opt-in, never the default, and it needs a confirmation that explains this. |

Expiry is checked every time history is read, not only by the 5-second cleanup. An expired line is never shown or served, and connected dashboards are told to remove it.

## The browser dashboard

- It listens on **127.0.0.1 only** by default, so only apps on this iPhone can reach it.
- It needs a password. Nothing is sent before you sign in.
- Credentials never appear in URLs, in the QR code (which encodes the address only) or in logs.
- The page stores nothing in the browser. Responses are `Cache-Control: no-store`. The view clears itself when you lock it, close it or disconnect, and after 10 minutes in the background.
- **LAN access** is off by default. Turning it on needs a confirmation. **It is plain HTTP and not encrypted:** anyone on the same Wi-Fi network could read the traffic. The password stops other people from opening the dashboard, but it doesn't make the connection private. Mova says this wherever LAN access is offered. TLS for LAN access is not built.

## Controls

**Settings → Privacy & Security** has these controls:

- **Retention**: the modes above
- **Clear history when I stop**
- **Privacy mode**: forces Zero history, turns LAN access off, and stops anything being written to disk
- **Lock with Face ID** when Mova returns from the background
- **Delete all history**
- **Emergency wipe**: stops the session and the dashboard, deletes the history and its encryption key, empties the translation cache, signs out every browser, destroys the dashboard password and clears the clipboard. Your other preferences are kept.

Deletion removes the data from Mova's storage and the Keychain. Flash storage can keep deleted blocks until they're reused, so this is **not a forensic erasure guarantee**. Deleting the encryption key makes any remaining copy of the history file unreadable.

## Permissions

| Permission | Why it's asked | When |
|---|---|---|
| Microphone | Translating speech around you | The first time you choose Audio with the microphone |
| Speech recognition | Turning speech into text (on device where supported) | The same moment |
| Local network | The LAN dashboard | Only if you turn LAN access on |
| Face ID | Locking Mova | Only if you turn the lock on |
| Photos | Translating a photo you pick. The system picker gives Mova only that photo. | When you pick one |
| Screen sharing (iOS 27) | Translating other apps | Each time you start a screen session, through the system picker |
| Screen broadcast (iOS 26) | Translating other apps. The broadcast goes only to Mova's own extension on the iPhone, never to a server. | Each time you tap Translate other apps and confirm in the system sheet |

Mova does not capture protected (DRM) content. The system excludes it, and Mova doesn't try to work around that.
