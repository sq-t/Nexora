package outbound

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/dns"
	ovpn "github.com/metacubex/mihomo/transport/openvpn"
	D "github.com/miekg/dns"
	"golang.org/x/sync/semaphore"
)

func nexoraPush(t *testing.T, options string) *ovpn.PushReply {
	t.Helper()
	p, err := ovpn.ParsePushReply("PUSH_REPLY,ifconfig 10.8.0.2 255.255.255.0," + options)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestNexoraDNSSelection(t *testing.T) {
	o := &OpenVPN{option: &OpenVPNOption{UsePushedDNS: true, RemoteDnsResolve: true}, dns: []dns.NameServer{{Addr: "10.9.0.53:53"}}}
	pushed := nexoraPush(t, "dhcp-option DNS 10.1.0.53,dhcp-option DNS 10.1.0.53,dhcp-option DNS 10.1.0.54")
	servers := o.sessionServers(pushed)
	if len(servers) != 2 || servers[0].Addr != "10.1.0.53:53" || servers[1].Addr != "10.1.0.54:53" || servers[0].ProxyAdapter != o {
		t.Fatal(servers)
	}
	missing := nexoraPush(t, "dhcp-option DNS 0.0.0.0,dhcp-option DNS 127.0.0.1,dhcp-option DNS ::1")
	if s := o.sessionServers(missing); len(s) != 1 || s[0].Addr != "10.9.0.53:53" || o.dns[0].ProxyAdapter != nil {
		t.Fatal(s)
	}
	o.option.UsePushedDNS = false
	if s := o.sessionServers(pushed); len(s) != 1 || s[0].Addr != "10.9.0.53:53" {
		t.Fatal(s)
	}
	o.option.UsePushedDNS = true
	o.dns = nil
	if o.sessionResolver(missing) != nil {
		t.Fatal("stale DNS")
	}
	host := &C.Metadata{Host: "git.office.example"}
	if o.checkSessionDNS(host, nil) == nil || o.resolveUDP(context.Background(), host, nil) == nil {
		t.Fatal("global fallback")
	}
	if err := o.checkSessionDNS(&C.Metadata{DstIP: netip.MustParseAddr("10.0.0.9")}, nil); err != nil {
		t.Fatal(err)
	}
}

// The real resolver sends DNS through a memory-only OpenVPN packet connection.
type nexoraStack struct {
	ipStack
	server, answer string
	aaaa           atomic.Int32
}
type nexoraPacket struct {
	stack  *nexoraStack
	packet []byte
	peer   net.Addr
}

func (s *nexoraStack) ListenUDP(context.Context, string, netip.AddrPort) (net.PacketConn, error) {
	return &nexoraPacket{stack: s}, nil
}
func (p *nexoraPacket) Close() error { return nil }
func (p *nexoraPacket) LocalAddr() net.Addr {
	return &net.UDPAddr{IP: net.IPv4(10, 8, 0, 2), Port: 3456}
}
func (p *nexoraPacket) SetDeadline(time.Time) error      { return nil }
func (p *nexoraPacket) SetWriteDeadline(time.Time) error { return nil }
func (p *nexoraPacket) SetReadDeadline(time.Time) error  { return nil }
func (p *nexoraPacket) ReadFrom(b []byte) (int, net.Addr, error) {
	return copy(b, p.packet), p.peer, nil
}
func (p *nexoraPacket) WriteTo(b []byte, peer net.Addr) (int, error) {
	if peer.String() != p.stack.server+":53" {
		return 0, fmt.Errorf("unexpected DNS %s", peer)
	}
	var q, r D.Msg
	if err := q.Unpack(b); err != nil {
		return 0, err
	}
	if q.Question[0].Qtype == D.TypeAAAA {
		p.stack.aaaa.Add(1)
	}
	r.SetReply(&q)
	r.Answer = []D.RR{&D.A{Hdr: D.RR_Header{Name: q.Question[0].Name, Rrtype: D.TypeA, Class: D.ClassINET, Ttl: 120}, A: net.ParseIP(p.stack.answer)}}
	p.peer = peer
	var err error
	p.packet, err = r.Pack()
	return len(b), err
}
func TestNexoraIndependentResolversAndReconnect(t *testing.T) {
	newVPN := func(name string) *OpenVPN {
		return &OpenVPN{Base: NewBase(BaseOption{Name: name, UDP: true, Type: C.OpenVPN}), option: &OpenVPNOption{UsePushedDNS: true, RemoteDnsResolve: true}, running: true, runCtx: context.Background(), runLock: semaphore.NewWeighted(1)}
	}
	verify := func(o *OpenVPN, server, answer string) {
		t.Helper()
		o.tunDevice = &nexoraStack{server: server, answer: answer}
		o.resolver = o.sessionResolver(nexoraPush(t, "dhcp-option DNS "+server))
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		ips, err := o.resolver.LookupIP(ctx, "git.office.example")
		if o.tunDevice.(*nexoraStack).aaaa.Load() != 0 {
			t.Fatal("IPv4-only session queried AAAA")
		}
		if err != nil || len(ips) != 1 || ips[0].String() != answer {
			t.Fatalf("want %s, got %v, %v", answer, ips, err)
		}
	}
	a, b := newVPN("a"), newVPN("b")
	verify(a, "10.1.0.53", "10.1.2.3")
	verify(b, "10.2.0.53", "10.2.2.3")
	verify(a, "10.3.0.53", "10.3.2.3")
}

func TestNexoraPushedKeepalive(t *testing.T) {
	o := &OpenVPN{config: &ovpn.ClientConfig{}}
	push := nexoraPush(t, "ping 10,ping-restart 120")
	if a, b := o.sessionKeepalive(push); a != 10*time.Second || b != 120*time.Second {
		t.Fatal(a, b)
	}
	if a, b := o.sessionKeepalive(nexoraPush(t, "ping -10,ping-restart 0")); a != 0 || b != 0 {
		t.Fatal("invalid or stale timers", a, b)
	}
	o.config.PingInterval = 15 * time.Second
	if a, b := o.sessionKeepalive(push); a != 15*time.Second || b != 120*time.Second {
		t.Fatal(a, b)
	}
}

func TestNexoraSessionFamilies(t *testing.T) {
	o := &OpenVPN{option: &OpenVPNOption{UsePushedDNS: true, RemoteDnsResolve: true}}
	push := nexoraPush(t, "dhcp-option DNS 10.1.0.53")
	if _, ok := o.sessionResolver(push).(openVPNIPv4Resolver); !ok {
		t.Fatal("expected A-only resolver")
	}
	push.Prefixes = append(push.Prefixes, netip.MustParsePrefix("fd00::1/64"))
	if _, ok := o.sessionResolver(push).(openVPNIPv4Resolver); ok {
		t.Fatal("lost IPv6 on a dual-stack tunnel")
	}
}
