#ifndef NEXORA_IDENTITY_H
#define NEXORA_IDENTITY_H
#include <Security/Security.h>
#include <bsm/libbsm.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#ifdef NX_DAEMON
#include <libproc.h>
#include <sys/stat.h>
#endif

// Match the kernel's audit token, never a PID or an identity supplied by the caller.
// The installer builds this service after signing the exact client it ships.
static int signedClient(int socket, uid_t console, CFStringRef requirement) {
  uid_t uid;
  gid_t gid;
  audit_token_t token;
  socklen_t size = sizeof token;
  if (!console || console == (uid_t)-1 || getpeereid(socket, &uid, &gid) ||
      uid != console || getsockopt(socket, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) ||
      size != sizeof token || audit_token_to_euid(token) != uid)
    return 0;
#ifdef NX_DAEMON
  // A copy of the GUI outside the installed, root-owned bundle must never
  // be able to hand the tunnel to a substituted supervisor or core.
  char path[PROC_PIDPATHINFO_MAXSIZE];
  struct stat running, installed;
  if (!proc_pidpath(audit_token_to_pid(token), path, sizeof path) ||
      stat(path, &running) || lstat("/Applications/Nexora.app/Contents/MacOS/Nexora", &installed) ||
      !S_ISREG(installed.st_mode) || installed.st_uid || (installed.st_mode & 0022) ||
      running.st_dev != installed.st_dev || running.st_ino != installed.st_ino)
    return 0;
#endif
  CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&token, sizeof token);
  if (!data) return 0;
  const void *keys[] = {kSecGuestAttributeAudit}, *values[] = {data};
  CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, values, 1,
      &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  SecCodeRef code = NULL;
  SecRequirementRef rule = NULL;
  int valid = attrs &&
      SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &code) == errSecSuccess &&
      SecRequirementCreateWithString(requirement, kSecCSDefaultFlags, &rule) == errSecSuccess &&
      SecCodeCheckValidity(code, kSecCSDefaultFlags, rule) == errSecSuccess;
  SecStaticCodeRef disk = NULL;
  valid = valid && SecCodeCopyStaticCode(code, kSecCSDefaultFlags, &disk) == errSecSuccess &&
      SecStaticCodeCheckValidity(disk, kSecCSStrictValidate, rule) == errSecSuccess;
  if (disk) CFRelease(disk);
  if (rule) CFRelease(rule);
  if (code) CFRelease(code);
  if (attrs) CFRelease(attrs);
  CFRelease(data);
  return valid;
}
#endif
