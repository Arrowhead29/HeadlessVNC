// Forwards the streaming library's log messages (printf-style, which Swift can't receive
// directly) to Headless's stream log.

#include <stdarg.h>
#include <stdio.h>
#include "Limelight.h"

void HLStreamLogLine(const char* line);

static void HLStreamLog(const char* format, ...) {
    char line[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    HLStreamLogLine(line);
}

void HLInstallStreamLogger(void) {
    LiSetLoggingCallback(HLStreamLog);
}
