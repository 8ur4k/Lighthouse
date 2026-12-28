// Temperatures and fans of a Mac: the keys of its system controller (SMC) and the sensors macOS lists by name.
// Reading needs no rights; writing (only the fans, see FanKeeper in the helper) needs root.
#ifndef CHEAT_H
#define CHEAT_H
#include <stdbool.h>
#include <stdint.h>

/// Reads a number. False: no such key, or it holds no number.
bool heat_smc_read(const char *key, double *value);
/// Writes a number in the form the key has. 0: done; otherwise what the controller or macOS answered (0x82: refused).
int heat_smc_write(const char *key, double value);
/// Every key that starts with `first`, in `names` (5 bytes each). Returns how many.
int heat_smc_keys(char first, char *names, int most);

/// The sensors macOS names itself ("pACC MTR Temp Sensor2"), in the same order on every call.
typedef void (*heat_found)(void *context, const char *name, double degrees);
void heat_named_sensors(heat_found found, void *context);
#endif
