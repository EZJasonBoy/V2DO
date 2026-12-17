package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"time"
)

const atlasURL = "https://atlas.1molchuan.top/v1/routes"

type atlasFeed struct {
	Generated int64
	TTL       int
	Routes    []struct {
		Name string
		V4   []string
		ECH  string
		TTL  int
	}
}

func atlasConfig(ctx context.Context, pool *x509.CertPool) (*config, error) {
	transport := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 6 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, atlasURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/json")
	res, err := client.Do(req)
	if err != nil {
		return nil, &stageError{"atlas", err}
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, &stageError{"atlas", errors.New("route feed unavailable")}
	}
	const maximum = 256 * 1024
	body, err := io.ReadAll(io.LimitReader(res.Body, maximum+1))
	if err != nil || len(body) > maximum {
		return nil, &stageError{"atlas", errors.New("invalid route feed")}
	}
	var feed atlasFeed
	if err := json.Unmarshal(body, &feed); err != nil {
		return nil, &stageError{"atlas", err}
	}
	return feed.linuxConfig(time.Now())
}

func (f atlasFeed) linuxConfig(now time.Time) (*config, error) {
	for _, route := range f.Routes {
		if route.Name != "linux.do" {
			continue
		}
		ttl := min(f.TTL, route.TTL, 600)
		if ttl <= 0 || f.Generated > now.Unix()+60 || f.Generated <= now.Unix()-int64(ttl) {
			continue
		}
		ech, err := base64.StdEncoding.DecodeString(route.ECH)
		if err != nil || len(ech) < 6 || int(binary.BigEndian.Uint16(ech)) != len(ech)-2 {
			continue
		}
		var ips []string
		for _, addr := range route.V4 {
			ip := net.ParseIP(addr)
			if ip == nil || ip.To4() == nil || !isCloudflare(ip) {
				continue
			}
			ips = append(ips, ip.String())
			if len(ips) == 4 {
				break
			}
		}
		if len(ips) > 0 {
			return &config{atlas: true, ech: ech, ips: ips, expiry: time.Unix(f.Generated+int64(ttl), 0)}, nil
		}
	}
	return nil, &stageError{"atlas", errors.New("no current route for linux.do")}
}
