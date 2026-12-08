// mGBA's e-Reader dot-code scanner only needs FFmpeg to resize a grayscale image.
// scripts/build_mgba.sh points the scanner at this function instead, so FFmpeg is not built.
#include <math.h>
#include <stdint.h>

// Matches the declaration patched into mGBA's ereader.c. Only 8-bit grayscale (mCOLOR_L8) is used.
void FFmpegScale(const void* input, int iwidth, int iheight, unsigned istride,
                 void* output, int owidth, int oheight, unsigned ostride,
                 int format, int quality);

static uint8_t sampleBilinear(const uint8_t* in, int w, int h, unsigned stride, double x, double y) {
    if (x < 0) {
        x = 0;
    }
    if (y < 0) {
        y = 0;
    }
    int x0 = (int) x;
    int y0 = (int) y;
    int x1 = x0 + 1 < w ? x0 + 1 : w - 1;
    int y1 = y0 + 1 < h ? y0 + 1 : h - 1;
    if (x0 >= w) {
        x0 = w - 1;
    }
    if (y0 >= h) {
        y0 = h - 1;
    }
    double fx = x - x0;
    double fy = y - y0;
    double top = in[y0 * stride + x0] * (1 - fx) + in[y0 * stride + x1] * fx;
    double bottom = in[y1 * stride + x0] * (1 - fx) + in[y1 * stride + x1] * fx;
    return (uint8_t) lround(top * (1 - fy) + bottom * fy);
}

void FFmpegScale(const void* input, int iwidth, int iheight, unsigned istride,
                 void* output, int owidth, int oheight, unsigned ostride,
                 int format, int quality) {
    (void) format;
    (void) quality;
    const uint8_t* in = input;
    uint8_t* out = output;
    double sx = (double) iwidth / owidth;
    double sy = (double) iheight / oheight;
    for (int y = 0; y < oheight; ++y) {
        double top = y * sy;
        double bottom = (y + 1) * sy;
        for (int x = 0; x < owidth; ++x) {
            double left = x * sx;
            double right = (x + 1) * sx;
            if (sx <= 1 && sy <= 1) {
                // enlarging: interpolate around the pixel centre
                out[y * ostride + x] = sampleBilinear(in, iwidth, iheight, istride, (left + right) / 2 - 0.5, (top + bottom) / 2 - 0.5);
                continue;
            }
            // shrinking: average the source area this pixel covers, weighting partial pixels
            double sum = 0;
            double area = 0;
            int ys = (int) floor(top);
            int ye = (int) ceil(bottom);
            int xs = (int) floor(left);
            int xe = (int) ceil(right);
            if (ye > iheight) {
                ye = iheight;
            }
            if (xe > iwidth) {
                xe = iwidth;
            }
            for (int py = ys; py < ye; ++py) {
                double wy = fmin(bottom, py + 1) - fmax(top, py);
                if (wy <= 0) {
                    continue;
                }
                const uint8_t* row = &in[py * istride];
                for (int px = xs; px < xe; ++px) {
                    double wx = fmin(right, px + 1) - fmax(left, px);
                    if (wx <= 0) {
                        continue;
                    }
                    sum += row[px] * wx * wy;
                    area += wx * wy;
                }
            }
            out[y * ostride + x] = area > 0 ? (uint8_t) lround(sum / area) : 0;
        }
    }
}
