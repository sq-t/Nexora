// Tests run without root. Substitute only the expected uid for our same-user
// socket pair, retaining the entire supervisor, protocol and child lifetime.
#include <unistd.h>
#include <sys/socket.h>
static int testPeer(int fd,uid_t *user,gid_t *group) {
  if (!getuid() || getpeereid(fd,user,group) || *user != getuid()) return -1;
  *user = 0;
  return 0;
}
#define getpeereid testPeer
#define NX_CLIENT
#include "../../Sources/Network.c"
