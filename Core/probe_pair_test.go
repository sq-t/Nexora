package dialer

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestNexoraPairIdentity(t *testing.T) {
	a := "primary.example:443"
	m := map[string][2]string{"id": {a, "other.example:8443"}}
	p := publishedPair(m, "id", a)
	if p == nil || p.host != "other.example" || p.port != "8443" || publishedPair(m, "unknown", a) != nil || publishedPair(m, "id", "primary.example:8443") != nil {
		t.Fatal("identity")
	}
	for _, v := range []string{"primary.example:80", "other.example", "other.example:0", "other.example:65536", "other.example:tls", "x.local:443", "127.0.0.1:80", "other example.org:80"} {
		m["id"] = [2]string{a, v}
		if publishedPair(m, "id", a) != nil {
			t.Fatal("bad candidate")
		}
	}
	ctx := context.WithValue(context.Background(), probePairKey{}, p)
	if getPair(ctx, "tcp", a, option{}) != p || getPair(ctx, "udp", a, option{}) != nil ||
		getPair(ctx, "tcp", "test.example:443", option{}) != nil || getPair(context.Background(), "tcp", a, option{}) != nil {
		t.Fatal("scope")
	}
}

func TestNexoraPrivatePairFile(t *testing.T) {
	// Each preview runs in its own process. Simulate separate previews.
	reset := func() { loadPairs = sync.Once{}; pairs = nil }
	defer reset()
	dir := t.TempDir()
	file := filepath.Join(dir, "probe-pairs.json")
	data := []byte(`{"id":["primary.example:443","peer.example:8443"]}`)
	if err := os.WriteFile(file, data, 0600); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []os.FileMode{0644, 0600} {
		reset()
		if err := os.Chmod(file, mode); err != nil {
			t.Fatal(err)
		}
		const addr = "primary.example:443"
		ctx, pair := WithProbePair(context.Background(), dir, "id", addr)
		if (pair != nil) != (mode == 0600) || getPair(ctx, "tcp", addr, option{}) != pair {
			t.Fatal("private file check")
		}
		if pair != nil && (pair.host != "peer.example" || pair.port != "8443" || pair.Selected()) {
			t.Fatal("unverified endpoint")
		}
	}
}

func TestNexoraPairWinner(t *testing.T) {
	a := netip.MustParseAddr("1.1.1.1")
	b := netip.MustParseAddr("8.8.8.8")
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	for _, ip := range []netip.Addr{b, a, netip.MustParseAddr("10.0.0.1")} {
		p := &ProbePair{}
		client, server := net.Pipe()
		failed := errors.New("original")
		c, e := p.compare(ctx, a, time.Hour, func(context.Context) (netip.Addr, error) { return ip, nil }, func(_ context.Context, target netip.Addr) (net.Conn, error) {
			if target == a {
				return nil, failed
			}
			if target != b {
				t.Error("forbidden target")
			}
			return client, nil
		})
		if ip == b && (e != nil || c != client || !p.Selected()) {
			t.Fatal("missed alternate")
		}
		if ip != b && (e != failed || c != nil || p.Selected()) {
			t.Fatal("invalid winner")
		}
		client.Close()
		server.Close()
	}
	p := &ProbePair{}
	client, server := net.Pipe()
	defer client.Close()
	defer server.Close()
	c, e := p.compare(ctx, a, time.Hour, func(context.Context) (netip.Addr, error) { t.Error("healthy"); return b, nil }, func(context.Context, netip.Addr) (net.Conn, error) { return client, nil })
	if e != nil || c != client || p.Selected() {
		t.Fatal("original winner")
	}
}

func TestNexoraMultiPair(t *testing.T) {
	a := netip.MustParseAddr("1.1.1.1")
	b := netip.MustParseAddr("8.8.8.8")
	if !eligibleAddresses([]netip.Addr{a, b}) || eligibleAddresses(nil) || eligibleAddresses([]netip.Addr{a, netip.MustParseAddr("127.0.0.1")}) {
		t.Fatal("mixed or empty DNS answers")
	}
	v6 := netip.MustParseAddr("2606:4700:4700::1111")
	if !eligibleAddresses([]netip.Addr{a, v6}) || !eligibleAddresses([]netip.Addr{v6, a}) ||
		eligibleAddresses([]netip.Addr{v6}) {
		t.Fatal("dual stack answer eligibility")
	}
	for _, h := range []string{"::1", "fc00::2", "fe80::2", "2001:db8::80", "3fff::80", "2002::1", "2001::1", "::", "ff02::1"} {
		if eligibleAddresses([]netip.Addr{a, netip.MustParseAddr(h)}) {
			t.Fatalf("unexpected eligibility with %s", h)
		}
	}
}
