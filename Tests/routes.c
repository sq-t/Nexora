#include "../Sources/Routes.h"
#include <assert.h>
#include <stdio.h>

static int routes, broad;
static int record(char *dev, int family, int host, char *target) {
  assert(!strcmp(dev, "utun-test"));
  assert((family == AF_INET6) == !!strchr(target, ':'));
  assert(host == !strchr(target, '/'));
  if (!strcmp(target, "0.0.0.0/1") || !strcmp(target, "128.0.0.0/1") ||
      !strcmp(target, "2000::/3"))
    broad++;
  routes++;
  return 1;
}
static int test(const char *input, int count) {
  char *plan = strdup(input);
  CFMutableArrayRef domains = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
  routes = broad = 0;
  int result = applyPlan(plan, "utun-test", domains, record);
  assert(CFArrayGetCount(domains) == count);
  if (count)
    assert(CFEqual(CFArrayGetValueAtIndex(domains, 0),
                   !strncmp(input, "domains", 7) ? CFSTR("") : CFSTR("team.example")));
  CFRelease(domains);
  free(plan);
  return result;
}
int main(void) {
  int src[2], dst[2];
  assert(!pipe(src) && !pipe(dst));
  uint32_t n = htonl(5);
  assert(write(src[1], &n, sizeof n) == sizeof n);
  assert(write(src[1], "splitprivate", 12) == 12);
  char *a = receivePlan(src[0], dst[1]);
  close(dst[1]);
  char *b = receivePlan(dst[0], -1);
  assert(a && b && !strcmp(a, "split") && !strcmp(a, b));
  char rest[8] = {0};
  assert(read(dst[0], rest, 7) == 0);
  assert(read(src[0], rest, 7) == 7 && !strcmp(rest, "private"));
  free(a);
  free(b);
  assert(test("split\nR198.18.0.0/16\nDteam.example\nDgit.example", 2));
  assert(routes == 1 && !broad);
  assert(test("split\nR192.0.2.9/32\nRfd00::/8\nRfd00::1/128", 0));
  assert(routes == 3 && !broad);
  assert(!test("smart", 0));
  assert(!test("domains", 0));
  assert(test("domains\nR198.18.0.0/16\nR10.0.0.0/8", 1) && !broad && routes == 2);
  assert(!test("split\nR0.0.0.0/1", 0));
  assert(!test("split\nR128.0.0.0/1", 0));
  assert(!test("split\nR2000::/3", 0));
  assert(!test("split\nR-host/4", 0));
  assert(!test("split\nR10.0.0.0/0", 0));
  assert(!test("split\nR10.0.0.0/24 extra", 0));
  assert(!test("split\nDexample.org,other", 0));
  assert(!test("unknown", 0));
  puts("PASS · restricted route setup, scoped DNS and private configuration isolation");
}
