#include <bsm/libbsm.h>
#include <string.h>
static inline pid_t nxSourcePID(const void *bytes,size_t count) {
    audit_token_t token;
    if (!bytes || count != sizeof(token)) return -1;
    memcpy(&token,bytes,count);
    return audit_token_to_pid(token);
}
