// Thin C interface over libmgba for the Swift app.
#ifndef MGBA_BRIDGE_H
#define MGBA_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MBEmu MBEmu;

enum {
    MB_PLATFORM_GBA = 0,
    MB_PLATFORM_GB = 1,
};

/// Keys, as bits of the mask passed to mb_set_keys (GBA order; mGBA maps them for GB too)
enum {
    MB_KEY_A = 1 << 0,
    MB_KEY_B = 1 << 1,
    MB_KEY_SELECT = 1 << 2,
    MB_KEY_START = 1 << 3,
    MB_KEY_RIGHT = 1 << 4,
    MB_KEY_LEFT = 1 << 5,
    MB_KEY_UP = 1 << 6,
    MB_KEY_DOWN = 1 << 7,
    MB_KEY_R = 1 << 8,
    MB_KEY_L = 1 << 9,
};

/// Loads a ROM. The save file is created if missing and written back as the game saves.
/// biosPath may be NULL (mGBA then uses its built-in BIOS). Returns NULL on failure.
/// Diagnostics: lines go to stderr and, once opened, to a log file (flushed to disk at once).
void mb_log_open(const char* path);
void mb_log(const char* message);

MBEmu* mb_create(const char* romPath, const char* savePath, const char* biosPath);
void mb_destroy(MBEmu* emu);

int mb_platform(const MBEmu* emu);
/// The loaded ROM is a Nintendo e-Reader (game code PSAE/PSAJ/PSAP)
bool mb_is_ereader(const MBEmu* emu);

void mb_video_size(const MBEmu* emu, unsigned* width, unsigned* height);
/// RGBX8888 pixels (R in the lowest byte), mb_video_stride pixels per row
const uint32_t* mb_video_buffer(const MBEmu* emu);
unsigned mb_video_stride(const MBEmu* emu);

double mb_frame_rate(const MBEmu* emu);
unsigned mb_audio_rate(const MBEmu* emu);

void mb_set_keys(MBEmu* emu, uint32_t keys);
void mb_run_frame(MBEmu* emu);
/// Reads up to maxFrames stereo frames (interleaved int16) produced so far
size_t mb_read_audio(MBEmu* emu, int16_t* out, size_t maxFrames);

void mb_reset(MBEmu* emu);
bool mb_save_state(MBEmu* emu, const char* path);
bool mb_load_state(MBEmu* emu, const char* path);

/// Puts a raw e-Reader card (.raw dot-code data) in the reader; the e-Reader picks it up when it scans
bool mb_queue_card(MBEmu* emu, const void* data, size_t size);

/// Decodes the dot-code strip in an 8-bit grayscale image and writes it as a .raw card.
/// The image should be cropped to the strip, which may run horizontally or vertically.
bool mb_scan_card_image8(const uint8_t* pixels, unsigned width, unsigned height, unsigned stride, const char* outRawPath);

#ifdef __cplusplus
}
#endif

#endif
