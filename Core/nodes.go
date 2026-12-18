package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/common/convert"
	"github.com/metacubex/mihomo/log"
	"go.yaml.in/yaml/v3"
)

// Read only node entries, never load routing directives, listeners, or provider
// URLs from the remote document. Do not include raw parser errors in the reply.
type importResult struct {
	Proxies     []map[string]any `json:"proxies"`
	Skipped     int              `json:"skipped"`
	Format      string           `json:"format"`
	Invalid     int              `json:"invalid"`
	Unsupported int              `json:"unsupported"`
}

func normalizeNodes(input []byte) (out importResult) {
	out.Proxies = []map[string]any{}
	raw := bytes.TrimSpace(bytes.TrimPrefix(input, []byte{0xef, 0xbb, 0xbf}))
	if !bytes.Contains(raw, []byte(":")) {
		cleaned := strings.Join(strings.Fields(string(raw)), "")
		cleaned = strings.TrimRight(cleaned, "=")
		cleaned = strings.NewReplacer("-", "+", "_", "/").Replace(cleaned)
		if decoded, e := base64.RawStdEncoding.DecodeString(cleaned); e == nil {
			raw = bytes.TrimSpace(decoded)
			out.Format = "base64-"
		}
	}
	names := make(map[string]bool)
	add := func(m map[string]any) {
		out.Skipped++
		defer func() {
			if recover() != nil {
				out.Invalid++
			}
		}()
		typ, _ := m["type"].(string)
		typ = strings.ToLower(typ)
		switch typ {
		case "ss", "ssr", "vmess", "vless", "trojan", "socks5", "http", "hysteria", "hysteria2", "tuic", "anytls", "mieru", "shadowquic", "snell":
		default:
			out.Unsupported++
			return
		}
		server, _ := m["server"].(string)
		port, err := strconv.Atoi(fmt.Sprint(m["port"]))
		if strings.TrimSpace(server) == "" || (typ != "mieru" && (err != nil || port < 1 || port > 65535)) {
			out.Invalid++
			return
		}
		m["type"] = typ
		for _, k := range []string{"dialer-proxy", "interface-name", "routing-mark"} {
			delete(m, k)
		}
		name, _ := m["name"].(string)
		name = strings.TrimSpace(name)
		if name == "" {
			name = strings.ToUpper(typ) + " " + strconv.Itoa(len(out.Proxies)+1)
		}
		for _, word := range []string{"剩余流量", "套餐到期", "距离下次重置", "流量重置", "订阅到期", "过期时间"} {
			if strings.Contains(name, word) {
				return
			}
		}
		base := name
		for n := 2; names[name]; n++ {
			name = fmt.Sprintf("%s (%d)", base, n)
		}
		m["name"] = name
		p, err := adapter.ParseProxy(m)
		if err != nil {
			out.Invalid++
			return
		}
		_ = p.Close()
		if _, err = json.Marshal(m); err != nil {
			out.Invalid++
			return
		}
		names[name] = true
		out.Proxies = append(out.Proxies, m)
		out.Skipped--
	}
	var doc yaml.Node
	if yaml.Unmarshal(raw, &doc) == nil && len(doc.Content) > 0 {
		root := doc.Content[0]
		if root.Kind == yaml.MappingNode {
			for i := 0; i+1 < len(root.Content); i += 2 {
				if root.Content[i].Value == "proxies" {
					root = root.Content[i+1]
					break
				}
			}
		}
		if root.Kind == yaml.SequenceNode {
			out.Format += "yaml"
			for _, entry := range root.Content {
				var m map[string]any
				if entry.Decode(&m) != nil {
					out.Skipped++
					continue
				}
				add(m)
			}
			return
		}
	}
	out.Format += "links"
	for _, line := range bytes.Split(raw, []byte("\n")) {
		line = bytes.TrimSpace(line)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		func() {
			defer func() {
				if recover() != nil {
					out.Skipped++
				}
			}()
			proxies, err := convert.ConvertsV2Ray(line)
			if err != nil {
				out.Skipped++
				return
			}
			for _, m := range proxies {
				// Preserve URL-escaped credentials and URL-safe Base64 user info.
				if m["type"] == "socks5" || m["type"] == "http" {
					u, err := url.Parse(string(line))
					if err != nil {
						out.Skipped++
						return
					}
					delete(m, "skip-cert-verify")
					if u.User != nil {
						user := u.User.Username()
						pass, ok := u.User.Password()
						if !ok {
							if decoded, err := convert.TryDecodeBase64(user); err == nil && bytes.Contains(decoded, []byte(":")) {
								user, pass, _ = strings.Cut(string(decoded), ":")
							}
						}
						m["username"] = user
						m["password"] = pass
					}
				}
				add(m)
			}
		}()
	}
	return
}

func importNodes() {
	log.SetLevel(log.SILENT)
	buf, err := io.ReadAll(io.LimitReader(os.Stdin, 8<<20+1))
	if err != nil || len(buf) > 8<<20 {
		os.Exit(1)
	}
	if json.NewEncoder(os.Stdout).Encode(normalizeNodes(buf)) != nil {
		os.Exit(1)
	}
}
