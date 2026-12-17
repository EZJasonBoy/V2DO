package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type request struct {
	Network    int64             `json:"network"`
	Diagnostic bool              `json:"diagnostic"`
	URL        string            `json:"url"`
	Method     string            `json:"method"`
	Headers    map[string]string `json:"headers"`
	Body       string            `json:"body"`
}
type response struct {
	ConfigMs   int64    `json:"configMs,omitempty"`
	ConnectMs  int64    `json:"connectMs,omitempty"`
	Reused     bool     `json:"reused,omitempty"`
	BeforeSend bool     `json:"beforeSend,omitempty"`
	Protocol   string   `json:"protocol,omitempty"`
	Atlas      bool     `json:"atlas,omitempty"`
	Stage      string   `json:"stage,omitempty"`
	Status     int      `json:"status"`
	Body       string   `json:"body"`
	Location   string   `json:"location"`
	RetryAfter string   `json:"retryAfter,omitempty"`
	Cookies    []string `json:"cookies"`
	Error      string   `json:"error"`
	ECH        bool     `json:"ech"`
}
type answer struct {
	TTL  int    `json:"TTL"`
	Type int    `json:"type"`
	Data string `json:"data"`
}
type dnsResponse struct {
	Status int      `json:"Status"`
	Answer []answer `json:"Answer"`
}
type config struct {
	atlas     bool
	ech       []byte
	ips       []string
	expiry    time.Time
	preferred string
}

var once sync.Once
var roots *x509.CertPool
var rootErr error

func systemRoots() (*x509.CertPool, error) {
	once.Do(func() {
		roots = x509.NewCertPool()
		count := 0
		for _, dir := range []string{"/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"} {
			entries, err := os.ReadDir(dir)
			if err != nil {
				continue
			}
			for _, entry := range entries {
				if entry.IsDir() {
					continue
				}
				data, err := os.ReadFile(dir + "/" + entry.Name())
				if err == nil && roots.AppendCertsFromPEM(data) {
					count++
				}
			}
		}
		if count == 0 {
			rootErr = errors.New("system trust store unavailable")
		}
	})
	return roots, rootErr
}

var cfRanges = []string{"173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22", "141.101.64.0/18", "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20", "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13", "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22"}

func isCloudflare(ip net.IP) bool {
	for _, cidr := range cfRanges {
		_, block, e := net.ParseCIDR(cidr)
		if e == nil && block.Contains(ip) {
			return true
		}
	}
	return false
}

func lookupOne(ctx context.Context, base, host, kind string, pool *x509.CertPool) ([]answer, error) {
	u, err := url.Parse(base)
	if err != nil {
		return nil, err
	}
	q := u.Query()
	q.Set("name", host)
	q.Set("type", kind)
	u.RawQuery = q.Encode()
	transport := &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}, Proxy: http.ProxyFromEnvironment}
	client := &http.Client{Timeout: 12 * time.Second, Transport: transport}
	defer transport.CloseIdleConnections()
	req, err := http.NewRequestWithContext(ctx, "GET", u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/dns-json")
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return nil, errors.New("secure DNS unavailable")
	}
	var data dnsResponse
	if err = json.NewDecoder(io.LimitReader(res.Body, 128*1024)).Decode(&data); err != nil || data.Status != 0 {
		return nil, errors.New("secure DNS response invalid")
	}
	for _, a := range data.Answer {
		if kind == "HTTPS" && a.Type == 65 && strings.Contains(a.Data, "ech=") {
			return data.Answer, nil
		}
		if kind == "A" && a.Type == 1 {
			ip := net.ParseIP(a.Data)
			if ip != nil && ip.To4() != nil && isCloudflare(ip) {
				return data.Answer, nil
			}
		}
	}
	return nil, errors.New("secure DNS returned no usable records")
}
func lookup(parent context.Context, host, kind string, pool *x509.CertPool) ([]answer, error) {
	providers := []string{"https://dns.google/resolve", "https://cloudflare-dns.com/dns-query", "https://dns.alidns.com/resolve"}
	ctx, cancel := context.WithTimeout(parent, 14*time.Second)
	defer cancel()
	type dnsResult struct {
		answers []answer
		err     error
	}
	results := make(chan dnsResult, len(providers))
	for _, provider := range providers {
		go func(p string) { a, e := lookupOne(ctx, p, host, kind, pool); results <- dnsResult{a, e} }(provider)
	}
	var last error
	for range providers {
		select {
		case r := <-results:
			if r.err == nil {
				return r.answers, nil
			}
			last = r.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return nil, last
}

func (p *networkPool) getConfig(ctx context.Context, host string, pool *x509.CertPool, atlasOnly bool) (*config, error) {
	started := time.Now()
	defer func() {
		if t, _ := ctx.Value(timingKey{}).(*dialTiming); t != nil {
			t.configMs.Add(time.Since(started).Milliseconds())
		}
	}()
	return p.resolve(ctx, queryKey{host, atlasOnly}, func() (*config, error) {
		var item *config
		var err error
		if !atlasOnly {
			dnsCtx, cancel := context.WithTimeout(ctx, 3500*time.Millisecond)
			item, err = dnsConfig(dnsCtx, host, pool)
			cancel()
		}
		if (err != nil || atlasOnly) && host == "linux.do" {
			item, err = atlasConfig(ctx, pool)
		}
		return item, err
	})
}

func dnsConfig(ctx context.Context, host string, pool *x509.CertPool) (*config, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var a []answer
	var addressErr error
	done := make(chan struct{})
	go func() {
		defer close(done)
		a, addressErr = lookup(ctx, host, "A", pool)
	}()
	ttl := 600
	https, err := lookup(ctx, host, "HTTPS", pool)
	if err != nil {
		return nil, fmt.Errorf("HTTPS DNS: %w", err)
	}
	var ech []byte
	for _, r := range https {
		if r.Type != 65 {
			continue
		}
		for _, part := range strings.Fields(r.Data) {
			if strings.HasPrefix(part, "ech=") {
				decoded, err := base64.StdEncoding.DecodeString(strings.Trim(strings.TrimPrefix(part, "ech="), "\""))
				if err == nil && len(decoded) > 0 {
					ech = decoded
					ttl = min(ttl, r.TTL)
					break
				}
			}
		}
		if len(ech) > 0 {
			break
		}
	}
	if len(ech) == 0 {
		return nil, errors.New("ECH configuration unavailable")
	}
	<-done
	if addressErr != nil {
		return nil, fmt.Errorf("A DNS: %w", addressErr)
	}
	var ips []string
	for _, r := range a {
		ip := net.ParseIP(r.Data)
		if r.Type == 1 && ip != nil && ip.To4() != nil && isCloudflare(ip) {
			ttl = min(ttl, r.TTL)
			ips = append(ips, ip.String())
			if len(ips) == 4 {
				break
			}
		}
	}
	if len(ips) == 0 {
		return nil, errors.New("no public addresses")
	}
	return &config{ech: ech, ips: ips, expiry: time.Now().Add(time.Duration(max(0, ttl)) * time.Second)}, nil
}

func connect(ctx context.Context, host, ip string, cfg *config, pool *x509.CertPool) (*tls.Conn, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	dialer := &net.Dialer{}
	raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(ip, "443"))
	if err != nil {
		return nil, &stageError{"tcp", err}
	}
	conn := tls.Client(raw, &tls.Config{ServerName: host, RootCAs: pool, MinVersion: tls.VersionTLS13, NextProtos: []string{"h2", "http/1.1"}, EncryptedClientHelloConfigList: cfg.ech})
	if err = conn.HandshakeContext(ctx); err != nil {
		raw.Close()
		return nil, &stageError{"tls", err}
	}
	if !conn.ConnectionState().ECHAccepted {
		conn.Close()
		return nil, &stageError{"tls", errors.New("ECH not accepted")}
	}
	return conn, nil
}

type stageError struct {
	stage string
	error
}

func (e *stageError) Unwrap() error { return e.error }

func (p *networkPool) dialECH(ctx context.Context, host string, usedAtlas *atomic.Bool) (net.Conn, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	pool, err := systemRoots()
	if err != nil {
		return nil, err
	}
	cfg, err := p.getConfig(ctx, host, pool, false)
	if err != nil {
		var stage *stageError
		if errors.As(err, &stage) {
			return nil, err
		}
		return nil, &stageError{"dns", err}
	}
	conn, err := p.race(ctx, host, cfg, pool)
	if err != nil && host == "linux.do" && !cfg.atlas && ctx.Err() == nil {
		cfg, err = p.getConfig(ctx, host, pool, true)
		if err != nil {
			return nil, &stageError{"atlas", err}
		}
		conn, err = p.race(ctx, host, cfg, pool)
	}
	if usedAtlas != nil {
		usedAtlas.Store(cfg.atlas)
	}
	return conn, err
}

func (p *networkPool) race(ctx context.Context, host string, cfg *config, pool *x509.CertPool) (net.Conn, error) {
	type result struct {
		conn      *tls.Conn
		refreshed []byte
		ip        string
		err       error
	}
	results := make(chan result)
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	for _, ip := range cfg.ips {
		go func(ip string) {
			if cfg.preferred != "" && ip != cfg.preferred {
				select {
				case <-time.After(250 * time.Millisecond):
				case <-raceCtx.Done():
					return
				}
			}
			c, e := connect(raceCtx, host, ip, cfg, pool)
			var rejected *tls.ECHRejectionError
			var refreshed []byte
			if errors.As(e, &rejected) && len(rejected.RetryConfigList) > 0 {
				fresh := *cfg
				fresh.ech = rejected.RetryConfigList
				refreshed = fresh.ech
				c, e = connect(raceCtx, host, ip, &fresh, pool)
			}
			select {
			case results <- result{c, refreshed, ip, e}:
			case <-raceCtx.Done():
				if c != nil {
					c.Close()
				}
			}
		}(ip)
	}
	var lastErr error
	for range cfg.ips {
		var r result
		select {
		case r = <-results:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
		if r.err == nil {
			p.mu.Lock()
			if current := p.cache[host]; current != nil && current.expiry == cfg.expiry {
				if len(r.refreshed) > 0 {
					current.ech = r.refreshed
				}
				current.preferred = r.ip
			}
			p.mu.Unlock()
			return r.conn, nil
		}
		lastErr = r.err
	}
	p.mu.Lock()
	if current := p.cache[host]; current != nil && current.expiry == cfg.expiry {
		delete(p.cache, host)
	}
	p.mu.Unlock()
	return nil, fmt.Errorf("all ECH connections failed: %w", lastErr)
}

type timingKey struct{}
type dialTiming struct {
	configMs, connectMs atomic.Int64
	reused              atomic.Bool
}

func perform(in request) (out response) {
	fail := func() response {
		return response{Error: "ECH 连接失败，请检查网络或切换连接模式"}
	}
	target, err := url.Parse(in.URL)
	if err != nil || target.Scheme != "https" || (target.Host != "www.v2ex.com" && target.Host != "linux.do") || target.User != nil {
		return fail()
	}
	if in.Method != "GET" && in.Method != "POST" && in.Method != "PUT" && in.Method != "DELETE" {
		return fail()
	}
	body, err := base64.StdEncoding.DecodeString(in.Body)
	if err != nil || len(body) > 26*1024*1024 {
		return fail()
	}
	req, err := http.NewRequest(in.Method, target.String(), strings.NewReader(string(body)))
	if err != nil {
		return fail()
	}
	allowed := map[string]bool{"accept": true, "content-type": true, "x-csrf-token": true, "x-requested-with": true, "referer": true, "origin": true, "user-agent": true, "cookie": true}
	for key, value := range in.Headers {
		if allowed[strings.ToLower(key)] {
			req.Header.Set(key, value)
		}
	}
	timeout := 16 * time.Second
	if in.Diagnostic {
		timeout = 16 * time.Second
	}
	if in.Method != "GET" {
		timeout = 130 * time.Second
	}
	ctx, cancel := context.WithTimeout(req.Context(), timeout)
	defer cancel()
	timing := new(dialTiming)
	req = req.WithContext(context.WithValue(ctx, timingKey{}, timing))
	started := time.Now()
	defer func() {
		out.ConfigMs = timing.configMs.Load()
		out.ConnectMs = timing.connectMs.Load()
		out.Reused = timing.reused.Load()
	}()
	p := activePool(in.Network)
	var usedAtlas, connected atomic.Bool
	transport := p.transport
	if in.Diagnostic {
		// A fresh handshake proves the current route, independent of warm connections.
		transport = p.newTransport(&usedAtlas)
		defer transport.CloseIdleConnections()
	}
	// DNS and Atlas HTTP calls inherit the trace. Only count the forum's ECH connection.
	trace := &httptrace.ClientTrace{GotConn: func(info httptrace.GotConnInfo) {
		if conn, ok := info.Conn.(*tls.Conn); ok && conn.ConnectionState().ECHAccepted {
			connected.Store(true)
			timing.reused.Store(info.Reused)
			timing.connectMs.Store(time.Since(started).Milliseconds())
		}
	}}
	req = req.WithContext(httptrace.WithClientTrace(ctx, trace))
	client := &http.Client{Transport: transport, Timeout: timeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	res, err := client.Do(req)
	if err != nil {
		r := fail()
		var stage *stageError
		if errors.As(err, &stage) {
			r.Stage = stage.stage
			r.BeforeSend = !connected.Load()
		} else if errors.Is(err, context.DeadlineExceeded) {
			r.Stage = "timeout"
			r.BeforeSend = !connected.Load()
		}
		return r
	}
	defer res.Body.Close()
	bytes, err := io.ReadAll(io.LimitReader(res.Body, 48*1024*1024+1))
	if err != nil || len(bytes) > 48*1024*1024 {
		return fail()
	}
	return response{Protocol: res.Proto, Status: res.StatusCode, Body: base64.StdEncoding.EncodeToString(bytes), Location: res.Header.Get("Location"), RetryAfter: res.Header.Get("Retry-After"), Cookies: res.Header.Values("Set-Cookie"), ECH: true, Atlas: usedAtlas.Load()}
}

func main() {}
