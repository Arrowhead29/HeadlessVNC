//
//  Headless-Bridging-Header.h
//  Exposes C code to Swift:
//  - the system zlib (linked with -lz) for ZRLE and Tight decoding
//  - the vendored Moonlight streaming library (Headless/Vendor/MoonlightCommon) for Sunshine
//

#include <zlib.h>
#include "Limelight.h"

// Headless/GameStream/StreamLog.c
void HLInstallStreamLogger(void);
