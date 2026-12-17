package main

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestConcurrentLookupSharesFailureWithoutBlockingManualRetry(t *testing.T) {
	p := activePool(99)
	key := queryKey{"www.v2ex.com", false}
	entered, release := make(chan struct{}), make(chan struct{})
	first := make(chan error, 1)
	want := errors.New("no configuration")
	go func() {
		_, err := p.resolve(context.Background(), key, func() (*config, error) {
			close(entered)
			<-release
			return nil, want
		})
		first <- err
	}()
	<-entered
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	unexpected := func() (*config, error) { t.Fatal("extra lookup"); return nil, nil }
	if _, err := p.resolve(ctx, key, unexpected); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	go func() { time.Sleep(30 * time.Millisecond); close(release) }()
	if _, err := p.resolve(context.Background(), key, unexpected); err != want || <-first != want {
		t.Fatal("failure not shared")
	}
	cfg, err := p.resolve(context.Background(), key, func() (*config, error) { return &config{preferred: "test", expiry: time.Now().Add(time.Minute)}, nil })
	if err != nil || cfg.preferred != "test" {
		t.Fatal("manual retry suppressed")
	}
	cfg.preferred = "changed"
	if next, _ := p.resolve(context.Background(), key, unexpected); next.preferred != "test" {
		t.Fatal("shared mutable config")
	}
}

func TestPoolIsBoundToDefaultNetwork(t *testing.T) {
	first := activePool(42)
	if first.transport.DisableKeepAlives || first.transport.DisableCompression || !first.transport.ForceAttemptHTTP2 {
		t.Fatal("expected reusable HTTP/2 transport with compression")
	}
	first.cache["linux.do"] = &config{preferred: "192.0.2.10", expiry: time.Now().Add(time.Minute)}
	if activePool(42) != first {
		t.Fatal("same network lost its pool")
	}
	next := activePool(43)
	if next == first || len(next.cache) != 0 {
		t.Fatal("new network inherited previous routing")
	}
}

func TestInvalidDialTargetRejected(t *testing.T) {
	dial := activePool(44).transport.DialTLSContext
	for _, addr := range []string{"linux.do:80", "example.com:443", "invalid"} {
		if conn, err := dial(context.Background(), "tcp", addr); err == nil || conn != nil {
			t.Fatalf("accepted %q", addr)
		}
	}
}

func TestAtlasRouteExpiresAndKeepsTheEarlierDeadline(t *testing.T) {
	now := time.Unix(2000, 0)
	feed := atlasFeed{Generated: 1990, TTL: 120}
	feed.Routes = append(feed.Routes, struct {
		Name string
		V4   []string
		ECH  string
		TTL  int
	}{
		Name: "linux.do", V4: []string{"127.0.0.1", "104.16.1.1"}, ECH: "AAQBAgME", TTL: 60,
	})
	cfg, err := feed.linuxConfig(now)
	if err != nil || !cfg.atlas || cfg.expiry.Unix() != 2050 || len(cfg.ips) != 1 || cfg.ips[0] != "104.16.1.1" {
		t.Fatalf("bad route: %v %v", cfg, err)
	}
	if _, err := feed.linuxConfig(time.Unix(2050, 0)); err == nil {
		t.Fatal("accepted stale route")
	}
}
