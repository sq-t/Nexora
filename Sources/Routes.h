#ifndef NEXORA_ROUTES_H
#define NEXORA_ROUTES_H
#include <CoreFoundation/CoreFoundation.h>
#include <arpa/inet.h>
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Limit what the privileged end can receive. Never read ahead from the pipe:
// the remaining bytes are the private core configuration.
static int transfer(int fd, void *buf, size_t n, int sending) {
  unsigned char *p = buf;
  struct pollfd pending = {fd, sending ? POLLOUT : POLLIN, 0};
  while (n) {
    if (poll(&pending, 1, 10000) <= 0)
      return 0;
    ssize_t count = sending ? write(fd, p, n) : read(fd, p, n);
    if (count <= 0)
      return 0;
    p += count;
    n -= count;
  }
  return 1;
}

static char *receivePlan(int fd, int forward) {
  uint32_t header;
  if (!transfer(fd, &header, sizeof header, 0))
    return NULL;
  size_t len = ntohl(header);
  if (!len || len > 1048576)
    return NULL;
  char *data = calloc(len + 1, 1);
  if (!data || !transfer(fd, data, len, 0) || memchr(data, 0, len) ||
      (forward >= 0 && (!transfer(forward, &header, sizeof header, 1) ||
                        !transfer(forward, data, len, 1)))) {
    free(data);
    return NULL;
  }
  return data;
}

typedef int (*InstallRoute)(char *dev, int family, int host, char *target);

static inline int applyPlan(char *plan, char *dev, CFMutableArrayRef domains,
                     InstallRoute install) {
  char *mode = strsep(&plan, "\n");
  if (!strcmp(mode, "domains")) {
    if (!plan || strncmp(plan, "R198.18.0.0/16", 14) || (plan[14] && plan[14] != '\n'))
      return 0;
    CFArrayAppendValue(domains, CFSTR(""));
  } else if (strcmp(mode, "split"))
    return 0;
  while (plan) {
    char *entry = strsep(&plan, "\n");
    if (!*entry || !entry[1])
      return 0;
    char *value = entry + 1;
    if (*entry == 'D') {
      if (strlen(value) > 253 ||
          value[strspn(value, "abcdefghijklmnopqrstuvwxyz0123456789-_.")])
        return 0;
      CFStringRef name = CFStringCreateWithCString(NULL, value, kCFStringEncodingASCII);
      if (!name)
        return 0;
      CFArrayAppendValue(domains, name);
      CFRelease(name);
      continue;
    }
    char *slash = strchr(value, '/');
    if (*entry != 'R' || !slash || !slash[1] || strlen(slash + 1) > 3 ||
        slash[1 + strspn(slash + 1, "0123456789")])
      return 0;
    *slash = 0;
    int family = strchr(value, ':') ? AF_INET6 : AF_INET;
    int bits = atoi(slash + 1), max = family == AF_INET ? 32 : 128;
    unsigned char ip[16];
    if (bits <= (family == AF_INET ? 1 : 3) || bits > max || inet_pton(family, value, ip) != 1)
      return 0;
    if (bits != max)
      *slash = '/';
    if (!install(dev, family, bits == max, value))
      return 0;
  }
  return 1;
}
#endif
