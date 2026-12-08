#include "MGBABridge.h"

// Must come first: the exact feature switches libmgba was built with (see scripts/build_mgba.sh)
#include <mgba/duo-defines.h>
#include <mgba/flags.h>
#include <mgba/core/config.h>
#include <mgba/core/core.h>
#include <mgba/core/interface.h>
#include <mgba/core/serialize.h>
#include <mgba/gba/interface.h>
#include <mgba-util/audio-buffer.h>
#include <mgba-util/vfs.h>

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct MBEmu {
    struct mCore* core;
    mColor* video;
    unsigned width;
    unsigned height;
    bool ereader;
};

#include <stdarg.h>
#include <unistd.h>

static FILE* mbLogFile;

void mb_log_open(const char* path) {
    if (mbLogFile) {
        fclose(mbLogFile);
    }
    mbLogFile = fopen(path, "a");
}

static void mb_logf(const char* format, ...) {
    char line[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    fprintf(stderr, "DuoAdvance: %s\n", line);
    fflush(stderr);
    if (mbLogFile) {
        fprintf(mbLogFile, "%s\n", line);
        fflush(mbLogFile);
        fsync(fileno(mbLogFile));
    }
}

void mb_log(const char* message) {
    mb_logf("%s", message);
}

#define MBLOG(...) mb_logf(__VA_ARGS__)

MBEmu* mb_create(const char* romPath, const char* savePath, const char* biosPath) {
    MBLOG("create rom=%s save=%s bios=%s", romPath, savePath ? savePath : "-", biosPath ? biosPath : "-");
    struct mCore* core = mCoreFind(romPath);
    if (!core) {
        MBLOG("no core accepts this file");
        return NULL;
    }
    MBLOG("core found, platform %d", (int) core->platform(core));
    if (!core->init(core)) {
        MBLOG("core init failed");
        free(core);
        return NULL;
    }
    mCoreInitConfig(core, NULL);
    MBLOG("core init done");

    MBEmu* emu = calloc(1, sizeof(*emu));
    emu->core = core;
    // Allocate for the largest size the core can show (the GB core with a Super Game Boy border is 256x224)
    core->baseVideoSize(core, &emu->width, &emu->height);
    emu->video = calloc((size_t) emu->width * emu->height, sizeof(mColor));
    core->setVideoBuffer(core, emu->video, emu->width);
    core->setAudioBufferSize(core, 4096);
    MBLOG("video %ux%u", emu->width, emu->height);

    if (!mCoreLoadFile(core, romPath)) {
        MBLOG("ROM load failed");
        mb_destroy(emu);
        return NULL;
    }
    MBLOG("ROM loaded");
    if (savePath) {
        struct VFile* save = VFileOpen(savePath, O_CREAT | O_RDWR);
        MBLOG("save file %s", save ? "opened" : "could not be opened");
        if (save && !core->loadSave(core, save)) {
            MBLOG("save load failed");
            save->close(save);
        }
    }
    if (biosPath && core->platform(core) == mPLATFORM_GBA) {
        struct VFile* bios = VFileOpen(biosPath, O_RDONLY);
        if (bios && !core->loadBIOS(core, bios, 0)) {
            bios->close(bios);
        }
    }

    MBLOG("save/bios loaded");
    mCoreConfigSetDefaultValue(&core->config, "idleOptimization", "detect");
    // The core's volume option starts at 0 (mute); mGBA's own frontends set it to full (0x100)
    mCoreConfigSetDefaultIntValue(&core->config, "volume", 0x100);
    mCoreConfigSetDefaultValue(&core->config, "useBios", biosPath ? "1" : "0");
    mCoreLoadConfig(core);
    MBLOG("config loaded, resetting");
    core->reset(core);

    MBLOG("reset done");
    struct mGameInfo info;
    memset(&info, 0, sizeof(info));
    core->getGameInfo(core, &info);
    emu->ereader = core->platform(core) == mPLATFORM_GBA && (strncmp(info.code, "PSA", 3) == 0 || strncmp(info.code, "PEAJ", 4) == 0);
    return emu;
}

void mb_destroy(MBEmu* emu) {
    if (!emu) {
        return;
    }
    if (emu->core) {
        mCoreConfigDeinit(&emu->core->config);
        // deinit writes back and closes the save file
        emu->core->deinit(emu->core);
    }
    free(emu->video);
    free(emu);
}

int mb_platform(const MBEmu* emu) {
    return emu->core->platform(emu->core) == mPLATFORM_GBA ? MB_PLATFORM_GBA : MB_PLATFORM_GB;
}

bool mb_is_ereader(const MBEmu* emu) {
    return emu->ereader;
}

void mb_video_size(const MBEmu* emu, unsigned* width, unsigned* height) {
    emu->core->currentVideoSize(emu->core, width, height);
}

const uint32_t* mb_video_buffer(const MBEmu* emu) {
    return (const uint32_t*) emu->video;
}

unsigned mb_video_stride(const MBEmu* emu) {
    return emu->width;
}

double mb_frame_rate(const MBEmu* emu) {
    int32_t cycles = emu->core->frameCycles(emu->core);
    if (cycles <= 0) {
        return 60.0;
    }
    return (double) emu->core->frequency(emu->core) / cycles;
}

unsigned mb_audio_rate(const MBEmu* emu) {
    return emu->core->audioSampleRate(emu->core);
}

void mb_set_keys(MBEmu* emu, uint32_t keys) {
    emu->core->setKeys(emu->core, keys);
}

void mb_run_frame(MBEmu* emu) {
    emu->core->runFrame(emu->core);
}

size_t mb_read_audio(MBEmu* emu, int16_t* out, size_t maxFrames) {
    struct mAudioBuffer* buffer = emu->core->getAudioBuffer(emu->core);
    if (!buffer) {
        return 0;
    }
    return mAudioBufferRead(buffer, out, maxFrames);
}

void mb_reset(MBEmu* emu) {
    emu->core->reset(emu->core);
}

bool mb_save_state(MBEmu* emu, const char* path) {
    struct VFile* vf = VFileOpen(path, O_CREAT | O_TRUNC | O_RDWR);
    if (!vf) {
        return false;
    }
    bool ok = mCoreSaveStateNamed(emu->core, vf, SAVESTATE_RTC | SAVESTATE_METADATA);
    vf->close(vf);
    return ok;
}

bool mb_load_state(MBEmu* emu, const char* path) {
    struct VFile* vf = VFileOpen(path, O_RDONLY);
    if (!vf) {
        return false;
    }
    bool ok = mCoreLoadStateNamed(emu->core, vf, SAVESTATE_RTC);
    vf->close(vf);
    return ok;
}

bool mb_queue_card(MBEmu* emu, const void* data, size_t size) {
    if (!emu->ereader || !data || !size) {
        return false;
    }
    GBACartEReaderQueueCard(emu->core->board, data, size);
    return true;
}

bool mb_scan_card_image8(const uint8_t* pixels, unsigned width, unsigned height, unsigned stride, const char* outRawPath) {
    struct EReaderScan* scan = EReaderScanLoadImage8(pixels, width, height, stride);
    if (!scan) {
        return false;
    }
    bool ok = EReaderScanCard(scan) && EReaderScanSaveRaw(scan, outRawPath, false);
    EReaderScanDestroy(scan);
    return ok;
}
