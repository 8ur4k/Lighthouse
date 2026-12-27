#include "LighthouseFlow.h"
#include "flow.h"
#include <AudioToolbox/AudioToolbox.h>
#include <Block.h>
#include <stdlib.h>
#include <time.h>

_Static_assert(FlowBlockBytes == FLOW_BYTES && FlowSkippedBlocks == FLOW_SKIP, "the same as in flow.h");
enum { RATE = 48000, QUEUE = 64, MOST = 4096 };

static int64_t ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static AudioStreamBasicDescription form(double rate) {
    return (AudioStreamBasicDescription){.mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32};
}
#define SET(unit, what, scope, element, value) AudioUnitSetProperty(unit, what, scope, element, &(value), sizeof(value))
/// Core Audio's unit for one real device; input: hears it, else plays on it.
static AudioUnit open_unit(AudioDeviceID device, UInt32 input) {
    const AudioComponentDescription d = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioUnit unit = NULL;
    const UInt32 output = !input, frames = 256;
    if (AudioComponentInstanceNew(AudioComponentFindNext(NULL, &d), &unit)) return NULL;
    SET(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, input);
    SET(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, output);
    if (SET(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)) { AudioComponentInstanceDispose(unit); return NULL; }
    SET(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, frames);
    return unit;
}
static void close_unit(AudioUnit unit) { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit); }

struct Playback { AudioUnit unit; Flow flow; };
static OSStatus play(void *with, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *at, UInt32 bus, UInt32 n, AudioBufferList *to) {
    (void)flags; (void)at; (void)bus;
    flow_read(&((Playback *)with)->flow, to->mBuffers[0].mData, n, ns());
    return 0;
}
static void prepare(void *nothing) { (void)nothing; flow_prepare(); }
Playback *playback_start(AudioDeviceID device) {
    static dispatch_once_t once;
    dispatch_once_f(&once, NULL, prepare);
    Playback *p = calloc(1, sizeof *p);
    const AudioStreamBasicDescription f = form(RATE);
    const AURenderCallbackStruct call = {play, p};
    if (!(p->unit = open_unit(device, 0))) { free(p); return NULL; }
    if (SET(p->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, f) || SET(p->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, call)
        || AudioUnitInitialize(p->unit) || AudioOutputUnitStart(p->unit)) { playback_stop(p); return NULL; }
    return p;
}
void playback_feed(Playback *p, uint64_t number, const void *blocks) { flow_write(&p->flow, number, blocks, ns()); }
void playback_stop(Playback *p) { close_unit(p->unit); free(p); }

struct Capture {
    AudioUnit unit;
    AudioConverterRef converter;                // to 48000 a second; NULL: it is that already
    dispatch_source_t bell;
    void (^heard)(const void *);
    float in[MOST][2], out[MOST][2];
    UInt32 waiting;                             // frames for the converter
    uint8_t block[2][FLOW_BYTES], queue[QUEUE][2 * FLOW_BYTES];
    int filled;
    atomic_uint first, last;
};
static OSStatus hand(AudioConverterRef c, UInt32 *n, AudioBufferList *to, AudioStreamPacketDescription **d, void *with) {
    (void)c; (void)d;
    Capture *s = with;
    *n = s->waiting; s->waiting = 0;
    to->mBuffers[0] = (AudioBuffer){2, *n * 8, s->in};
    return *n ? 0 : 1;                          // nothing more for now
}
static OSStatus hear(void *with, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *at, UInt32 bus, UInt32 n, AudioBufferList *none) {
    (void)none;
    Capture *s = with;
    AudioBufferList list = {1, {{2, n * 8, s->in}}};
    const float *from = s->in[0];
    if (n > MOST) return 0;
    const OSStatus e = AudioUnitRender(s->unit, flags, at, bus, n, &list);
    if (e) return e;
    if (s->converter) {
        AudioBufferList out = {1, {{2, sizeof s->out, s->out}}};
        s->waiting = n; n = MOST; from = s->out[0];
        AudioConverterFillComplexBuffer(s->converter, hand, s, &n, &out, NULL);
    }
    int ready = 0;
    for (UInt32 i = 0; i < 2 * n; i++) {
        const float x = from[i] * 32767;
        const int16_t y = lrintf(x > 32767 ? 32767 : x < -32767 ? -32767 : x);
        s->block[0][s->filled++] = y; s->block[0][s->filled++] = y >> 8;
        if (s->filled < FLOW_BYTES) continue;
        s->filled = 0;
        if (atomic_load(&s->last) - atomic_load(&s->first) < QUEUE) { memcpy(s->queue[atomic_load(&s->last) % QUEUE], s->block, sizeof s->block); atomic_fetch_add(&s->last, 1); ready = 1; }
        memcpy(s->block[1], s->block[0], FLOW_BYTES);
    }
    if (ready) dispatch_source_merge_data(s->bell, 1);
    return 0;
}
Capture *capture_start(AudioDeviceID device, dispatch_queue_t queue, void (^heard)(const void *)) {
    Capture *c = calloc(1, sizeof *c);
    AudioStreamBasicDescription its = {0};
    UInt32 size = sizeof its;
    if (!(c->unit = open_unit(device, 1))) { free(c); return NULL; }
    c->heard = Block_copy(heard);
    c->bell = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, queue);
    dispatch_source_set_event_handler(c->bell, ^{ for (; atomic_load(&c->first) != atomic_load(&c->last); atomic_fetch_add(&c->first, 1)) c->heard(c->queue[atomic_load(&c->first) % QUEUE]); });
    dispatch_source_set_cancel_handler(c->bell, ^{ if (c->converter) AudioConverterDispose(c->converter); Block_release(c->heard); free(c); });
    dispatch_resume(c->bell);
    AudioUnitGetProperty(c->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &its, &size);
    const AudioStreamBasicDescription f = form(its.mSampleRate), wanted = form(RATE);
    const AURenderCallbackStruct call = {hear, c};
    const SInt32 both[2] = {0, its.mChannelsPerFrame > 1};      // one microphone is heard on both sides
    if (SET(c->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, f) || SET(c->unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, both)
        || (f.mSampleRate != RATE && AudioConverterNew(&f, &wanted, &c->converter)) || SET(c->unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, call)
        || AudioUnitInitialize(c->unit) || AudioOutputUnitStart(c->unit)) { capture_stop(c); return NULL; }
    return c;
}
void capture_stop(Capture *c) { close_unit(c->unit); dispatch_source_cancel(c->bell); dispatch_release(c->bell); }
