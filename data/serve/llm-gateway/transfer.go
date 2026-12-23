package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"time"
)

const socketWriteTimeout = 30 * time.Second

// Bound individual socket writes, not the lifetime of a generation. This
// includes net/http's final buffered flush and uploads to the inference host.
type writeConn struct {
	net.Conn
	timeout time.Duration
}

func (c writeConn) Write(p []byte) (int, error) {
	if err := c.SetWriteDeadline(time.Now().Add(c.timeout)); err != nil {
		return 0, err
	}
	return c.Conn.Write(p)
}

type gatewayListener struct{ net.Listener }

func (l gatewayListener) Accept() (net.Conn, error) {
	c, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	return writeConn{c, socketWriteTimeout}, nil
}

func (g *Gateway) server() *http.Server {
	return &http.Server{
		Addr:              g.cfg.Listen,
		Handler:           g.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       60 * time.Second,
		MaxHeaderBytes:    32 << 10,
		IdleTimeout:       120 * time.Second,
	}
}

// Cancel only the upstream request when a body read stops making progress.
// Time spent writing to the downstream socket has a separate deadline.
type idleBody struct {
	io.ReadCloser
	timeout time.Duration
	cancel  context.CancelFunc
}

func (b idleBody) Read(p []byte) (int, error) {
	timer := time.AfterFunc(b.timeout, b.cancel)
	n, err := b.ReadCloser.Read(p)
	timer.Stop()
	return n, err
}
