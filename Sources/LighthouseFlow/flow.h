/* Sound that comes over the network, played evenly. The same file is in Lighthouse (Sources/LighthouseFlow).
 *
 * It travels in blocks of 160 frames (3.3 ms), 48000 a second, two channels, 16 bits. Every block has a number that only
 * grows and comes twice, the second time together with the next one, so a single lost packet is not heard. A sender that
 * begins again leaves out FLOW_SKIP numbers.
 *
 * One thread writes what arrives, another reads what is to be played; neither ever waits. The clocks of two computers
 * never run alike, and a network is now quicker, now slower. The writer therefore notes how early the earliest blocks
 * come and how much later the latest ones, the reader how much too early it is sometimes asked itself; it stays just behind
 * all this and plays up to 0.4% faster or slower to keep it so. */
#ifndef FLOW_H
#define FLOW_H
#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

enum { FLOW_BLOCK = 160, FLOW_BLOCKS = 256, FLOW_FRAMES = FLOW_BLOCK * FLOW_BLOCKS, FLOW_SKIP = 300, FLOW_TAPS = 32, FLOW_PHASES = 256,
       FLOW_BYTES = FLOW_BLOCK * 4, FLOW_MARGIN = 96, FLOW_MOST = 9600, FLOW_FADE = 48,
       FLOW_LISTEN = 2400 };

typedef struct {
    int16_t ring[FLOW_FRAMES][2];
    _Atomic uint64_t number[FLOW_BLOCKS];       /* which block lies there, one more than its number */
    _Atomic int64_t lead, late;                 /* frames: the earliest blocks, against our clock; the latest ones after them */
    _Atomic int alive;                          /* grows with every beginning; 0: nothing has come yet */
    /* the writer's */
    int64_t leads[2], lates[4], heard, turned, slow;
    /* the reader's */
    double at, error, pace, early;      /* pace: what was read, against our clock */
    int64_t read, begun;
    float gain;
    int seen;
} Flow;

static float flow_filter[FLOW_PHASES + 1][FLOW_TAPS];
/* once, before anything else */
static inline void flow_prepare(void) {
    for (int p = 0; p <= FLOW_PHASES; p++) {
        double sum = 0, tap[FLOW_TAPS];
        for (int i = 0; i < FLOW_TAPS; i++) {
            const double x = i - (FLOW_TAPS / 2 - 1) - (double)p / FLOW_PHASES, w = x / (FLOW_TAPS / 2);
            const double window = fabs(w) < 1 ? 0.42 + 0.5 * cos(M_PI * w) + 0.08 * cos(2 * M_PI * w) : 0;
            sum += tap[i] = window * (fabs(x) < 1e-9 ? 1 : sin(M_PI * x) / (M_PI * x));
        }
        for (int i = 0; i < FLOW_TAPS; i++) flow_filter[p][i] = tap[i] / sum;
    }
}
static inline int64_t flow_frames(int64_t ns) { return ns / 125000 * 6 + ns % 125000 * 6 / 125000; }
static inline int64_t flow_max(int64_t a, int64_t b) { return a > b ? a : b; }

static inline void flow_put(Flow *f, uint64_t number, const uint8_t *data) {
    _Atomic uint64_t *const mark = &f->number[number % FLOW_BLOCKS];
    if (atomic_load_explicit(mark, memory_order_relaxed) >= number + 1) return;
    int16_t *to = f->ring[number % FLOW_BLOCKS * FLOW_BLOCK];
    atomic_store_explicit(mark, 0, memory_order_release);
    atomic_thread_fence(memory_order_seq_cst);
    for (int i = 0; i < FLOW_BLOCK * 2; i++) to[i] = (int16_t)(data[2 * i] | data[2 * i + 1] << 8);
    atomic_store_explicit(mark, number + 1, memory_order_release);
}
/* a packet has come: the block with this number, then the one before it. ns: a clock that never jumps */
static inline void flow_write(Flow *f, uint64_t number, const uint8_t *data, int64_t ns) {
    const int64_t now = flow_frames(ns), lead = (int64_t)(number + 1) * FLOW_BLOCK - now;
    const int64_t best = flow_max(f->leads[0], f->leads[1]);
    if (!atomic_load_explicit(&f->alive, memory_order_relaxed) || now - f->heard > 24000 || lead > best + FLOW_SKIP * FLOW_BLOCK / 2 || lead < best - 48000) {
        f->leads[0] = f->leads[1] = lead;
        for (int i = 0; i < 4; i++) f->lates[i] = 480;          /* until it is known better */
        f->turned = f->slow = now;
        for (int i = 0; i < FLOW_BLOCKS; i++) atomic_store_explicit(&f->number[i], 0, memory_order_relaxed);        /* the numbers may be smaller now */
        atomic_store_explicit(&f->lead, lead, memory_order_relaxed); atomic_store_explicit(&f->late, 480, memory_order_relaxed);
        atomic_fetch_add_explicit(&f->alive, 1, memory_order_release);
    }
    f->heard = now;
    flow_put(f, number, data);
    if (number) flow_put(f, number - 1, data + FLOW_BYTES);
    if (now - f->turned > 96000) { f->leads[1] = f->leads[0]; f->leads[0] = lead; f->turned = now; }
    if (now - f->slow > 240000) { memmove(f->lates + 1, f->lates, sizeof f->lates - sizeof *f->lates); f->lates[0] = 0; f->slow = now; }
    f->leads[0] = flow_max(f->leads[0], lead);
    const int64_t first = flow_max(f->leads[0], f->leads[1]);
    f->lates[0] = flow_max(f->lates[0], first - lead);
    int64_t late = 0;
    for (int i = 0; i < 4; i++) late = flow_max(late, f->lates[i]);
    atomic_store_explicit(&f->lead, first, memory_order_relaxed); atomic_store_explicit(&f->late, late < FLOW_MOST ? late : FLOW_MOST, memory_order_relaxed);
}
static inline int flow_has(const Flow *f, uint64_t number) { return atomic_load_explicit(&f->number[number % FLOW_BLOCKS], memory_order_acquire) == number + 1; }
/* how long after its arrival the earliest sound is played, in frames, when n frames are read at a time */
static inline int64_t flow_delay(const Flow *f, int n) { return atomic_load_explicit(&f->late, memory_order_relaxed) + FLOW_MARGIN + FLOW_BLOCK + FLOW_TAPS / 2 + FLOW_FADE + n; }
/* the next n frames, two channels side by side */
static inline void flow_read(Flow *f, float *out, int n, int64_t ns) {
    const int alive = atomic_load_explicit(&f->alive, memory_order_acquire);
    if (!alive) { memset(out, 0, n * 2 * sizeof *out); return; }
    const double part = n < 24000 ? n / 24000.0 : 1, pace = f->read - flow_frames(ns);
    if (alive != f->seen || fabs(pace - f->pace) > 4800) { f->pace = pace; f->early = 0; }
    f->pace += (pace - f->pace) * part;
    f->read += n;
    f->early = fmax(pace - f->pace, f->early * (1 - part / 40));
    const double due = flow_frames(ns) + atomic_load_explicit(&f->lead, memory_order_relaxed) - flow_delay(f, n) - f->early;
    if (alive != f->seen) { f->seen = alive; f->begun = f->read; f->at = due; }
    if (f->read - f->begun < FLOW_LISTEN) f->at = -FLOW_FRAMES;         /* how evenly it comes has to be heard first */
    /* too far away, or nothing left to play: straight to where it should be, nobody hears that now */
    else if (fabs(due - f->at) > 4800 || (f->gain == 0 && due < f->at)) { f->at = due; f->error = 0; f->gain = 0; }
    f->error += (due - f->at - f->error) * part;
    double pull = f->error / 96000;
    pull = pull > 0.004 ? 0.004 : pull < -0.004 ? -0.004 : pull;
    uint64_t next = UINT64_MAX, last = UINT64_MAX;
    int here = 0;
    for (int i = 0; i < n; i++, f->at += 1 + pull) {
        const int64_t at = (int64_t)floor(f->at);
        if (at < FLOW_TAPS) { out[2 * i] = out[2 * i + 1] = 0; continue; }
        /* what is missing is faded out and in; that is known a little ahead */
        const uint64_t ahead = (at + FLOW_TAPS / 2 + FLOW_FADE) / FLOW_BLOCK, behind = (at - FLOW_TAPS / 2) / FLOW_BLOCK;
        if (ahead != next || behind != last) { here = flow_has(f, ahead) && flow_has(f, behind); next = ahead; last = behind; }
        f->gain += here ? 1.0f / FLOW_FADE : -1.0f / FLOW_FADE;
        f->gain = f->gain > 1 ? 1 : f->gain < 0 ? 0 : f->gain;
        const double place = (f->at - at) * FLOW_PHASES;
        const int p = place;
        const float between = place - p, *a = flow_filter[p], *b = flow_filter[p + 1];
        float left = 0, right = 0;
        if (f->gain > 0) for (int t = 0; t < FLOW_TAPS; t++) {
            const int16_t *s = f->ring[(at - (FLOW_TAPS / 2 - 1) + t) % FLOW_FRAMES];
            const float w = a[t] + (b[t] - a[t]) * between;
            left += w * s[0]; right += w * s[1];
        }
        out[2 * i] = left * f->gain / 32768; out[2 * i + 1] = right * f->gain / 32768;
    }
}
#endif
