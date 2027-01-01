#include "../Sources/Status.h"
#include <assert.h>
#include <stdio.h>
#define WARN                                                                   \
  "level=warning msg=\"[TCP] dial VPN-test error: make OpenVPN handshake: "
int main(void) {
  int port = 0;
  assert(!strcmp(observedRoute("level=info [TCP] 198.18.0.1:45312(App) --> host:443 match Match using Nodes[private]", &port),"Nodes") && port == 45312);
  assert(!strcmp(observedRoute("level=info [TCP] [::1]:51234 --> host:80 using DIRECT", &port),"DIRECT") && port == 51234);
  assert(!observedRoute("level=warning [TCP] dial VPN-private error", &port));
  assert(!strcmp(networkEvent(WARN "AUTH_FAILED,Data channel cipher "
                                   "negotiation failed (no shared cipher)"),
                 "CIPHER"));
  assert(!strcmp(networkEvent(WARN "AUTH_FAILED,private text"), "AUTH"));
  assert(!strcmp(networkEvent(WARN "openvpn tls handshake: x509: expired"),
                 "CERT"));
  assert(!strcmp(networkEvent(WARN "tls-crypt authentication failed"),
                 "CONTROLKEY"));
  assert(
      !strcmp(networkEvent(WARN "openvpn tls handshake: remote error"), "TLS"));
  assert(!strcmp(networkEvent("level=warning msg=OpenVPN missing session DNS"),
                 "NODNS"));
  assert(!strcmp(
      networkEvent(
          "level=warning msg=[TCP] dial VPN-test error: dns resolve failed"),
      "DNSERR"));
  assert(!networkEvent("level=info msg=[OpenVPN] handshake complete"));
  assert(!networkEvent("level=warning msg=unrelated"));
  char id[37];
  const char *success = "level=info msg=[TCP] test using "
                        "VPN-3f0d60ac-442b-4e75-a3cd-e020354d9a4d";
  assert(!strcmp(networkEvent(success), "CONNECTED"));
  assert(channelID(success, id) &&
         !strcmp(id, "3F0D60AC-442B-4E75-A3CD-E020354D9A4D"));
  assert(!channelID("VPN-raw-error", id));
  assert(!strcmp(
      networkEvent(
          "level=warning msg=connect OpenVPN server: dns resolve failed"),
      "ENDPOINTDNS"));
  puts("PASS · redacted VPN error categories");
}
