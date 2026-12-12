# Moonlight common library (vendored)

This folder is [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c)
(commit 268247a), the GameStream / Sunshine streaming core used by Moonlight. Headless uses it
to stream from computers running Sunshine. It is licensed under the GNU GPL v3 (LICENSE.txt);
ENet and nanors keep their own licenses (enet/LICENSE-enet.txt, nanors/LICENSE-nanors.txt).

Changes for Headless:

- `src/PlatformCrypto.c` is replaced with an Apple version (CommonCrypto + CryptoKit) so the
  library builds without OpenSSL.
- `src/Pairing.c` isn't included (it needs expat and OpenSSL); Headless pairs in Swift.
- Only the ENet and nanors sources the library actually builds are included.

Everything Headless itself adds lives outside this folder and talks to the library only
through `Limelight.h`, so this folder can be swapped for another implementation later.
