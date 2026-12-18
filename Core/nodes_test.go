package main

import (
	"encoding/base64"
	"testing"
)

func TestNexoraMixedSources(t *testing.T) {
	s := `proxies:
  - {name: Test, type: trojan, server: 127.0.0.1, port: 1443, password: example}
  - {name: Error, type: bad, server: 127.0.0.1, port: 443}
  - {name: Test, type: socks5, server: 127.0.0.1, port: 1080}
  - {name: NoPort, type: trojan, server: 127.0.0.1}
rules: [MATCH,DIRECT]`
	r := normalizeNodes([]byte(s))
	if len(r.Proxies) != 2 || r.Skipped != 2 || r.Proxies[1]["name"] != "Test (2)" {
		t.Fatal(r)
	}
	uri := "trojan://demo@127.0.0.1:443#demo\nsocks5://127.0.0.1:1080#two"
	for _, input := range []string{uri, base64.StdEncoding.EncodeToString([]byte(uri)), base64.RawURLEncoding.EncodeToString([]byte(uri))} {
		r = normalizeNodes([]byte(input))
		if len(r.Proxies) != 2 {
			t.Fatal(r)
		}
	}
}

func TestNexoraEmptyClash(t *testing.T) {
	r := normalizeNodes([]byte("proxies: []\nproxy-groups: [{name: abc, type: select}]\nrules: [MATCH,DIRECT]"))
	if r.Format != "yaml" || len(r.Proxies) != 0 || r.Skipped != 0 {
		t.Fatal(r)
	}
}

func TestNexoraFormCredentials(t *testing.T) {
	for _, link := range []string{"socks5://" + base64.RawURLEncoding.EncodeToString([]byte("name:p?/:w")) + "@127.0.0.1:1080", "https://name:p%3F%2F%3Aw@127.0.0.1:443"} {
		r := normalizeNodes([]byte(link))
		if len(r.Proxies) != 1 || r.Proxies[0]["password"] != "p?/:w" || r.Proxies[0]["skip-cert-verify"] == true {
			t.Fatal("credentials or TLS validation changed")
		}
	}
}
