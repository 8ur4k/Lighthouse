// Lighthouse Connect Audio: the loudspeakers and microphones of linked computers as devices of this Mac (AudioServerPlugIn,
// loaded by Core Audio from /Library/Audio/Plug-Ins/HAL). Not a SwiftPM target: scripts/build.sh compiles it into a bundle.
//
// It decides nothing. The service "Lighthouse Connect" writes a number into the property 'port' of the plug-in, whose
// low 16 bits are a port of 127.0.0.1; the driver calls there, says the number, and hears which devices to show. What apps play goes over that connection, what the
// other computers' microphones hear comes over it. When it ends, because the service ended or crashed, every device is gone
// at once and macOS moves the apps back to real ones: no sound can stay lost in here.
//
// On the connection: length (2 bytes, little endian), what (1 byte), and
//   DEVICES  service → driver  text, a line for each: slot TAB id TAB name of the loudspeaker TAB name of the microphone
//   VOICE    service → driver  slot (1), number (8), two blocks of sound (see flow.h): from the microphone over there
//   USED     driver → service  slot (1), loudspeaker (1), microphone (1): whether an app uses them now
//   SOUND    driver → service  slot (1), number (8), two blocks: for the loudspeaker over there
#include <CoreAudio/AudioServerPlugIn.h>
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "../Sources/LighthouseFlow/flow.h"

enum { DEVICES = 1, VOICE, USED, SOUND };
enum { SLOTS = 16, PERIOD = 16384, RATE = 48000, QUEUE = 64, FRAME = 1 + 8 + 2 * FLOW_BYTES };
// How long the way to the loudspeaker over there is, so that players can hold their picture back.
enum { AWAY = 2400 };
// The objects of a slot, after its first number.
enum { SPEAKER = 0, OUTPUT, VOLUME, MUTE, MICROPHONE, INPUT, EACH };
enum { FIRST = 16, PORT = 'port' };

typedef struct {
    char id[24], name[2][128];                  // loudspeaker, microphone; no name: not there
    atomic_int running[2];
    uint64_t anchor[2], periods[2];             // the clock of each device
    _Atomic float volume;
    atomic_int muted;
    float gain;
    Flow voice;
    // what apps play, cut into blocks: written by the thread of the sound, sent by ours
    uint8_t block[2][FLOW_BYTES], queue[QUEUE][FRAME];
    int filled;
    uint64_t number;
    atomic_uint in, out;
} Slot;

static AudioServerPlugInHostRef host;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;        // names and clocks; never held by the thread of the sound
static Slot slots[SLOTS];
static double ticks;                            // of the host in one frame
static atomic_int line = -1;                    // the connection
static dispatch_semaphore_t work;
static atomic_int told;                         // somebody has begun or ended

static int64_t ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// MARK: - The connection

static void changed(AudioObjectID object, AudioObjectPropertySelector what) {
    const AudioObjectPropertyAddress a = {what, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    host->PropertiesChanged(host, object, 1, &a);
}
static int all(int fd, void *data, size_t n, int out) {
    for (size_t done = 0; done < n;) {
        const ssize_t k = out ? send(fd, (char *)data + done, n - done, 0) : recv(fd, (char *)data + done, n - done, 0);
        if (k <= 0) { if (k < 0 && errno == EINTR) continue; return 0; }
        done += k;
    }
    return 1;
}
static void show(char *text) {
    char seen[SLOTS] = {0};
    pthread_mutex_lock(&lock);
    for (char *next, *row = text; row && *row; row = next) {
        if ((next = strchr(row, '\n'))) *next++ = 0;
        char *part[4];
        int n = 0;
        while (n < 4 && row) part[n++] = strsep(&row, "\t");
        const int i = atoi(part[0]);
        if (n < 4 || i < 0 || i >= SLOTS) continue;
        Slot *s = &slots[i];
        seen[i] = 1;
        strlcpy(s->id, part[1], sizeof s->id); strlcpy(s->name[0], part[2], sizeof s->name[0]); strlcpy(s->name[1], part[3], sizeof s->name[1]);
    }
    for (int i = 0; i < SLOTS; i++) if (!seen[i]) slots[i].name[0][0] = slots[i].name[1][0] = 0;
    pthread_mutex_unlock(&lock);
    changed(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList);
    changed(kAudioObjectPlugInObject, kAudioObjectPropertyOwnedObjects);
}
static void *hear(void *with) {
    const int fd = (int)(intptr_t)with;
    uint8_t data[65536];
    uint8_t head[3];
    while (all(fd, head, 3, 0)) {
        const size_t n = head[0] | head[1] << 8;
        if (!all(fd, data, n, 0)) break;
        data[n] = 0;
        if (head[2] == DEVICES) show((char *)data);
        if (head[2] == VOICE && n == FRAME && data[0] < SLOTS) {
            uint64_t number;
            memcpy(&number, data + 1, 8);
            flow_write(&slots[data[0]].voice, number, data + 9, ns());
        }
    }
    int mine = fd;
    if (atomic_compare_exchange_strong(&line, &mine, -1)) show("");
    close(fd);
    return NULL;
}
static void say(int what, void *data, size_t n) {
    const int fd = atomic_load(&line);
    uint8_t head[3] = {n, n >> 8, what};
    if (fd >= 0 && (!all(fd, head, 3, 1) || !all(fd, data, n, 1))) shutdown(fd, SHUT_RDWR);
}
static void *talk(void *nothing) {
    (void)nothing;
    for (;;) {
        dispatch_semaphore_wait(work, DISPATCH_TIME_FOREVER);
        if (atomic_exchange(&told, 0)) for (int i = 0; i < SLOTS; i++) say(USED, (uint8_t[]){i, atomic_load(&slots[i].running[0]) > 0, atomic_load(&slots[i].running[1]) > 0}, 3);
        for (int i = 0; i < SLOTS; i++) for (Slot *s = &slots[i]; atomic_load(&s->out) != atomic_load(&s->in); atomic_fetch_add(&s->out, 1)) say(SOUND, s->queue[atomic_load(&s->out) % QUEUE], FRAME);
    }
}
static void begin(int64_t ticket) {
    const struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons((uint16_t)ticket), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    const int fd = socket(AF_INET, SOCK_STREAM, 0);
    pthread_t t;
    if (fd < 0) return;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int)); setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &(int){1}, sizeof(int));
    if (connect(fd, (const void *)&a, sizeof a) || !all(fd, &ticket, sizeof ticket, 1)) { close(fd); return; }
    const int old = atomic_exchange(&line, fd);
    if (old >= 0) shutdown(old, SHUT_RDWR);
    pthread_create(&t, NULL, hear, (void *)(intptr_t)fd); pthread_detach(t);
    atomic_store(&told, 1); dispatch_semaphore_signal(work);
}

// MARK: - What is there

// Which slot and which of its objects; NULL if there is no such thing now.
static Slot *find(AudioObjectID o, int *part) {
    const int i = o < FIRST ? SLOTS : (int)(o - FIRST) / EACH;
    if (i >= SLOTS) return NULL;
    *part = (o - FIRST) % EACH;
    return &slots[i];
}
static AudioObjectID object(const Slot *s, int part) { return FIRST + (AudioObjectID)(s - slots) * EACH + part; }
static UInt32 devices(AudioObjectID *to, UInt32 most) {
    UInt32 n = 0;
    pthread_mutex_lock(&lock);
    for (int i = 0; i < SLOTS; i++) for (int k = 0; k < 2; k++) if (*slots[i].name[k]) { if (n < most) to[n] = object(&slots[i], k ? MICROPHONE : SPEAKER); n++; }
    pthread_mutex_unlock(&lock);
    return n < most ? n : most;
}
static CFStringRef text(const char *s) { CFStringRef t = CFStringCreateWithCString(NULL, s, kCFStringEncodingUTF8); return t ? t : CFSTR("?"); }
static CFStringRef uid(const Slot *s, int microphone) { return CFStringCreateWithFormat(NULL, NULL, CFSTR("io.lighthouse.connect.%s.%s"), s->id, microphone ? "microphone" : "speaker"); }

// Loudness = place of the slider squared, as Core Audio does it with 40 dB for each tenfold.
static Float32 to_db(Float32 v) { const Float32 db = v <= 0 ? -64 : 40 * log10f(v); return db < -64 ? -64 : db; }
static Float32 from_db(Float32 db) { return db <= -64 ? 0 : db >= 0 ? 1 : powf(10, db / 40); }

typedef struct { UInt32 n; union { UInt32 u[16]; Float32 f; Float64 d; CFTypeRef c; AudioValueRange r; AudioStreamBasicDescription a; AudioStreamRangedDescription ra; AudioServerPlugInCustomPropertyInfo i; AudioObjectID o[2 * SLOTS]; }; } Value;
#define U32(v) do { out->n = 4; out->u[0] = (v); return 0; } while (0)
#define CF(v) do { out->n = sizeof(CFTypeRef); out->c = (v); return 0; } while (0)
#define LIST(...) do { const AudioObjectID l_[] = {__VA_ARGS__}; out->n = sizeof l_; memcpy(out->o, l_, sizeof l_); return 0; } while (0)

static OSStatus get(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q, Value *out) {
    const AudioObjectPropertySelector what = a->mSelector;
    int part = 0;
    if (o == kAudioObjectPlugInObject) switch (what) {
        case kAudioObjectPropertyBaseClass: U32(kAudioObjectClassID);
        case kAudioObjectPropertyClass: U32(kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: U32(kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: CF(CFSTR("Lighthouse"));
        case kAudioPlugInPropertyResourceBundle: CF(CFSTR(""));
        case kAudioObjectPropertyOwnedObjects: case kAudioPlugInPropertyDeviceList: out->n = devices(out->o, 2 * SLOTS) * sizeof(AudioObjectID); return 0;
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            CFStringRef wanted = q && qn >= sizeof(CFStringRef) ? *(const CFStringRef *)q : NULL;
            AudioObjectID there[2 * SLOTS], found = kAudioObjectUnknown;
            const UInt32 n = devices(there, 2 * SLOTS);
            for (UInt32 i = 0; wanted && i < n; i++) {
                Slot *s = find(there[i], &part);
                CFStringRef u = uid(s, part == MICROPHONE);
                if (CFEqual(u, wanted)) found = there[i];
                CFRelease(u);
            }
            U32(found);
        }
        case kAudioObjectPropertyCustomPropertyInfoList:
            out->n = sizeof out->i; out->i = (AudioServerPlugInCustomPropertyInfo){PORT, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone};
            return 0;
        case PORT: { const int v = atomic_load(&line) >= 0; CF(CFNumberCreate(NULL, kCFNumberIntType, &v)); }
        default: return kAudioHardwareUnknownPropertyError;
    }
    Slot *s = find(o, &part);
    if (!s) return kAudioHardwareBadObjectError;
    const int microphone = part >= MICROPHONE;
    const AudioObjectID stream = object(s, microphone ? INPUT : OUTPUT);
    if (what == kAudioObjectPropertyBaseClass) U32(part == VOLUME ? kAudioLevelControlClassID : part == MUTE ? kAudioBooleanControlClassID : kAudioObjectClassID);
    if (part == SPEAKER || part == MICROPHONE) {
        const int ours = a->mScope == kAudioObjectPropertyScopeGlobal || a->mScope == (microphone ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput);
        switch (what) {
        case kAudioObjectPropertyClass: U32(kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: U32(kAudioObjectPlugInObject);
        case kAudioObjectPropertyName: { pthread_mutex_lock(&lock); CFStringRef t = text(s->name[microphone]); pthread_mutex_unlock(&lock); CF(t); }
        case kAudioObjectPropertyManufacturer: CF(CFSTR("Lighthouse"));
        case kAudioDevicePropertyDeviceUID: { pthread_mutex_lock(&lock); CFStringRef t = uid(s, microphone); pthread_mutex_unlock(&lock); CF(t); }
        case kAudioDevicePropertyModelUID: CF(CFSTR("io.lighthouse.connect.audio"));
        case kAudioDevicePropertyTransportType: U32(kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: U32(o);
        case kAudioDevicePropertyClockDomain: U32(0);
        case kAudioDevicePropertyDeviceIsAlive: U32(1);
        case kAudioDevicePropertyDeviceIsRunning: U32(atomic_load(&s->running[microphone]) > 0);
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: U32(ours);
        case kAudioDevicePropertyLatency: U32(ours ? AWAY : 0);
        case kAudioDevicePropertySafetyOffset: case kAudioDevicePropertyIsHidden: U32(0);
        case kAudioDevicePropertyZeroTimeStampPeriod: U32(PERIOD);
        case kAudioDevicePropertyClockIsStable: U32(1);
        case kAudioDevicePropertyNominalSampleRate: out->n = sizeof out->d; out->d = RATE; return 0;
        case kAudioDevicePropertyAvailableNominalSampleRates: out->n = sizeof out->r; out->r = (AudioValueRange){RATE, RATE}; return 0;
        case kAudioDevicePropertyPreferredChannelsForStereo: LIST(1, 2);
        case kAudioDevicePropertyStreams: if (!ours) { out->n = 0; return 0; } LIST(stream);
        case kAudioObjectPropertyControlList: if (microphone) { out->n = 0; return 0; } LIST(object(s, VOLUME), object(s, MUTE));
        case kAudioObjectPropertyOwnedObjects:
            if (!ours) { out->n = 0; return 0; }
            if (microphone) LIST(stream);
            LIST(stream, object(s, VOLUME), object(s, MUTE));
        }
    } else if (part == OUTPUT || part == INPUT) {
        const AudioStreamBasicDescription form = {.mSampleRate = RATE, .mFormatID = kAudioFormatLinearPCM,
            .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
            .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32};
        switch (what) {
        case kAudioObjectPropertyClass: U32(kAudioStreamClassID);
        case kAudioObjectPropertyOwner: U32(object(s, microphone ? MICROPHONE : SPEAKER));
        case kAudioObjectPropertyOwnedObjects: out->n = 0; return 0;
        case kAudioStreamPropertyIsActive: U32(1);
        case kAudioStreamPropertyDirection: U32(microphone);
        case kAudioStreamPropertyTerminalType: U32(microphone ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
        case kAudioStreamPropertyStartingChannel: U32(1);
        case kAudioStreamPropertyLatency: U32(0);
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat: out->n = sizeof out->a; out->a = form; return 0;
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            out->n = sizeof out->ra; out->ra = (AudioStreamRangedDescription){form, {RATE, RATE}}; return 0;
        }
    } else switch (what) {
        case kAudioObjectPropertyClass: U32(part == VOLUME ? kAudioVolumeControlClassID : kAudioMuteControlClassID);
        case kAudioObjectPropertyOwner: U32(object(s, SPEAKER));
        case kAudioObjectPropertyOwnedObjects: out->n = 0; return 0;
        case kAudioControlPropertyScope: U32(kAudioObjectPropertyScopeOutput);
        case kAudioControlPropertyElement: U32(kAudioObjectPropertyElementMain);
        case kAudioBooleanControlPropertyValue: if (part == MUTE) U32(atomic_load(&s->muted)); break;
        case kAudioLevelControlPropertyScalarValue: if (part == VOLUME) { out->n = 4; out->f = atomic_load(&s->volume); return 0; } break;
        case kAudioLevelControlPropertyDecibelValue: if (part == VOLUME) { out->n = 4; out->f = to_db(atomic_load(&s->volume)); return 0; } break;
        case kAudioLevelControlPropertyDecibelRange: if (part == VOLUME) { out->n = sizeof out->r; out->r = (AudioValueRange){-64, 0}; return 0; } break;
        // the question stands where the answer goes
        case kAudioLevelControlPropertyConvertScalarToDecibels: if (part == VOLUME) { out->n = 4; out->f = to_db(out->f); return 0; } break;
        case kAudioLevelControlPropertyConvertDecibelsToScalar: if (part == VOLUME) { out->n = 4; out->f = from_db(out->f); return 0; } break;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - The interface

#define DRIVER AudioServerPlugInDriverRef d
static OSStatus Length(DRIVER, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q, UInt32 *size) {
    (void)d; (void)p;
    Value v = {0};
    const OSStatus e = get(o, a, qn, q, &v);
    if (e) return e;
    // what was made for the answer
    const AudioObjectPropertySelector w = a->mSelector;
    if (w == kAudioObjectPropertyName || w == kAudioDevicePropertyDeviceUID || w == PORT) CFRelease(v.c);
    *size = v.n;
    return 0;
}
static OSStatus Get(DRIVER, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q, UInt32 room, UInt32 *size, void *data) {
    (void)d; (void)p;
    Value v = {0};
    if (room >= 4) memcpy(&v.f, data, 4);
    const OSStatus e = get(o, a, qn, q, &v);
    if (e) return e;
    const int list = a->mSelector == kAudioObjectPropertyOwnedObjects || a->mSelector == kAudioPlugInPropertyDeviceList || a->mSelector == kAudioDevicePropertyStreams || a->mSelector == kAudioObjectPropertyControlList;
    if (room < v.n) { if (!list) return kAudioHardwareBadPropertySizeError; v.n = room / 4 * 4; }
    memcpy(data, v.u, v.n);
    *size = v.n;
    return 0;
}
static Boolean Has(DRIVER, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a) { UInt32 n; return Length(d, o, p, a, 0, NULL, &n) == 0; }
static OSStatus Settable(DRIVER, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, Boolean *yes) {
    (void)d; (void)p;
    const AudioObjectPropertySelector w = a->mSelector;
    int part = -1;
    find(o, &part);
    *yes = o == kAudioObjectPlugInObject ? w == PORT : part == VOLUME ? w == kAudioLevelControlPropertyScalarValue || w == kAudioLevelControlPropertyDecibelValue
        : part == MUTE ? w == kAudioBooleanControlPropertyValue : (part == SPEAKER || part == MICROPHONE) && w == kAudioDevicePropertyNominalSampleRate;
    return 0;
}
static OSStatus Set(DRIVER, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qn, const void *q, UInt32 n, const void *data) {
    (void)d; (void)p; (void)qn; (void)q;
    const AudioObjectPropertySelector w = a->mSelector;
    int part = -1;
    if (o == kAudioObjectPlugInObject && w == PORT) {
        const CFTypeRef v = n >= sizeof v ? *(const CFTypeRef *)data : NULL;
        int64_t ticket = 0;
        if (!v || CFGetTypeID(v) != CFNumberGetTypeID() || !CFNumberGetValue(v, kCFNumberSInt64Type, &ticket)) return kAudioHardwareIllegalOperationError;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ begin(ticket); });
        return 0;
    }
    Slot *s = find(o, &part);
    if (!s || n < 4) return kAudioHardwareBadObjectError;
    if (part == VOLUME && (w == kAudioLevelControlPropertyScalarValue || w == kAudioLevelControlPropertyDecibelValue)) {
        const Float32 v = w == kAudioLevelControlPropertyDecibelValue ? from_db(*(const Float32 *)data) : *(const Float32 *)data;
        atomic_store(&s->volume, v < 0 || v != v ? 0 : v > 1 ? 1 : v);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ changed(o, kAudioLevelControlPropertyScalarValue); changed(o, kAudioLevelControlPropertyDecibelValue); });
        return 0;
    }
    if (part == MUTE && w == kAudioBooleanControlPropertyValue) {
        atomic_store(&s->muted, !!*(const UInt32 *)data);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ changed(o, w); });
        return 0;
    }
    if ((part == SPEAKER || part == MICROPHONE) && w == kAudioDevicePropertyNominalSampleRate) return n >= 8 && *(const Float64 *)data == RATE ? 0 : kAudioHardwareIllegalOperationError;
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus Run(AudioObjectID o, int by) {
    int part;
    Slot *s = find(o, &part);
    if (!s) return kAudioHardwareBadObjectError;
    const int microphone = part == MICROPHONE;
    pthread_mutex_lock(&lock);
    const int before = atomic_fetch_add(&s->running[microphone], by);
    if (by > 0 && !before) {
        s->anchor[microphone] = mach_absolute_time(); s->periods[microphone] = 0;
        if (!microphone) { s->number += FLOW_SKIP; s->filled = 0; }
    }
    pthread_mutex_unlock(&lock);
    if (before + by < 2) { atomic_store(&told, 1); dispatch_semaphore_signal(work); }
    return 0;
}
static OSStatus Start(DRIVER, AudioObjectID o, UInt32 c) { (void)d; (void)c; return Run(o, 1); }
static OSStatus Stop(DRIVER, AudioObjectID o, UInt32 c) { (void)d; (void)c; return Run(o, -1); }
static OSStatus Clock(DRIVER, AudioObjectID o, UInt32 c, Float64 *sample, UInt64 *at, UInt64 *seed) {
    (void)d; (void)c;
    int part;
    Slot *s = find(o, &part);
    if (!s) return kAudioHardwareBadObjectError;
    const int k = part == MICROPHONE;
    const double period = ticks * PERIOD;
    if (s->anchor[k] + (uint64_t)((s->periods[k] + 1) * period) <= mach_absolute_time()) s->periods[k]++;
    *sample = s->periods[k] * PERIOD; *at = s->anchor[k] + (uint64_t)(s->periods[k] * period); *seed = 1;
    return 0;
}
static OSStatus Will(DRIVER, AudioObjectID o, UInt32 c, UInt32 op, Boolean *will, Boolean *in_place) {
    (void)d; (void)c;
    int part;
    *will = find(o, &part) && op == (part == MICROPHONE ? kAudioServerPlugInIOOperationReadInput : kAudioServerPlugInIOOperationWriteMix);
    *in_place = 1;
    return 0;
}
static OSStatus Around(DRIVER, AudioObjectID o, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo *i) { (void)d; (void)o; (void)c; (void)op; (void)n; (void)i; return 0; }
static OSStatus Do(DRIVER, AudioObjectID o, AudioObjectID stream, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo *i, void *data, void *other) {
    (void)d; (void)stream; (void)c; (void)i; (void)other;
    int part;
    Slot *s = find(o, &part);
    if (!s) return kAudioHardwareBadObjectError;
    if (op == kAudioServerPlugInIOOperationReadInput) { flow_read(&s->voice, data, n, ns()); return 0; }
    if (op != kAudioServerPlugInIOOperationWriteMix) return 0;
    const float *from = data, v = atomic_load(&s->muted) ? 0 : atomic_load(&s->volume), step = (v * v - s->gain) / n;
    int ready = 0;
    for (UInt32 f = 0; f < n; f++) {
        s->gain += step;
        for (int k = 0; k < 2; k++) {
            const float x = from[2 * f + k] * s->gain * 32767;
            const int16_t y = lrintf(x > 32767 ? 32767 : x < -32767 ? -32767 : x);
            s->block[0][s->filled++] = y; s->block[0][s->filled++] = y >> 8;
        }
        if (s->filled < FLOW_BYTES) continue;
        s->filled = 0;
        if (atomic_load(&s->in) - atomic_load(&s->out) < QUEUE) {
            uint8_t *to = s->queue[atomic_load(&s->in) % QUEUE];
            to[0] = s - slots; memcpy(to + 1, &s->number, 8); memcpy(to + 9, s->block, sizeof s->block);
            atomic_fetch_add(&s->in, 1);
            ready = 1;
        }
        s->number++;
        memcpy(s->block[1], s->block[0], FLOW_BYTES);
    }
    s->gain = v * v;
    if (ready) dispatch_semaphore_signal(work);
    return 0;
}

static OSStatus Initialize(DRIVER, AudioServerPlugInHostRef h) {
    (void)d;
    mach_timebase_info_data_t t;
    pthread_t thread;
    host = h;
    mach_timebase_info(&t);
    ticks = 1e9 * t.denom / t.numer / RATE;
    for (int i = 0; i < SLOTS; i++) { atomic_store(&slots[i].volume, 1); slots[i].gain = 1; }
    flow_prepare();
    work = dispatch_semaphore_create(0);
    pthread_attr_t a;
    pthread_attr_init(&a); pthread_attr_set_qos_class_np(&a, QOS_CLASS_USER_INTERACTIVE, 0);
    return pthread_create(&thread, &a, talk, NULL);
}
static OSStatus Create(DRIVER, CFDictionaryRef x, const AudioServerPlugInClientInfo *i, AudioObjectID *o) { (void)d; (void)x; (void)i; (void)o; return kAudioHardwareUnsupportedOperationError; }
static OSStatus Destroy(DRIVER, AudioObjectID o) { (void)d; (void)o; return kAudioHardwareUnsupportedOperationError; }
static OSStatus Client(DRIVER, AudioObjectID o, const AudioServerPlugInClientInfo *i) { (void)d; (void)o; (void)i; return 0; }
static OSStatus Change(DRIVER, AudioObjectID o, UInt64 w, void *i) { (void)d; (void)o; (void)w; (void)i; return 0; }

static HRESULT Query(void *, REFIID, LPVOID *);
static ULONG Count(void *d) { (void)d; return 1; }     // there is one, for as long as Core Audio runs
static AudioServerPlugInDriverInterface interface = {
    NULL, Query, Count, Count, Initialize, Create, Destroy, Client, Client, Change, Change, Has, Settable, Length, Get, Set, Start, Stop, Clock, Will, Around, Do, Around
};
static AudioServerPlugInDriverInterface *driver = &interface;
static HRESULT Query(void *d, REFIID wanted, LPVOID *out) {
    (void)d;
    CFUUIDRef id = CFUUIDCreateFromUUIDBytes(NULL, wanted);
    const int known = CFEqual(id, IUnknownUUID) || CFEqual(id, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(id);
    if (known) *out = &driver;
    return known ? S_OK : E_NOINTERFACE;
}
__attribute__((visibility("default"))) void *ConnectAudio_Create(CFAllocatorRef a, CFUUIDRef type) { (void)a; return CFEqual(type, kAudioServerPlugInTypeUUID) ? &driver : NULL; }
