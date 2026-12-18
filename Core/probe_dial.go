package dialer

import (
	"context"
	"net"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
)

// Set only for explicit batch measurements, scoped to the proxy's own address.
type ProbeServerKey struct{}

func probeIP(ip netip.Addr) bool {
	if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return false
	}
	a := ip.As4()
	return a[0] != 0 && a[0] < 224 && !(a[0] == 100 && a[1] >= 64 && a[1] < 128) &&
		!(a[0] == 198 && (a[1] == 18 || a[1] == 19 || a[1] == 51 && a[2] == 100)) &&
		!(a[0] == 192 && a[1] == 0 && (a[2] == 0 || a[2] == 2)) &&
		!(a[0] == 203 && a[1] == 0 && a[2] == 113)
}

func probeHost(ctx context.Context, network, address string, ips []netip.Addr, opt option) string {
	server, _ := ctx.Value(ProbeServerKey{}).(string)
	if server == "" || server != address || network != "tcp" && network != "tcp4" ||
		len(ips) != 1 || !probeIP(ips[0]) || opt.resolver != nil || opt.netDialer != nil {
		return ""
	}
	host, _, err := net.SplitHostPort(address)
	if err != nil || !strings.Contains(host, ".") || strings.HasSuffix(strings.ToLower(host), ".local") {
		return ""
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return ""
	}
	return host
}

// Only race TCP establishment. Never send proxy credentials or test requests
// twice. Keep the original socket alive until success or the original deadline.
func probeDial(ctx context.Context, first netip.Addr, after time.Duration,
	lookup func(context.Context) ([]netip.Addr, error),
	connect func(context.Context, netip.Addr) (net.Conn, error)) (net.Conn, error) {
	return probeDialWinner(ctx, first, after, lookup, connect, nil)
}

func probeDialWinner(ctx context.Context, first netip.Addr, after time.Duration,
	lookup func(context.Context) ([]netip.Addr, error),
	connect func(context.Context, netip.Addr) (net.Conn, error), alternate func()) (net.Conn, error) {
	work, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan dialResult)
	send := func(res dialResult) {
		select {
		case results <- res:
		case <-work.Done():
			if res.Conn != nil {
				_ = res.Conn.Close()
			}
		}
	}
	go func() {
		c, err := connect(work, first)
		send(dialResult{Conn: c, error: err, isPrimary: true})
	}()
	timer := time.NewTimer(after)
	defer timer.Stop()
	started, finished := false, false
	var primaryErr error
	start := func() {
		started = true
		go func() {
			query, stop := context.WithTimeout(work, 600*time.Millisecond)
			ips, _ := lookup(query)
			stop()
			for _, ip := range ips {
				if ip != first && probeIP(ip) && work.Err() == nil {
					c, err := connect(work, ip)
					send(dialResult{Conn: c, error: err})
					return
				}
			}
			send(dialResult{error: ErrorNoIpAddress})
		}()
	}
	for {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-timer.C:
			if !started {
				start()
			}
		case result := <-results:
			if result.error == nil {
				if !result.isPrimary && alternate != nil {
					alternate()
				}
				return result.Conn, nil
			}
			if result.isPrimary {
				primaryErr = result.error
				if !started {
					start()
				}
			} else {
				finished = true
			}
			if finished && primaryErr != nil {
				return nil, primaryErr
			}
		}
	}
}

// Share only a short-lived congestion signal between ports on the same
// resolved gateway. Never pin the winner or carry a DNS answer to a new dial.
type probePath struct {
	host string
	ip   netip.Addr
}

type probeWindow struct {
	until        time.Time
	slow, trials int
	wins, losses int
}

type probeTimings struct {
	sync.Mutex
	paths map[probePath]probeWindow
}

const normalProbeDelay = 550 * time.Millisecond
const earlyProbeDelay = 10 * time.Millisecond

func (p *probeTimings) delay(key probePath, now time.Time) time.Duration {
	p.Lock()
	defer p.Unlock()
	w := p.paths[key]
	// Three exploratory checks, then a limited extension only for a path
	// where a second DNS answer has actually won at least twice. Re-resolve
	// on each check. Never substitute a peer learned on another hostname.
	extend := w.wins >= 2 && w.losses < 2 && w.trials < 15
	if now.Before(w.until) && w.slow >= 2 && (w.trials < 3 || extend) {
		w.trials++
		p.paths[key] = w
		return earlyProbeDelay
	}
	return normalProbeDelay
}

func (p *probeTimings) outcome(key probePath, start time.Time, alternate bool) {
	p.Lock()
	defer p.Unlock()
	w, ok := p.paths[key]
	// Do not use a late dial from an expired observation window.
	if !ok || start.Before(w.until.Add(-10*time.Second)) {
		return
	}
	if alternate {
		w.wins++
		w.losses = 0
	} else {
		w.losses++
	}
	p.paths[key] = w
}

func (p *probeTimings) record(key probePath, now time.Time, elapsed time.Duration) {
	p.Lock()
	defer p.Unlock()
	w := p.paths[key]
	if !now.Before(w.until) {
		if elapsed < 90*time.Millisecond {
			return
		}
		if p.paths == nil {
			p.paths = make(map[probePath]probeWindow)
		}
		if len(p.paths) >= 32 {
			for k, v := range p.paths {
				if !now.Before(v.until) {
					delete(p.paths, k)
				}
			}
			if len(p.paths) >= 32 {
				return
			}
		}
		w = probeWindow{until: now.Add(10 * time.Second)}
	}
	if elapsed >= 90*time.Millisecond {
		w.slow++
	} else {
		w.slow = 0
	}
	p.paths[key] = w
}

var batchTimings probeTimings

func probeAlternate(ctx context.Context, network, host, port string, ip netip.Addr, opt option) (net.Conn, error) {
	key := probePath{host, ip}
	started := time.Now()
	after := batchTimings.delay(key, started)
	conn, err := probeDial(ctx, ip, after, func(q context.Context) ([]netip.Addr, error) {
		return resolver.LookupIPv4WithResolver(q, host, resolver.DefaultResolver)
	}, func(c context.Context, addr netip.Addr) (net.Conn, error) {
		start := time.Now()
		conn, err := dialContext(c, network, addr, port, opt)
		if addr == ip && err == nil && c.Err() == nil {
			now := time.Now()
			batchTimings.record(key, now, now.Sub(start))
		}
		return conn, err
	})
	if after == earlyProbeDelay {
		other := false
		if err == nil {
			if peer, ok := conn.RemoteAddr().(*net.TCPAddr); ok {
				addr := peer.AddrPort().Addr().Unmap()
				other = probeIP(addr) && addr != ip
			}
		}
		batchTimings.outcome(key, started, other)
	}
	return conn, err
}
