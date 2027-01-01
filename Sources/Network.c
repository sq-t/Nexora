// Two separate processes. Only the small "tunnel" side runs with privileges.
// Only route prefixes and DNS suffixes cross into it.
#ifndef NX_DAEMON
#include "Status.h"
#endif
#include "Routes.h"
#include <SystemConfiguration/SystemConfiguration.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sys_domain.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef NX_DAEMON
static volatile sig_atomic_t stopped;
static void finish(int sig) { stopped = 1; }
#ifdef NX_CLIENT
static volatile sig_atomic_t tracing;
static void trace(int sig) { tracing = sig == SIGUSR1; }
#endif
#endif
static int waitbyte(int s, int seconds, char value) {
  struct pollfd p = {s, POLLIN, 0};
  char b;
  return poll(&p, 1, seconds * 1000) > 0 && read(s, &b, 1) == 1 && b == value;
}
static int passfd(int s, int fd) {
  char buf[CMSG_SPACE(sizeof(int))] = {0}, letter = 'F';
  struct iovec v = {&letter, 1};
  struct msghdr m = {.msg_iov = &v,
                     .msg_iovlen = 1,
                     .msg_control = buf,
                     .msg_controllen = sizeof buf};
  struct cmsghdr *h = CMSG_FIRSTHDR(&m);
  if (fd >= 0) {
    h->cmsg_level = SOL_SOCKET;
    h->cmsg_type = SCM_RIGHTS;
    h->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(h), &fd, sizeof fd);
    return sendmsg(s, &m, 0) == 1 ? 0 : -1;
  }
  if (recvmsg(s, &m, 0) != 1 || letter != 'F')
    return -1;
  h = CMSG_FIRSTHDR(&m);
  if (!h || h->cmsg_level != SOL_SOCKET || h->cmsg_type != SCM_RIGHTS ||
      h->cmsg_len != CMSG_LEN(sizeof fd))
    return -1;
  memcpy(&fd, CMSG_DATA(h), sizeof fd);
  return fd;
}
#ifndef NX_CLIENT
static int command(char **args) {
  char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
  pid_t pid;
  int status;
  if (posix_spawn(&pid, args[0], NULL, NULL, args, env))
    return 0;
  return waitpid(pid, &status, 0) == pid && WIFEXITED(status) &&
         !WEXITSTATUS(status);
}
#define RUN(...) command((char *[]){__VA_ARGS__, NULL})
static int installRoute(char *dev, int family, int host, char *target) {
  char *kind = host ? "-host" : "-net";
  if (family == AF_INET6)
    return RUN("/sbin/route", "-n", "add", "-inet6", kind, target, "-interface", dev);
  return RUN("/sbin/route", "-n", "add", kind, target, "-interface", dev);
}
#ifdef NX_DAEMON
static int removeRoute(char *dev, int family, int host, char *target) {
  char *kind = host ? "-host" : "-net";
  if (family == AF_INET6)
    return RUN("/sbin/route", "-n", "delete", "-inet6", kind, target, "-interface", dev);
  return RUN("/sbin/route", "-n", "delete", kind, target, "-interface", dev);
}
#endif
static int setdns(CFArrayRef domains) {
  static SCDynamicStoreRef session;
  CFStringRef key = CFSTR("State:/Network/Service/Nexora/DNS");
  if (session) {
    if (!SCDynamicStoreRemoveValue(session, key)) return 0;
    CFRelease(session);
    session = NULL;
  }
  if (!CFArrayGetCount(domains)) return 1;
  SCDynamicStoreRef store =
      SCDynamicStoreCreate(NULL, CFSTR("Nexora"), NULL, NULL);
  if (!store)
    return 0;
  const void *address[] = {CFSTR("198.18.0.2")};
  int rank = 1;
  CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &rank);
  const void *keys[] = {CFSTR("ServerAddresses"),
                        CFSTR("SupplementalMatchDomains"),
                        CFSTR("SearchOrder")};
  const void *values[] = {
      CFArrayCreate(NULL, address, 1, &kCFTypeArrayCallBacks),
      domains, n};
  CFDictionaryRef dns =
      CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks,
                         &kCFTypeDictionaryValueCallBacks);
  // Keep the session alive until this process exits, even on GUI crashes.
  int ok = SCDynamicStoreAddTemporaryValue(store, key, dns);
  CFRelease(dns);
  CFRelease(values[0]);
  CFRelease(n);
  if (ok) session = store;
  else CFRelease(store);
  return ok;
}
#ifdef NX_DAEMON
static uid_t activeAccount(void);
static int serveTunnel(int s, uid_t user, int diagnostic) {
#else
static int tunnel(struct sockaddr_un *address, uid_t user) {
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  uid_t uid;
  gid_t gid;
  if (geteuid() != 0 || user == 0 || s < 0 ||
      connect(s, (void *)address, sizeof *address) ||
      getpeereid(s, &uid, &gid) || uid != user)
    return 11;
#endif
  int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
  struct ctl_info info = {.ctl_name = UTUN_CONTROL_NAME};
  if (fd < 0 || ioctl(fd, CTLIOCGINFO, &info))
    return 12;
  struct sockaddr_ctl ctl = {.sc_len = sizeof ctl,
                             .sc_family = AF_SYSTEM,
                             .ss_sysaddr = AF_SYS_CONTROL,
                             .sc_id = info.ctl_id};
  char dev[IFNAMSIZ] = {0};
  socklen_t len = sizeof dev;
  if (connect(fd, (void *)&ctl, sizeof ctl) ||
      getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, dev, &len) ||
      strncmp(dev, "utun", 4))
    return 13;
  fcntl(s, F_SETFD, FD_CLOEXEC);
  fcntl(fd, F_SETFD, FD_CLOEXEC);
#ifdef NX_DAEMON
  if (diagnostic) {
    if (!RUN("/sbin/ifconfig", dev, "inet", "192.0.2.249", "192.0.2.250", "netmask",
             "255.255.255.252", "mtu", "1500", "up")) return 14;
  } else
#endif
  if (!RUN("/sbin/ifconfig", dev, "inet", "198.18.0.1", "198.18.0.2", "netmask",
           "255.255.255.252", "mtu", "1500", "up") ||
      !RUN("/sbin/ifconfig", dev, "inet6", "fdfe:dcba:9876::1", "prefixlen",
           "126", "alias"))
    return 14;
  if (passfd(s, fd))
    return 15;
  char *plan = receivePlan(s, -1);
  if (!plan || !waitbyte(s, 90, 'G'))
    return 15;
#ifdef NX_DAEMON
  if (diagnostic && strcmp(plan, "split\nR192.0.2.254/32")) return 16;
#endif
  RouteSet current = {0};
  if (!parseRoutes(plan, &current)) return 16;
  for (size_t i = 0; i < current.count; i++) {
    RouteEntry *r = &current.items[i];
    if (!installRoute(dev, r->family, r->host, r->target)) return 16;
  }
  CFMutableArrayRef domains = current.domains;
  free(plan);
  if (CFArrayGetCount(domains) && !setdns(domains))
    return 17;
  if (write(s, "R", 1) != 1)
    return 18;
#ifdef NX_DAEMON
  struct pollfd watcher = {s, POLLIN, 0};
  while (activeAccount() == user) {
    int result = poll(&watcher, 1, 5000);
    if (result < 0 && errno != EINTR) break;
    if (result <= 0) continue;
    if (diagnostic || !(watcher.revents & POLLIN)) break;
    char *update = receivePlan(s, -1);
    if (!update || activeAccount() != user) break;
    RouteSet next = {0};
    char reply = parseRoutes(update, &next)
      ? replaceRoutes(dev, &current, &next, installRoute, removeRoute, setdns) : 'E';
    free(update);
    if (reply == 'R') {
      releaseRoutes(&current);
      current = next;
    } else releaseRoutes(&next);
    if (!reply || write(s, &reply, 1) != 1) break;
  }
#else
  char b;
  while (read(s, &b, 1) < 0 && errno == EINTR) {
  }
#endif
  return 0;
}
#endif
#ifdef NX_DAEMON
#include "../Bundled/Service.h"
#else
#ifdef NX_CLIENT
static char requestType = 'B';
#endif
static int supervise(struct sockaddr_un *address, const char *core,
                     const char *dir) {
  if (!getuid())
    return 20;
  pid_t parent = getppid();
  signal(SIGTERM, finish);
  signal(SIGINT, finish);
#ifdef NX_CLIENT
  signal(SIGUSR1, trace);
  signal(SIGUSR2, trace);
#endif
  int i;
#ifdef NX_CLIENT
  // The GUI connected before spawning us. stderr is a private inherited
  // socket, never a path that another process can race to replace.
  int s = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 4);
  if (s < 0) return 21;
  close(STDERR_FILENO);
  if (open("/dev/null", O_WRONLY) != STDERR_FILENO) return 22;
#else
  int server = socket(AF_UNIX, SOCK_STREAM, 0);
  if (server < 0 || bind(server, (void *)address, sizeof *address) ||
      listen(server, 1))
    return 21;
  puts("WAIT");
  fflush(stdout);
  struct pollfd pending = {server, POLLIN, 0};
  for (i = 0; i < 180 && !stopped && getppid() == parent; i++)
    if (poll(&pending, 1, 1000) > 0)
      break;
  if (i == 180 || stopped || getppid() != parent)
    return 22;
  int s = accept(server, NULL, NULL);
  close(server);
#endif
  uid_t uid;
  gid_t gid;
  if (s < 0 || getpeereid(s, &uid, &gid) || uid)
    return 23;
#ifdef NX_CLIENT
  if (write(s, &requestType, 1) != 1) return 23;
#endif
  struct pollfd first = {s, POLLIN, 0};
  if (poll(&first, 1, 15000) <= 0)
    return 24;
  int fd = passfd(s, -1), output[2];
  if (fd < 0 || pipe(output))
    return 25;
  char *plan = receivePlan(STDIN_FILENO, s);
  if (!plan)
    return 25;
  free(plan);
  pid_t pid = fork();
  if (pid < 0)
    return 26;
  if (pid == 0) {
    if (dup2(output[1], 1) < 0 || dup2(output[1], 2) < 0 || dup2(fd, 3) < 0)
      _exit(110);
    for (int j = 4; j <= 1024; j++)
      close(j);
    execl(core, core, "-d", dir, "-f", "/dev/stdin", NULL);
    _exit(111);
  }
  close(output[1]);
  close(fd);
  close(STDIN_FILENO);
  struct pollfd fds[] = {{output[0], POLLIN, 0}, {s, POLLIN, 0}};
  int ready = 0, ended = 0, status;
  char line[8192];
  size_t pos = 0;
  time_t start = time(NULL);
  while (!stopped && getppid() == parent &&
         (ready || time(NULL) - start < 80)) {
    if (waitpid(pid, &status, WNOHANG) == pid) {
      ended = 1;
      break;
    }
    if (poll(fds, 2, 500) < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (fds[1].revents)
      break;
#ifdef NX_CLIENT
    // After READY the GUI owns replies. Check EOF without consuming bytes.
    char check;
    if (ready && recv(s, &check, 1, MSG_PEEK | MSG_DONTWAIT) == 0) break;
#endif
    if (!fds[0].revents)
      continue;
    char buf[4096];
    ssize_t count = read(output[0], buf, sizeof buf);
    if (count <= 0)
      break;
    for (int j = 0; j < count; j++) {
      if (buf[j] != '\n') {
        if (pos < sizeof(line) - 1)
          line[pos++] = buf[j];
        continue;
      }
      line[pos] = 0;
      pos = 0;
      if (!ready && strstr(line, "[TUN] Tun adapter listening at:")) {
        if (write(s, "G", 1) != 1 || !waitbyte(s, 12, 'R'))
          goto done;
#ifdef NX_CLIENT
        fds[1].events = 0;
#endif
        ready = 1;
        puts("READY");
        fflush(stdout);
      } else if (strstr(line, "Start TUN listening error"))
        goto done;
      else {
#ifdef NX_CLIENT
        if (tracing) {
          int port;
          const char *kind = observedRoute(line, &port);
          if (kind) {
            printf("ROUTE %d %s\n", port, kind);
            fflush(stdout);
          }
        }
#endif
        const char *event = networkEvent(line);
        if (!event)
          continue;
        char id[37];
        if (channelID(line, id))
          printf("%s %s\n", event, id);
        else if (strcmp(event, "CONNECTED"))
          puts(event);
        fflush(stdout);
      }
    }
  }
done:
  close(s);
  close(output[0]);
  if (!ended) {
    kill(pid, SIGTERM);
    for (i = 0; i < 30; i++) {
      if (waitpid(pid, &status, WNOHANG) == pid)
        break;
      usleep(100000);
    }
    if (i == 30) {
      kill(pid, SIGKILL);
      waitpid(pid, &status, 0);
    }
  }
  return stopped ? 0 : 27;
}
#ifdef NX_CLIENT
int main(int argc, char **argv) {
  umask(077);
  signal(SIGPIPE, SIG_IGN);
  if (argc == 4 && !strcmp(argv[3], "--verify-service")) requestType = 'T';
  else if (argc != 3) return 10;
  return supervise(NULL, argv[1], argv[2]);
}
#else
// One private connection to the authorizing GUI. The privileged side has no
// listener. Each request is a UUID, never a command or a user-supplied path.
// The short-lived tunnel worker owns all DNS and interface state.
static int session(struct sockaddr_un *address, uid_t user, pid_t owner) {
  if (geteuid() || !user || owner <= 1)
    return 30;
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  uid_t uid;
  gid_t gid;
  pid_t peer = 0;
  socklen_t length = sizeof peer;
  if (s < 0 || connect(s, (void *)address, sizeof *address) ||
      getpeereid(s, &uid, &gid) || uid != user ||
      getsockopt(s, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) || peer != owner)
    return 31;
  struct pollfd p = {s, POLLIN, 0};
  while (poll(&p, 1, 600000) > 0) {
    char id[37] = {0};
    uuid_t parsed;
    if (!transfer(s, id, 36, 0) || uuid_parse(id, parsed))
      break;
    struct sockaddr_un target = {.sun_len = sizeof target, .sun_family = AF_UNIX};
    snprintf(target.sun_path, sizeof target.sun_path, "/private/tmp/Nexora-%s/control", id);
    pid_t worker = fork();
    if (worker < 0)
      return 32;
    if (!worker) {
      close(s);
      _exit(tunnel(&target, user));
    }
    int status;
    pid_t done;
    do { done = waitpid(worker, &status, 0); } while (done < 0 && errno == EINTR);
    if (done != worker || write(s, WIFEXITED(status) && !WEXITSTATUS(status) ? "R" : "E", 1) != 1)
      break;
  }
  close(s);
  return 0;
}
int main(int argc, char **argv) {
  umask(077);
  signal(SIGPIPE, SIG_IGN);
  struct sockaddr_un address = {.sun_len = sizeof address,
                                .sun_family = AF_UNIX};
  if (argc < 4 || strlcpy(address.sun_path, argv[2], sizeof address.sun_path) >=
                      sizeof address.sun_path)
    return 10;
  if (argc == 5 && !strcmp(argv[1], "session"))
    return session(&address, (uid_t)strtoul(argv[3], NULL, 10), (pid_t)strtol(argv[4], NULL, 10));
  if (argc == 5 && !strcmp(argv[1], "run"))
    return supervise(&address, argv[3], argv[4]);
  return 10;
}
#endif
#endif
