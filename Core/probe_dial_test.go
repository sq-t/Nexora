package dialer

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"
)

func TestNexoraProbeScope(t *testing.T) {
	server := "edge.example:443"
	ctx := context.WithValue(context.Background(), ProbeServerKey{}, server)
	ips := []netip.Addr{netip.MustParseAddr("1.1.1.1")}
	if probeHost(ctx, "tcp", server, ips, option{}) != "edge.example" ||
		probeHost(ctx, "udp", server, ips, option{}) != "" ||
		probeHost(ctx, "tcp", "wrong.example:443", ips, option{}) != "" ||
		probeHost(context.Background(), "tcp", server, ips, option{}) != "" ||
		probeHost(ctx, "tcp", server, append(ips, ips...), option{}) != "" {
		t.Fatal("scope")
	}
	for _, ip := range []string{"198.18.0.2", "127.0.0.1", "192.168.0.1", "169.254.1.2", "100.64.0.2", "203.0.113.5", "::1", "224.1.1.1", "0.0.0.1", "10.2.3.4"} {
		if probeIP(netip.MustParseAddr(ip)) {
			t.Fatal(ip)
		}
	}
}
func TestNexoraProbeDial(t *testing.T) {
	first := netip.MustParseAddr("1.1.1.1")
	other := netip.MustParseAddr("8.8.8.8")
	var queries, attempts atomic.Int32
	lookup := func(_ context.Context) ([]netip.Addr, error) {
		queries.Add(1)
		return []netip.Addr{first, netip.MustParseAddr("198.18.1.2"), other, netip.MustParseAddr("8.8.4.4")}, nil
	}
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	c, e := probeDial(ctx, first, time.Minute, lookup, func(context.Context, netip.Addr) (net.Conn, error) { return a, nil })
	if c != a || e != nil || queries.Load() != 0 {
		t.Fatal("healthy path issued extra query")
	}
	done := make(chan struct{})
	c, e = probeDial(ctx, first, time.Millisecond, lookup, func(ctx context.Context, ip netip.Addr) (net.Conn, error) {
		attempts.Add(1)
		if ip == other {
			return b, nil
		}
		<-ctx.Done()
		close(done)
		return nil, ctx.Err()
	})
	if c != b || e != nil || queries.Load() != 1 {
		t.Fatal("alternate")
	}
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("loser not cancelled")
	}
	if attempts.Load() != 2 {
		t.Fatal("unexpected attempts")
	}
	fail := errors.New("original failed")
	c, e = probeDial(ctx, first, time.Minute, lookup, func(ctx context.Context, ip netip.Addr) (net.Conn, error) {
		if ip == first {
			return nil, fail
		}
		return nil, errors.New("alternate failed")
	})
	if e != fail || c != nil {
		t.Fatal("preserve original failure")
	}
	c, e = probeDial(ctx, first, time.Millisecond, lookup, func(ctx context.Context, ip netip.Addr) (net.Conn, error) {
		if ip == first {
			time.Sleep(15 * time.Millisecond)
			return a, nil
		}
		return nil, errors.New("failed")
	})
	if e != nil || c != a {
		t.Fatal("do not cut short slow original")
	}
}

func TestNexoraProbeTimings(t *testing.T) {
	var p probeTimings
	key := probePath{"edge.example", netip.MustParseAddr("1.1.1.1")}
	now := time.Unix(500, 0)
	slow := 120 * time.Millisecond
	p.record(key, now, slow)
	p.record(key, now, time.Millisecond)
	p.record(key, now, slow)
	if p.delay(key, now) != normalProbeDelay {
		t.Fatal("one slow dial")
	}
	p.record(key, now, slow)
	changed := probePath{key.host, netip.MustParseAddr("8.8.8.8")}
	if p.delay(changed, now) != normalProbeDelay || p.delay(probePath{"b.example", key.ip}, now) != normalProbeDelay {
		t.Fatal("signal left the original path")
	}
	for i := 0; i < 3; i++ {
		if p.delay(key, now) != earlyProbeDelay {
			t.Fatal("expected bounded early trial")
		}
	}
	if p.delay(key, now) != normalProbeDelay {
		t.Fatal("trial budget")
	}
	p.record(changed, now, slow)
	p.record(changed, now, slow)
	now = now.Add(11 * time.Second)
	if p.delay(changed, now) != normalProbeDelay {
		t.Fatal("expiry")
	}
	for i := 0; i < 100; i++ {
		p.record(probePath{string(rune('A' + i)), key.ip}, now, slow)
	}
	if len(p.paths) != 32 {
		t.Fatal("table limit")
	}
	now = now.Add(11 * time.Second)
	p.record(key, now, slow)
	if len(p.paths) != 1 {
		t.Fatal("expired paths retained")
	}
}

func TestNexoraProbeExtension(t *testing.T) {
	key := probePath{"edge.example", netip.MustParseAddr("1.1.1.1")}
	now := time.Unix(500, 0)
	for _, limit := range []int{3, 5, 15} {
		var p probeTimings
		for i := 0; i < 2; i++ {
			p.record(key, now, 110*time.Millisecond)
		}
		for i := 0; i < limit; i++ {
			if p.delay(key, now) != earlyProbeDelay {
				t.Fatalf("stopped early at %d/%d", i, limit)
			}
			p.outcome(key, now, i == 0 || limit == 15 || limit == 5 && i < 3)
		}
		if p.delay(key, now) != normalProbeDelay {
			t.Fatalf("exceeded %d", limit)
		}
		p.record(key, now.Add(11*time.Second), 100*time.Millisecond)
		p.outcome(key, now, true)
		if p.paths[key].wins != 0 {
			t.Fatal("late result leaked into another window")
		}
	}
}
