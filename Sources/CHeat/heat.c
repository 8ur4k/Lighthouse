#include "heat.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
#include <math.h>
#include <pthread.h>
#include <string.h>

// ---- the system controller

enum { READ = 5, WRITE = 6, AT = 8, INFO = 9 };
typedef struct {
  uint32_t key;
  struct { uint8_t major, minor, build, reserved; uint16_t release; } version;
  struct { uint16_t version, length; uint32_t cpu, gpu, memory; } limits;
  struct { uint32_t size, type; uint8_t attributes; } info;
  uint8_t result, status, command;
  uint32_t index;
  uint8_t bytes[32];
} Message;
_Static_assert(sizeof(Message) == 80, "the driver knows no other size");

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t controller;

static uint32_t word(const char *text) {
  return (uint32_t)(uint8_t)text[0] << 24 | (uint32_t)(uint8_t)text[1] << 16 | (uint32_t)(uint8_t)text[2] << 8 | (uint8_t)text[3];
}
// 0 or an error
static int ask(const Message *in, Message *out) {
  if (!controller) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return -1;
    kern_return_t opened = IOServiceOpen(service, mach_task_self(), 0, &controller);
    IOObjectRelease(service);
    if (opened) { controller = 0; return opened; }
  }
  size_t size = sizeof *out;
  memset(out, 0, sizeof *out);
  kern_return_t answer = IOConnectCallStructMethod(controller, 2, in, sizeof *in, out, &size);
  return answer ? answer : out->result;
}
static int describe(uint32_t key, Message *out) {
  Message in = {.key = key, .command = INFO};
  return ask(&in, out);
}
// numbers with a fixed point: "sp78" keeps 8 bits behind it, "fpe2" 2
static int behind_point(uint32_t type) {
  const char last = (char)type;
  return last >= '0' && last <= '9' ? last - '0' : last >= 'a' && last <= 'f' ? last - 'a' + 10 : -1;
}
static bool begins(uint32_t type, const char *with) { return type >> 16 == word(with) >> 16; }

bool heat_smc_read(const char *key, double *value) {
  if (strlen(key) != 4) return false;
  Message about, out;
  pthread_mutex_lock(&lock);
  int bad = describe(word(key), &about);
  if (!bad) {
    Message in = {.key = word(key), .info.size = about.info.size, .command = READ};
    bad = ask(&in, &out);
  }
  pthread_mutex_unlock(&lock);
  if (bad) return false;
  const uint32_t type = about.info.type, size = about.info.size;
  if (type == word("flt ") && size == 4) {
    float number;
    memcpy(&number, out.bytes, 4);
    *value = number;
    return isfinite(number);
  }
  if (size == 2 && (begins(type, "sp  ") || begins(type, "fp  ")) && behind_point(type) >= 0) {
    const uint16_t raw = (uint16_t)(out.bytes[0] << 8 | out.bytes[1]);
    *value = (type >> 24 == 's' ? (double)(int16_t)raw : raw) / (1 << behind_point(type));
    return true;
  }
  if (type == word("ui8 ") && size == 1) { *value = out.bytes[0]; return true; }
  return false;
}

int heat_smc_write(const char *key, double value) {
  if (strlen(key) != 4) return -1;
  Message about, out;
  pthread_mutex_lock(&lock);
  int bad = describe(word(key), &about);
  if (!bad) {
    Message in = {.key = word(key), .info.size = about.info.size, .command = WRITE};
    const uint32_t type = about.info.type, size = about.info.size;
    if (type == word("flt ") && size == 4) {
      const float number = (float)value;
      memcpy(in.bytes, &number, 4);
    } else if (size == 2 && begins(type, "fp  ") && behind_point(type) >= 0) {
      const uint16_t raw = (uint16_t)lround(value * (1 << behind_point(type)));
      in.bytes[0] = raw >> 8;
      in.bytes[1] = (uint8_t)raw;
    } else if (type == word("ui8 ") && size == 1) {
      in.bytes[0] = (uint8_t)value;
    } else {
      bad = -1;
    }
    if (!bad) bad = ask(&in, &out);
  }
  pthread_mutex_unlock(&lock);
  return bad;
}

int heat_smc_keys(char first, char *names, int most) {
  Message about, out;
  int found = 0;
  pthread_mutex_lock(&lock);
  if (!describe(word("#KEY"), &about)) {
    Message in = {.key = word("#KEY"), .info.size = about.info.size, .command = READ};
    if (!ask(&in, &out)) {
      const uint32_t count = (uint32_t)out.bytes[0] << 24 | (uint32_t)out.bytes[1] << 16 | (uint32_t)out.bytes[2] << 8 | out.bytes[3];
      for (uint32_t i = 0; i < count && found < most; i++) {
        Message at = {.command = AT, .index = i};
        if (ask(&at, &out) || (char)(out.key >> 24) != first) continue;
        const char name[5] = {(char)(out.key >> 24), (char)(out.key >> 16), (char)(out.key >> 8), (char)out.key, 0};
        memcpy(names + 5 * found++, name, 5);
      }
    }
  }
  pthread_mutex_unlock(&lock);
  return found;
}

// ---- the sensors macOS names; the functions are in IOKit, but not in its headers

typedef struct __IOHIDEvent *Event;
extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef);
extern void IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef, CFDictionaryRef);
extern Event IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t type, int32_t options, int64_t timestamp);
extern double IOHIDEventGetFloatValue(Event, int32_t field);
enum { TEMPERATURE = 15, APPLE = 0xff00, SENSOR = 5 };

void heat_named_sensors(heat_found found, void *context) {
  static pthread_mutex_t own = PTHREAD_MUTEX_INITIALIZER;
  static CFArrayRef services;
  static char (*names)[64];
  pthread_mutex_lock(&own);
  if (!services) {
    // the client lives as long as its sensors are asked, so for ever
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (client) {
      const int page = APPLE, usage = SENSOR;
      const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
      const void *values[] = {CFNumberCreate(NULL, kCFNumberIntType, &page), CFNumberCreate(NULL, kCFNumberIntType, &usage)};
      CFDictionaryRef wanted = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
      IOHIDEventSystemClientSetMatching(client, wanted);
      services = IOHIDEventSystemClientCopyServices(client);
      CFRelease(wanted);
      CFRelease(values[0]);
      CFRelease(values[1]);
    }
    if (!services) services = CFArrayCreate(NULL, NULL, 0, NULL);
    names = calloc((size_t)CFArrayGetCount(services) + 1, sizeof *names);
    for (CFIndex i = 0; i < CFArrayGetCount(services); i++) {
      CFTypeRef name = IOHIDServiceClientCopyProperty((IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i), CFSTR("Product"));
      if (name && CFGetTypeID(name) == CFStringGetTypeID()) CFStringGetCString(name, names[i], sizeof *names, kCFStringEncodingUTF8);
      if (name) CFRelease(name);
    }
  }
  for (CFIndex i = 0; i < CFArrayGetCount(services); i++) {
    if (!*names[i]) continue;
    Event event = IOHIDServiceClientCopyEvent((IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i), TEMPERATURE, 0, 0);
    if (!event) continue;
    found(context, names[i], IOHIDEventGetFloatValue(event, TEMPERATURE << 16));
    CFRelease(event);
  }
  pthread_mutex_unlock(&own);
}
