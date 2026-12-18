#ifndef NEXORA_STATUS_H
#define NEXORA_STATUS_H
#include <string.h>
#include <uuid/uuid.h>

// Extract only a valid generated ID, never a server name or raw log text.
static int channelID(const char *line, char result[37]) {
  const char *start = strstr(line, "VPN-");
  if (!start || strlen(start + 4) < 36)
    return 0;
  char id[37] = {0};
  memcpy(id, start + 4, 36);
  uuid_t parsed;
  if (uuid_parse(id, parsed))
    return 0;
  uuid_unparse_upper(parsed, result);
  return 1;
}

// Keep core messages inside the supervisor. Even server-supplied AUTH_FAILED
// text may contain sensitive account details. Forward only event names and
// validated tunnel IDs.
static const char *networkEvent(const char *line) {
  if (strstr(line, "level=info") && strstr(line, "[TCP]") &&
      strstr(line, " using VPN-"))
    return "CONNECTED";
  if (!strstr(line, "level=error") && !strstr(line, "level=warning") &&
      !strstr(line, "level=warn "))
    return NULL;
  if (!strcasestr(line, "openvpn") && !strstr(line, "dial VPN-"))
    return strstr(line, "initial proxy provider") ? "PROVIDERERR" : NULL;
  if (strstr(line, "OpenVPN missing session DNS"))
    return "NODNS";
  if (strcasestr(line, "no shared cipher") ||
      strcasestr(line, "cipher negotiation") ||
      strcasestr(line, "no common data cipher") ||
      strcasestr(line, "negotiate data cipher"))
    return "CIPHER";
  if (strcasestr(line, "AUTH_FAILED") ||
      strcasestr(line, "openvpn authentication failed"))
    return "AUTH";
  if (strcasestr(line, "x509:") || strcasestr(line, "certificate"))
    return "CERT";
  if (strcasestr(line, "tls-crypt") || strcasestr(line, "tls-auth"))
    return "CONTROLKEY";
  if (strcasestr(line, "tls handshake"))
    return "TLS";
  if (strcasestr(line, "connect openvpn server") &&
      strcasestr(line, "dns resolve"))
    return "ENDPOINTDNS";
  if (strcasestr(line, "ping-restart") ||
      strcasestr(line, "openvpn link closed"))
    return "DROPPED";
  if (strcasestr(line, "connect openvpn server"))
    return "ENDPOINT";
  if (strcasestr(line, "make OpenVPN handshake"))
    return "HANDSHAKE";
  if (strcasestr(line, "resolve") || strcasestr(line, "no such host") ||
      strcasestr(line, "dns lookup"))
    return "DNSERR";
  if (strcasestr(line, "deadline exceeded") || strcasestr(line, "timeout"))
    return "TIMEOUT";
  if (strcasestr(line, "connection refused"))
    return "REFUSED";
  return "VPNERR";
}
#endif
