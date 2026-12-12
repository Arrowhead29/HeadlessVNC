# Headless

A native iPhone/iPad VNC remote desktop app (SwiftUI + UIKit + Metal), built around
Windows PCs running TightVNC or UltraVNC. It needs iOS 17+ and uses no third-party packages.

## Building without a Mac (GitHub Actions → TestFlight)

`.github/workflows/ios.yml` builds on GitHub's cloud Macs.

Both jobs run on GitHub's `xcode-27` Macs (Xcode 27, iOS 27 SDK), which iPhone Duo's
full-screen layout and hinge APIs require. During the preview those Macs only reliably
pick up jobs from public repositories.

- **Compile (unsigned)** runs on every push to `main`. It compiles the app and saves an
  unsigned `.ipa` as a build artifact. It needs no secrets.
- **Sign & upload to TestFlight** runs when you start the workflow manually
  (*Actions → iOS → Run workflow*). It signs the app with your Apple Developer account and
  uploads it to TestFlight.

### TestFlight setup (one time, on your PC's browser)

1. **Register the bundle ID.** On developer.apple.com, go to *Certificates, IDs & Profiles →
   Identifiers → +*. Choose *App IDs → App*, select *Explicit*, and enter `app.ichabod.ios`.
2. **Create the app record.** On appstoreconnect.apple.com, go to *Apps → + → New App*.
   Choose iOS, pick that bundle ID, and enter any SKU. The name has to be unique on the
   App Store, so use something like "Headless VNC" if "Headless" is taken.
3. **Create an API key.** In App Store Connect, go to *Users and Access → Integrations →
   App Store Connect API → +*. Give it **Admin** access and download the `.p8` file (you can
   only download it once). Note the **Key ID** and the **Issuer ID**.
4. **Create a signing key.** In PowerShell, run
   `ssh-keygen -t rsa -b 2048 -m PEM -f ichabod_signing_key` and press Enter twice
   to skip the passphrase.
5. **Add four repository secrets** under *Settings → Secrets and variables → Actions → New
   repository secret*:

   | Secret | Value |
   |---|---|
   | `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID |
   | `APP_STORE_CONNECT_KEY_IDENTIFIER` | Key ID |
   | `APP_STORE_CONNECT_PRIVATE_KEY` | full contents of the `.p8` file |
   | `CERTIFICATE_PRIVATE_KEY` | full contents of `ichabod_signing_key` (the file *without* `.pub`) |

6. Run the workflow. After Apple finishes processing (about 5–15 minutes), the build shows
   up in the TestFlight app on your iPhone.

The first TestFlight run creates one Apple Distribution certificate tied to your signing
key, and later runs reuse it. If Apple says you've reached the certificate limit, revoke an
old distribution certificate you no longer use on developer.apple.com.

GitHub Free includes 2,000 Actions minutes a month for private repos, and macOS minutes
count 10×, so you get roughly 200 macOS minutes. That's about 25–30 builds. Public repos
build for free.

### With a Mac (optional)

Open `Headless.xcodeproj` in Xcode 16+, set your Team under *Signing & Capabilities*,
and run it on your iPhone.

### First launch

iOS asks for **Local Network** access. Allow it, then tap *Reconnect*.

## Windows PC setup (TightVNC)

1. Install **TightVNC** (Server component) on the PC.
2. TightVNC Server → *Configuration* → *Server* tab: set a **primary password**
   (VNC passwords use at most 8 characters).
3. Allow TightVNC through Windows Firewall on **Private** networks (TCP 5900).
4. In Headless tap **+ → Scan Network**, or add the PC by IP address.

UltraVNC works too. Use the standard VNC password and *not* MS-Logon. RealVNC Server
only works if it's set to "VNC password" authentication with encryption set to *Prefer off*.

**Away from home:** VNC traffic isn't encrypted. Install **Tailscale** on the PC and the
iPhone, then add the PC by its Tailscale IP (100.x.y.z). You won't need to forward port 5900.

## Features

- Saved computers with live thumbnails of the last session, passwords in the Keychain
- LAN discovery: a fast /24 sweep on port 5900 (Windows servers don't advertise), plus Bonjour `_rfb._tcp`
- RFB 3.3 / 3.7 / 3.8 with None, VNC password, and TightVNC (type 16) security
- Encodings: **Tight** (zlib + JPEG, palette and gradient filters), **ZRLE**, Hextile, RRE, CopyRect, Raw,
  plus cursor shape, desktop resize (incl. extended), LastRect, and compression/quality levels
- Quality presets: Lossless (LAN), Balanced (JPEG q7), Low bandwidth (JPEG q3)
- Metal renderer that only redraws when something changes, with pinch-zoom, pan and a client-drawn cursor
- **Trackpad mode**: drag to move, tap to click, two-finger tap to right-click, hold then drag to select,
  two-finger scroll, and acceleration
- **Touch mode**: tap where you touch, one finger pans the zoomed view, hold then drag to select
- Software keyboard with an extra-keys bar: Esc, Tab, sticky Ctrl/Alt/Win/Shift (tap = once,
  tap again = lock), arrows with auto-repeat, Home/End/PgUp/PgDn/Del/Ins, F1–F12, PrtSc, Ctrl-Alt-Del
- Hardware keyboards (iPad Magic Keyboard / Bluetooth) with real key-down/up and ⌘ → Ctrl mapping
- Special-keys menu: Ctrl+Alt+Del, Task Manager, Win, Win+R, Win+D, Alt+Tab, Alt+F4
- Clipboard: the PC → iPhone direction is automatic; the iPhone → PC direction is a button.
  *Type Clipboard* sends the text as keystrokes for places that ignore clipboard sync (e.g. the login screen)
- Screen stays awake during a session; when the app goes to the background it closes the
  session cleanly and reconnects when you come back

## Project layout

```
Headless/
  App/          App entry + settings keys
  RFB/          Protocol core: stream, client, DES auth, zlib, decoders, keysyms
  Session/      Session model, Metal view + shaders, gestures, keyboards, toolbar
  Hosts/        Host model, JSON store, Keychain, thumbnails
  Discovery/    Subnet sweep + Bonjour
  GameStream/   Sunshine support: pairing, server API, video/audio, input (Headless's own code)
  Vendor/       Third-party code, kept separate (see below)
  Views/        Host grid, editor, scan, settings
Config/         Info.plist additions, bridging header
Tools/protocol-tests/   Python mirror of the RFB core + tests against a real VNC server
```

## Sunshine and third-party code

Each computer can connect with VNC or with Sunshine (Moonlight's game-streaming server).
Sunshine streaming uses [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c),
vendored unchanged except for its crypto backend in `Headless/Vendor/MoonlightCommon`. That
library is **GPLv3**, so a build that includes it is GPLv3 as a whole; that's fine for personal
use. Everything in `Headless/GameStream` is Headless's own code and talks to the library only
through `Limelight.h`, so the folder can later be replaced by an in-house implementation (for
example, for an App Store release under another license).

## Verified

The decoders and handshake in `RFB/` were ported line by line to Python
(`Tools/protocol-tests`) and run against a real TigerVNC server. Raw, RRE, Hextile, CopyRect,
ZRLE and Tight decode pixel-exact, including incremental updates through persistent zlib
streams. Tight+JPEG reaches about 57 dB PSNR. VNC auth, auth-failure reasons, cursor shapes
and pointer events were also checked, and the gradient filter passed a round-trip test.
The Swift layer itself still needs its first build in Xcode.

## Not in v1

SSH tunneling, macOS Screen Sharing login (Apple's ARD auth), choosing a monitor on
multi-monitor PCs, iCloud sync, Wake-on-LAN (it needs Apple's multicast entitlement),
and pointer/trackpad input on iPad.
