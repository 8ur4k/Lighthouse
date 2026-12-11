#ifndef WATCHTOWER_CPCAP_SHIM_H
#define WATCHTOWER_CPCAP_SHIM_H
#include <pcap/pcap.h>

// Apple-specific libpcap extensions (exported by /usr/lib/libpcap, not declared in the public SDK headers).
int pcap_set_want_pktap(pcap_t *p, int want_pktap);
char *pcap_setup_pktap_interface(const char *device, char *ebuf);
void pcap_cleanup_pktap_interface(const char *device);

#endif
