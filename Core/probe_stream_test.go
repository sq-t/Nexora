package outbound

import (
	"bytes"
	"context"
	"io"
	"net"
	"testing"

	C "github.com/metacubex/mihomo/constant"
)

type probeSink struct {
	net.Conn
	writes [][]byte
	short  int
}

func (c *probeSink) Write(p []byte) (int, error) {
	c.writes = append(c.writes, bytes.Clone(p))
	if c.short != 0 {
		return c.short, nil
	}
	return len(p), nil
}

func TestNexoraProbeHeader(t *testing.T) {
	proxy := &Trojan{option: &TrojanOption{}}
	meta := &C.Metadata{Host: "test.invalid", DstPort: 443, NetWork: C.TCP}
	plain, combined := new(probeSink), new(probeSink)
	if _, err := proxy.streamConnContext(context.Background(), plain, meta); err != nil || len(plain.writes) != 1 {
		t.Fatal("normal TCP must not wait for payload")
	}
	ctx := context.WithValue(context.Background(), ProbeHeaderKey{}, true)
	c, err := proxy.streamConnContext(ctx, combined, meta)
	if err != nil || len(combined.writes) != 0 {
		t.Fatal("retry must wait for first write")
	}
	if _, err = c.Write(nil); err != nil || len(combined.writes) != 0 {
		t.Fatal("empty write")
	}
	for _, data := range []string{"hello", "next"} {
		if n, e := c.Write([]byte(data)); e != nil || n != len(data) {
			t.Fatalf("write n=%d err=%v", n, e)
		}
	}
	if len(combined.writes) != 2 || !bytes.Equal(combined.writes[0], append(plain.writes[0], []byte("hello")...)) || string(combined.writes[1]) != "next" {
		t.Fatal("stream mismatch")
	}
	for _, i := range []int{1, 4} {
		short := &probeHeaderConn{Conn: &probeSink{short: i}, header: []byte("abc")}
		if n, e := short.Write([]byte("xyz")); e != io.ErrShortWrite || n != i/4 {
			t.Fatalf("short write n=%d err=%v", n, e)
		}
	}
}
