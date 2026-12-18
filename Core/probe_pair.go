package dialer

import (
	"context"
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
)

// Only the isolated preview gets this file. A health-check request cannot
// supply an address. Name and primary socket must match the installed entry.
type probePairKey struct{}
type ProbePair struct {
	primary, host, port string
	selected            atomic.Bool
}

var loadPairs sync.Once
var pairs map[string][2]string
var pairSlots = make(chan struct{}, 10)

func publishedPair(m map[string][2]string, name, address string) *ProbePair {
	pair, ok := m[name]
	if !ok || !strings.EqualFold(pair[0], address) {
		return nil
	}
	host, port, err := net.SplitHostPort(address)
	if err != nil || port == "" {
		return nil
	}
	other, altPort, err := net.SplitHostPort(pair[1])
	if err != nil || strings.EqualFold(host, other) {
		return nil
	}
	n, err := strconv.ParseUint(altPort, 10, 16)
	if err != nil || n == 0 || strconv.FormatUint(n, 10) != altPort {
		return nil
	}
	for _, h := range []string{host, other} {
		if !strings.Contains(h, ".") || strings.ContainsAny(h, " /:\r\n\t") || strings.HasSuffix(strings.ToLower(h), ".local") || net.ParseIP(h) != nil {
			return nil
		}
	}
	return &ProbePair{primary: address, host: other, port: altPort}
}

func WithProbePair(ctx context.Context, dir, name, address string) (context.Context, *ProbePair) {
	loadPairs.Do(func() {
		f := filepath.Join(dir, "probe-pairs.json")
		info, err := os.Lstat(f)
		if err != nil || !info.Mode().IsRegular() || info.Size() > 2<<20 || info.Mode().Perm()&0077 != 0 {
			return
		}
		b, err := os.ReadFile(f)
		var m map[string][2]string
		if err == nil && json.Unmarshal(b, &m) == nil {
			pairs = m
		}
	})
	p := publishedPair(pairs, name, address)
	if p == nil {
		return ctx, nil
	}
	return context.WithValue(ctx, probePairKey{}, p), p
}
func (p *ProbePair) Selected() bool { return p != nil && p.selected.Load() }

// Scope the alternate to the original outbound TCP socket, never the
// measurement destination, DNS, or a transport's unrelated connections.
func getPair(ctx context.Context, network, address string, opt option) *ProbePair {
	p, _ := ctx.Value(probePairKey{}).(*ProbePair)
	if p == nil || p.primary != address || (network != "tcp" && network != "tcp4") || opt.resolver != nil || opt.netDialer != nil {
		return nil
	}
	return p
}

func (p *ProbePair) lookup(ctx context.Context, exclude []netip.Addr) (netip.Addr, error) {
	q, cancel := context.WithTimeout(ctx, 700*time.Millisecond)
	defer cancel()
	addrs, err := resolver.LookupIPv4WithResolver(q, p.host, resolver.ProxyServerHostResolver)
	if err != nil {
		return netip.Addr{}, err
	}
	for _, ip := range addrs {
		if probeIP(ip.Unmap()) && !slices.Contains(exclude, ip.Unmap()) {
			return ip.Unmap(), nil
		}
	}
	return netip.Addr{}, ErrorNoIpAddress
}

// Resolve and dial at most one different published peer, with its published port.
// The second socket never receives a proxy header unless it is the winner.
func (p *ProbePair) compare(ctx context.Context, first netip.Addr, lead time.Duration,
	lookup func(context.Context) (netip.Addr, error),
	connect func(context.Context, netip.Addr) (net.Conn, error)) (net.Conn, error) {
	return probeDialWinner(ctx, first, lead, func(q context.Context) ([]netip.Addr, error) {
		select {
		case pairSlots <- struct{}{}:
		default:
			return nil, ErrorNoIpAddress
		}
		// Bound both DNS lookups and dials. Do not queue behind a saturated peer.
		defer func() { <-pairSlots }()
		ip, err := lookup(q)
		if err != nil || !probeIP(ip) || ip == first {
			return nil, ErrorNoIpAddress
		}
		return []netip.Addr{ip}, nil
	}, func(q context.Context, addr netip.Addr) (net.Conn, error) {
		if addr != first {
			select {
			case pairSlots <- struct{}{}:
			default:
				return nil, ErrorNoIpAddress
			}
			defer func() { <-pairSlots }()
		}
		return connect(q, addr)
	}, func() { p.selected.Store(true) })
}

func eligibleAddresses(ips []netip.Addr) bool {
	// A public AAAA record alongside A must not suppress the IPv4 peer.
	// Do not expand IPv6-only or non-public primary sets to another path.
	hasV4 := false
	for _, ip := range ips {
		if probeIP(ip) {
			hasV4 = true
			continue
		}
		if !ip.Is6() || ip.Zone() != "" || !globalV6.Contains(ip) ||
			documentationV6.Contains(ip) || documentationV6Alt.Contains(ip) ||
			specialV6.Contains(ip) || transitionV6.Contains(ip) {
			return false
		}
	}
	return hasV4
}

var (
	globalV6           = netip.MustParsePrefix("2000::/3")
	documentationV6    = netip.MustParsePrefix("2001:db8::/32")
	documentationV6Alt = netip.MustParsePrefix("3fff::/20")
	specialV6          = netip.MustParsePrefix("2001::/23")
	transitionV6       = netip.MustParsePrefix("2002::/16")
)

func publishedDial(ctx context.Context, p *ProbePair, network, port string, ips []netip.Addr, opt option) (net.Conn, error) {
	// The primary keeps its normal set of DNS answers and parallelism.
	// Exclude the entire set before dialing a second published hostname.
	lead := 12 * time.Millisecond
	// Different ports can represent distinct front ends. Use the normal
	// slow-dial threshold, and keep a healthy primary on its published port.
	if p.port != port {
		lead = normalProbeDelay
	}
	return p.compare(ctx, ips[0], lead, func(q context.Context) (netip.Addr, error) {
		return p.lookup(q, ips)
	}, func(q context.Context, addr netip.Addr) (net.Conn, error) {
		if addr == ips[0] {
			if network == "tcp" && (opt.prefer == 4 || opt.prefer == 6) {
				return dualStackDialContext(q, parallelDialContext, network, ips, port, opt)
			}
			return parallelDialContext(q, network, ips, port, opt)
		}
		return dialContext(q, network, addr, p.port, opt)
	})
}

func publishedDNSFallback(ctx context.Context, p *ProbePair, network, address string, opt option, original error) (net.Conn, error) {
	if address != p.primary || ctx.Err() != nil {
		return nil, original
	}
	select {
	case pairSlots <- struct{}{}:
	default:
		return nil, original
	}
	defer func() { <-pairSlots }()
	ip, err := p.lookup(ctx, nil)
	if err != nil {
		return nil, original
	}
	c, err := dialContext(ctx, network, ip, p.port, opt)
	if err != nil {
		return nil, original
	}
	p.selected.Store(true)
	return c, nil
}
