#include "../Identity.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  assert(argc == 3 && getuid() != 0);
  int sock = atoi(argv[1]);
  CFStringRef pin = CFStringCreateWithFormat(NULL, NULL, CFSTR("identifier \"local.Nexora.test\" and cdhash H\"%s\""),argv[2]);
  assert(signedClient(sock,getuid(),pin));
  assert(!signedClient(sock,getuid()+1,pin));
  assert(!signedClient(sock,getuid(),CFSTR("cdhash H\"0000000000000000000000000000000000000000\"")));
  assert(!signedClient(sock,0,pin));
  CFRelease(pin);
  return 0;
}
