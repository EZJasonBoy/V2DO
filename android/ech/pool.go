package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"time"
)

type networkPool struct {
	mu        sync.Mutex
	cache     map[string]*config
	queries   map[queryKey]*configQuery
	transport *http.Transport
}

type queryKey struct {
	host      string
	atlasOnly bool
}
type configQuery struct {
	done  chan struct{}
	value config
	err   error
}

// Only concurrent callers share failures. A later retry always gets a fresh
// chance and never waits on a lookup started on the previous VPN/network.
func (p *networkPool) resolve(ctx context.Context, key queryKey, lookup func() (*config, error)) (*config, error) {
	p.mu.Lock()
	if item := p.cache[key.host]; item != nil && (!key.atlasOnly || item.atlas) && time.Now().Before(item.expiry) {
		out := *item
		p.mu.Unlock()
		return &out, nil
	}
	if q := p.queries[key]; q != nil {
		p.mu.Unlock()
		select {
		case <-q.done:
			if q.err != nil {
				return nil, q.err
			}
			out := q.value
			return &out, nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	if p.queries == nil {
		p.queries = make(map[queryKey]*configQuery)
	}
	q := &configQuery{done: make(chan struct{})}
	p.queries[key] = q
	p.mu.Unlock()
	item, err := lookup()
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.queries, key)
	defer close(q.done)
	if err != nil {
		q.err = err
		return nil, err
	}
	p.cache[key.host] = item
	q.value = *item
	out := *item
	return &out, nil
}

var networks struct {
	sync.Mutex
	id      int64
	current *networkPool
}

func activePool(network int64) *networkPool {
	networks.Lock()
	defer networks.Unlock()
	if networks.current == nil || networks.id != network {
		if networks.current != nil {
			networks.current.transport.CloseIdleConnections()
		}
		p := &networkPool{cache: make(map[string]*config)}
		p.transport = p.newTransport(nil)
		networks.current = p
		networks.id = network
	}
	return networks.current
}

func (p *networkPool) newTransport(atlas *atomic.Bool) *http.Transport {
	return &http.Transport{
		ForceAttemptHTTP2:   true,
		IdleConnTimeout:     60 * time.Second,
		MaxIdleConnsPerHost: 4,
		MaxConnsPerHost:     6,
		DialTLSContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(address)
			if err != nil || port != "443" || (host != "www.v2ex.com" && host != "linux.do") {
				return nil, errors.New("invalid forum address")
			}
			return p.dialECH(ctx, host, atlas)
		},
	}
}
