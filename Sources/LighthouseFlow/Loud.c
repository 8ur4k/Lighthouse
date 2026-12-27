#include "Loud.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/// A limiter that looks 5 ms ahead. It turns the whole sound down before a peak arrives and slowly up again after it, so
/// the shape of the wave stays as it was; cutting or bending the peaks would be heard as crackling.
enum { AHEAD = 1024, PIECE = 512 };
static const float CEILING = 0.98f;
typedef struct {
    int ahead;                                  // frames, at most AHEAD
    float up;                                   // how much of the way back it goes in a frame
    float late[AHEAD][2], held[AHEAD];
    // the lowest gain of the last frames: a queue whose values only grow
    float low[AHEAD]; uint64_t when[AHEAD]; uint64_t first, last;
    uint64_t at;
    float gain;
    double sum;
} Limiter;

static void limiter_reset(Limiter *l, double rate) {
    memset(l, 0, sizeof *l);
    l->ahead = rate * 0.005;
    l->ahead = l->ahead < 16 ? 16 : l->ahead > AHEAD ? AHEAD : l->ahead;
    l->up = 1 - expf(-1 / (0.15f * (float)rate));
    l->gain = 1;
    for (int i = 0; i < l->ahead; i++) l->held[i] = 1;
    l->sum = l->ahead;
}
static void limiter_run(Limiter *l, float (*x)[2], int n) {
    for (int f = 0; f < n; f++, l->at++) {
        const int place = l->at % l->ahead;
        const float a = fabsf(x[f][0]), b = fabsf(x[f][1]), peak = a > b ? a : b, need = peak > CEILING ? CEILING / peak : 1;
        while (l->last != l->first && l->low[(l->last - 1) % AHEAD] >= need) l->last--;
        l->low[l->last % AHEAD] = need; l->when[l->last % AHEAD] = l->at; l->last++;
        if (l->when[l->first % AHEAD] + l->ahead <= l->at) l->first++;
        const float low = l->low[l->first % AHEAD], back = l->gain + (1 - l->gain) * l->up;
        l->gain = low < back ? low : back;
        // The mean of the last gains arrives at the lowest one exactly when the peak comes out.
        l->sum += (double)l->gain - l->held[place];
        l->held[place] = l->gain;
        const float g = l->sum / l->ahead;
        // What comes out is the oldest frame still under all gains in the mean.
        const int old = (place + 1) % l->ahead;
        l->late[place][0] = x[f][0]; l->late[place][1] = x[f][1];
        for (int k = 0; k < 2; k++) { const float y = l->late[old][k] * g; x[f][k] = y > 1 ? 1 : y < -1 ? -1 : y; }
    }
}

struct Blend {
    int taps, channels;
    struct { int first, channels; _Atomic float gain, peak; float now; } tap[BlendTaps];
    double rate;
    Limiter limiter;
    float mix[PIECE][2];
};
Blend *blend_create(int taps, const int *channels, double rate) {
    Blend *b = taps > 0 && taps <= BlendTaps ? calloc(1, sizeof *b) : NULL;
    if (!b) return NULL;
    b->taps = taps; b->rate = rate;
    for (int i = 0; i < taps; i++) {
        b->tap[i].first = b->channels; b->tap[i].channels = channels[i] < 1 ? 1 : channels[i];
        b->channels += b->tap[i].channels;
    }
    limiter_reset(&b->limiter, rate);
    return b;
}
void blend_free(Blend *b) { free(b); }
void blend_gain(Blend *b, int tap, float gain) { atomic_store(&b->tap[tap].gain, gain); }
float blend_peak(Blend *b, int tap) { return atomic_exchange(&b->tap[tap].peak, 0); }
void blend_reset(Blend *b) {
    limiter_reset(&b->limiter, b->rate);
    for (int i = 0; i < b->taps; i++) { b->tap[i].now = atomic_load(&b->tap[i].gain); atomic_store(&b->tap[i].peak, 0); }
}

/// Every buffer holds its channels side by side (one for streams that are not interleaved).
typedef struct { float *at; int step, frames; } Lane;
static Lane lane(const AudioBufferList *l, int channel) {
    for (UInt32 i = 0; i < l->mNumberBuffers; i++) {
        const int n = l->mBuffers[i].mNumberChannels;
        if (channel < n) return (Lane){l->mBuffers[i].mData ? (float *)l->mBuffers[i].mData + channel : NULL, n, n ? l->mBuffers[i].mDataByteSize / (4 * n) : 0};
        channel -= n;
    }
    return (Lane){NULL, 0, 0};
}
static int count(const AudioBufferList *l) { int n = 0; for (UInt32 i = 0; i < l->mNumberBuffers; i++) n += l->mBuffers[i].mNumberChannels; return n; }

OSStatus blend_io(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *at, AudioBufferList *out, const AudioTimeStamp *when, void *blend) {
    (void)device; (void)now; (void)at; (void)when;
    Blend *b = blend;
    for (UInt32 i = 0; i < out->mNumberBuffers; i++) if (out->mBuffers[i].mData) memset(out->mBuffers[i].mData, 0, out->mBuffers[i].mDataByteSize);
    const Lane left = lane(out, 0), right = lane(out, 1);
    // The device's own microphones come before the taps.
    const int before = count(in) - b->channels;
    if (!left.at || before < 0) return 0;
    struct { Lane side[2]; float step; } from[BlendTaps];
    for (int i = 0; i < b->taps; i++) {
        from[i].side[0] = lane(in, before + b->tap[i].first);
        from[i].side[1] = b->tap[i].channels > 1 ? lane(in, before + b->tap[i].first + 1) : from[i].side[0];
        from[i].step = (atomic_load(&b->tap[i].gain) - b->tap[i].now) / left.frames;
    }
    for (int done = 0; done < left.frames;) {
        const int n = left.frames - done < PIECE ? left.frames - done : PIECE;
        memset(b->mix, 0, n * sizeof *b->mix);
        for (int i = 0; i < b->taps; i++) {
            const Lane l = from[i].side[0], r = from[i].side[1];
            const int most = l.at && r.at ? (l.frames - done < n ? l.frames - done : n) : 0;
            float peak = 0;
            for (int f = 0; f < n; f++) {
                b->tap[i].now += from[i].step;
                if (f >= most) continue;
                const float x = l.at[(done + f) * l.step] * b->tap[i].now, y = r.at[(done + f) * r.step] * b->tap[i].now;
                b->mix[f][0] += x; b->mix[f][1] += y;
                peak = fmaxf(peak, fmaxf(fabsf(x), fabsf(y)));
            }
            if (peak > atomic_load(&b->tap[i].peak)) atomic_store(&b->tap[i].peak, peak);
        }
        limiter_run(&b->limiter, b->mix, n);
        for (int f = 0; f < n; f++) {
            if (right.at) { left.at[(done + f) * left.step] = b->mix[f][0]; right.at[(done + f) * right.step] = b->mix[f][1]; }
            else left.at[(done + f) * left.step] = (b->mix[f][0] + b->mix[f][1]) / 2;
        }
        done += n;
    }
    for (int i = 0; i < b->taps; i++) b->tap[i].now = atomic_load(&b->tap[i].gain);
    return 0;
}
