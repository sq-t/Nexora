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

// All inputs pass the startup validator before a delta can invoke route(8).
// One daemon handles a single session, synchronously.
typedef struct {
  int family, host;
  char target[INET6_ADDRSTRLEN + 5];
} RouteEntry;
typedef struct {
  RouteEntry *items;
  size_t count, capacity;
  CFMutableArrayRef domains;
} RouteSet;
static RouteSet *collecting;
static inline int collectRoute(char *dev, int family, int host, char *target) {
  if (collecting->count >= collecting->capacity ||
      strlen(target) >= sizeof(collecting->items[0].target)) return 0;
  RouteEntry *item = &collecting->items[collecting->count++];
  item->family = family;
  item->host = host;
  strcpy(item->target, target);
  return 1;
}
static inline int compareRoute(const void *a, const void *b) {
  return strcmp(((const RouteEntry *)a)->target, ((const RouteEntry *)b)->target);
}
static inline void releaseRoutes(RouteSet *set) {
  free(set->items);
  if (set->domains) CFRelease(set->domains);
}
static inline int parseRoutes(char *text, RouteSet *set) {
  for (char *p = text; *p; p++) if (*p == '\n' && p[1] == 'R') set->capacity++;
  set->items = calloc(set->capacity + 1, sizeof(RouteEntry));
  set->domains = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
  collecting = set;
  int ok = set->items && set->domains && applyPlan(text, NULL, set->domains, collectRoute);
  collecting = NULL;
  if (!ok) return 0;
  qsort(set->items, set->count, sizeof(RouteEntry), compareRoute);
  for (size_t i = 1; i < set->count; i++)
    if (!compareRoute(&set->items[i-1], &set->items[i])) return 0;
  return 1;
}
// R = committed, E = rejected with previous state intact, 0 = tear down.
static inline int replaceRoutes(char *dev, RouteSet *old, RouteSet *next,
    InstallRoute add, InstallRoute removeRoute, int (*dns)(CFArrayRef)) {
  size_t n = 0, m = 0;
  int restored = 1;
  int changed = !CFEqual(old->domains, next->domains);
  for (; n < next->count; n++) {
    RouteEntry *r = &next->items[n];
    if (!bsearch(r, old->items, old->count, sizeof(*r), compareRoute) &&
        !add(dev, r->family, r->host, r->target)) goto undo;
  }
  if (changed && !dns(next->domains)) {
    restored = dns(old->domains);
    goto undo;
  }
  for (; m < old->count; m++) {
    RouteEntry *r = &old->items[m];
    if (!bsearch(r, next->items, next->count, sizeof(*r), compareRoute) &&
        !removeRoute(dev, r->family, r->host, r->target)) {
      if (changed) restored = dns(old->domains);
      goto undo;
    }
  }
  return 'R';
undo:
  while (m) {
    RouteEntry *r = &old->items[--m];
    if (!bsearch(r, next->items, next->count, sizeof(*r), compareRoute))
      restored &= add(dev, r->family, r->host, r->target);
  }
  while (n) {
    RouteEntry *r = &next->items[--n];
    if (!bsearch(r, old->items, old->count, sizeof(*r), compareRoute))
      restored &= removeRoute(dev, r->family, r->host, r->target);
  }
  return restored ? 'E' : 0;
}
#endif
