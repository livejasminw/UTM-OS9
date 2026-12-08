#!/usr/bin/env python3
"""Turns on mGBA's e-Reader dot-code scanner without FFmpeg.

The scanner is compiled only with USE_FFMPEG, and uses FFmpeg for a single grayscale
resize (FFmpegScale). The app provides FFmpegScale itself (Sources/Bridge/ScaleShim.c).
"""
import sys
from pathlib import Path

path = Path(sys.argv[1]) / "src/gba/cart/ereader.c"
text = path.read_text()
marker = "/* DuoAdvance: scanner without FFmpeg */"
if marker in text:
    sys.exit(0)

header_old = """#ifdef USE_FFMPEG
#include <mgba-util/convolve.h>
#ifdef USE_PNG
#include <mgba-util/image/png-io.h>
#include <mgba-util/vfs.h>
#endif

#include "feature/ffmpeg/ffmpeg-scale.h"
#endif"""
header_new = marker + """
#include <mgba-util/convolve.h>
#include <mgba-util/image.h>
#include <mgba-util/vfs.h>
#ifdef USE_PNG
#include <mgba-util/image/png-io.h>
#endif
void FFmpegScale(const void* input, int iwidth, int iheight, unsigned istride,
                 void* output, int owidth, int oheight, unsigned ostride,
                 enum mColorFormat format, int quality);"""
if header_old not in text:
    sys.exit("ereader.c header block not found; update patch_mgba.py for this mGBA version")
text = text.replace(header_old, header_new)

# the scanner section itself
count = text.count("#ifdef USE_FFMPEG")
if count != 1:
    sys.exit(f"expected one remaining '#ifdef USE_FFMPEG' in ereader.c, found {count}")
text = text.replace("#ifdef USE_FFMPEG", "#if 1 " + marker)
path.write_text(text)
print("patched", path)
