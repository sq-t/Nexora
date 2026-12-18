// Included only in the installer-owned, on-demand network service.
#include "Identity.h"
#include <launch.h>
#ifndef NX_CLIENT_HASH
#error A pinned client CDHash is required
#endif
_Static_assert(sizeof(NX_CLIENT_HASH) == 41, "Expected a 20-byte CDHash");

static uid_t activeAccount(void) {
  uid_t uid = 0;
  CFStringRef name = SCDynamicStoreCopyConsoleUser(NULL, &uid, NULL);
  if (!name) return 0;
  CFRelease(name);
  return uid;
}

int main(void) {
  if (geteuid() || getppid() != 1) return 10;
  umask(077);
  signal(SIGPIPE, SIG_IGN);
  int *fds = NULL;
  size_t count = 0;
  if (launch_activate_socket("Routing", &fds, &count) != 0 || count != 1)
    return 11;
  int client = accept(fds[0], NULL, NULL);
  close(fds[0]);
  free(fds);
  if (client < 0 || fcntl(client, F_SETFL, 0) || fcntl(client, F_SETFD, FD_CLOEXEC)) return 12;
  uid_t uid = activeAccount();
  CFStringRef requirement = CFSTR("identifier \"local.Nexora.bundled\" and cdhash H\"" NX_CLIENT_HASH "\"");
  if (!signedClient(client, uid, requirement)) return 13;

  // Authenticate before handing the socket to the child. Wait for its
  // explicit request before creating the interface.
  char request;
  if (write(client, "A", 1) != 1 || !transfer(client, &request, 1, 0) ||
      (request != 'B' && request != 'T') || activeAccount() != uid)
    return 14;

  // One process owns one temporary DNS session. Exiting releases both its
  // utun reference and the SystemConfiguration temporary value.
  if (request == 'T') alarm(18);
  int result = serveTunnel(client, uid, request == 'T');
  close(client);
  return result;
}
