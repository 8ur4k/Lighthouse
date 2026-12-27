// Sound to and from the real devices of this Mac, for PharOS Connect. In C because Core Audio calls it on a thread that
// must never wait.
#ifndef LIGHTHOUSE_FLOW_H
#define LIGHTHOUSE_FLOW_H
#include <CoreAudio/CoreAudio.h>
#include <dispatch/dispatch.h>
#include "Loud.h"

/// Bytes of one block of sound; every packet carries two, the newer one first.
enum { FlowBlockBytes = 640, FlowSkippedBlocks = 300 };

typedef struct Playback Playback;
/// Plays what is fed on this device. NULL: the device does not play.
Playback *_Nullable playback_start(AudioDeviceID device);
void playback_feed(Playback *_Nonnull p, uint64_t number, const void *_Nonnull blocks);
void playback_stop(Playback *_Nonnull p);

typedef struct Capture Capture;
/// Gives two blocks at a time of what this device hears.
Capture *_Nullable capture_start(AudioDeviceID device, dispatch_queue_t _Nonnull queue, void (^_Nonnull heard)(const void *_Nonnull blocks));
/// On the same queue.
void capture_stop(Capture *_Nonnull c);
#endif
