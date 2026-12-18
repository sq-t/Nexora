// The signed macOS app controls this child through stdin. The system extension
// has no file access to profiles. It connects over loopback, pins this run's
// certificate and proves possession of the single-session capability.
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/transport/socks5"
	"github.com/metacubex/mihomo/tunnel"
	D "github.com/miekg/dns"
)

func nativeFrame(r io.Reader, max uint32) ([]byte, error) {
	var n uint32
	if binary.Read(r, binary.BigEndian, &n) != nil || n == 0 || n > max {
		return nil, errors.New("bad frame")
	}
	b := make([]byte, n)
	_, err := io.ReadFull(r, b)
	return b, err
}
func nativeSend(w io.Writer, b []byte) error {
	if err := binary.Write(w, binary.BigEndian, uint32(len(b))); err != nil {
		return err
	}
	_, err := w.Write(b)
	return err
}

func nativeRun() error {
	var token [32]byte
	if _, err := io.ReadFull(os.Stdin, token[:]); err != nil {
		return err
	}
	routes, err := nativeFrame(os.Stdin, 1<<20)
	if err != nil {
		return err
	}
	config, err := nativeFrame(os.Stdin, 32<<20)
	if err != nil {
		return err
	}
	if err = hub.Parse(config); err != nil {
		return err
	}
	defer executor.Shutdown()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Minute), NotAfter: time.Now().AddDate(1, 0, 0),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)},
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &key.PublicKey, key)
	if err != nil {
		return err
	}
	ln, err := tls.Listen("tcp4", "127.0.0.1:0", &tls.Config{
		MinVersion: tls.VersionTLS13, SessionTicketsDisabled: true,
		Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}},
	})
	if err != nil {
		return err
	}
	defer ln.Close()
	// The GUI closing its write end (including abnormal termination) revokes
	// the session. No polling, network probe or persistent helper is needed.
	go func() { var b [1]byte; _, _ = os.Stdin.Read(b[:]); ln.Close() }()
	fmt.Printf("NXREADY %d %x\n", ln.Addr().(*net.TCPAddr).Port, sha256.Sum256(der))
	handshakes := make(chan struct{}, 64)
	for {
		c, err := ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		handshakes <- struct{}{}
		go func() {
			defer c.Close()
			c.SetDeadline(time.Now().Add(6 * time.Second))
			var hello [33]byte
			_, err := io.ReadFull(c, hello[:])
			<-handshakes
			if err != nil || subtle.ConstantTimeCompare(hello[:32], token[:]) != 1 {
				return
			}
			if _, err = c.Write([]byte{1}); err != nil {
				return
			}
			switch hello[32] {
			case 0:
				if nativeSend(c, routes) != nil {
					return
				}
				c.SetDeadline(time.Time{})
				var b [1]byte
				c.Read(b[:])
			case 1:
				b, err := nativeFrame(c, 259)
				target := socks5.SplitAddr(b)
				if err != nil || len(target) != len(b) || len(target) == 0 || (target[0] == 3 && target[1] == 0) {
					return
				}
				c.SetDeadline(time.Time{})
				tunnel.Tunnel.HandleTCPConn(inbound.NewSocket(target, c, C.TUN))
			case 2:
				c.SetDeadline(time.Time{})
				nativeUDP(c)
			case 3:
				nativeDNS(c)
			}
		}()
	}
}

type nativeUDPStream struct {
	net.Conn
	mu sync.Mutex
}
type nativeDatagram struct {
	*nativeUDPStream
	addr    socks5.Addr
	payload []byte
}

func (d *nativeDatagram) Data() []byte        { return d.payload }
func (d *nativeDatagram) Drop()               { d.payload = nil }
func (d *nativeDatagram) LocalAddr() net.Addr { return d.RemoteAddr() }
func (d *nativeDatagram) WriteBack(data []byte, src net.Addr) (int, error) {
	target := socks5.ParseAddrToSocksAddr(src)
	if len(target) == 0 {
		target = d.addr
	}
	frame := make([]byte, len(target)+len(data))
	copy(frame, target)
	copy(frame[len(target):], data)
	d.mu.Lock()
	defer d.mu.Unlock()
	d.SetWriteDeadline(time.Now().Add(15 * time.Second))
	if err := nativeSend(d, frame); err != nil {
		return 0, err
	}
	return len(data), nil
}
func nativeUDP(c net.Conn) {
	stream := &nativeUDPStream{Conn: c}
	for {
		b, err := nativeFrame(c, 65535+259)
		addr := socks5.SplitAddr(b)
		if err != nil || len(addr) == 0 || (addr[0] == 3 && addr[1] == 0) || len(b)-len(addr) > 65535 {
			return
		}
		d := &nativeDatagram{stream, addr, b[len(addr):]}
		tunnel.Tunnel.HandleUDPPacket(inbound.NewPacket(addr, d, C.TUN))
	}
}
func nativeDNS(c net.Conn) {
	packet, err := nativeFrame(c, 65535)
	if err != nil {
		return
	}
	var req D.Msg
	if req.Unpack(packet) != nil || req.Response || len(req.Question) != 1 {
		return
	}
	var answer []byte
	switch req.Question[0].Qtype {
	case D.TypeA, D.TypeAAAA, D.TypeHTTPS, D.TypeSVCB:
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		answer, err = resolver.RelayDnsPacket(ctx, packet, nil)
	default:
		// Never forward internal SRV/TXT or other queries to a public resolver.
		answer, err = new(D.Msg).SetReply(&req).Pack()
	}
	if err == nil {
		_ = nativeSend(c, answer)
	}
}
