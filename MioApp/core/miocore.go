// Package miocore wraps the Mio client as a gomobile-bindable library.
// Build with build-core.sh; produces MioCore.xcframework for the
// PacketTunnel extension. Start runs a local SOCKS5 server on
// 127.0.0.1:10808 that forwards through the Mio tunnel.
//
// Core: github.com/orgmio/mio/v2 v2.4.4 (Protocol 4.1.9, Ed25519 keys).
package miocore

import (
	"errors"
	"net"
	"strconv"
	"sync"

	mioclient "github.com/orgmio/mio/v2/client"
)

var (
	mu       sync.Mutex
	router   *mioclient.Router
	listener net.Listener
)

// Start starts the Mio client SOCKS5 server. Blocks only until the
// listener is up; serving continues in the background.
// publicKey is the node's Ed25519 public key (43-char unpadded base64url)
// from a mio v2.4.4 share link.
func Start(server string, port int64, dest string, publicKey string) error {
	return start(server, port, dest, publicKey, "auto")
}

func start(server string, port int64, dest string, publicKey string, transport string) error {
	mu.Lock()
	defer mu.Unlock()
	if router != nil {
		return errors.New("mio already running")
	}
	r, err := mioclient.NewRouter(mioclient.RouterConfig{
		Transport: transport, // "auto": TCP/QUIC race with fallback
		Server:    net.JoinHostPort(server, strconv.FormatInt(port, 10)),
		Dest:      dest,
		PublicKey: publicKey,
	})
	if err != nil {
		return err
	}
	socksSrv, err := mioclient.NewSOCKS(r, true)
	if err != nil {
		_ = r.Close()
		return err
	}
	ln, err := net.Listen("tcp", "127.0.0.1:10808")
	if err != nil {
		_ = r.Close()
		return err
	}
	router = r
	listener = ln
	go func() { _ = socksSrv.Serve(ln) }()
	return nil
}

// Stop shuts the Mio client down.
func Stop() {
	mu.Lock()
	defer mu.Unlock()
	if listener != nil {
		_ = listener.Close()
		listener = nil
	}
	if router != nil {
		_ = router.Close()
		router = nil
	}
}
