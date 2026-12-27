// Makes sound louder without distorting it, for the Sound Mixer. In C because Core Audio calls it on a thread that must
// never wait.
#ifndef LIGHTHOUSE_LOUD_H
#define LIGHTHOUSE_LOUD_H
#include <CoreAudio/CoreAudio.h>

enum { BlendTaps = 32 };

typedef struct Blend Blend;
/// Mixes taps of an aggregate device (its last input channels, in this order) into its output: each tap at its own
/// level, everything through one limiter. NULL: no memory.
Blend *_Nullable blend_create(int taps, const int *_Nonnull channels, double rate);
void blend_free(Blend *_Nonnull b);
void blend_gain(Blend *_Nonnull b, int tap, float gain);
/// Highest level of a tap since the last call, at its gain.
float blend_peak(Blend *_Nonnull b, int tap);
/// Before the device starts: begin at the chosen gains, without an old rest of sound.
void blend_reset(Blend *_Nonnull b);
OSStatus blend_io(AudioObjectID device, const AudioTimeStamp *_Nonnull now, const AudioBufferList *_Nonnull in, const AudioTimeStamp *_Nonnull at,
                  AudioBufferList *_Nonnull out, const AudioTimeStamp *_Nonnull when, void *_Nullable blend);

#endif
