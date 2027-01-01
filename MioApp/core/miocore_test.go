package miocore

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

// TestE2EThroughServer connects through a real mio v2.4.4 server and
// fetches a local HTTP target via the SOCKS5 listener. It is skipped
// unless the MIO_TEST_* env vars point at a running test server:
//
//	MIO_TEST_HOST, MIO_TEST_PORT, MIO_TEST_DEST, MIO_TEST_PUBLIC_KEY,
//	MIO_TEST_TARGET (http URL fetched through the proxy)
//
// The SOCKS5 handshake is done manually (domain-name CONNECT, like
// curl --socks5-hostname): Go's net/http proxy client is rejected by
// the upstream mio v2.4.4 SOCKS5 handler with "invalid protocol
// request", while curl and tun2socks-style clients work.
func TestE2EThroughServer(t *testing.T) {
	host := os.Getenv("MIO_TEST_HOST")
	portStr := os.Getenv("MIO_TEST_PORT")
	dest := os.Getenv("MIO_TEST_DEST")
	pub := os.Getenv("MIO_TEST_PUBLIC_KEY")
	target := os.Getenv("MIO_TEST_TARGET")
	if host == "" || portStr == "" || dest == "" || pub == "" || target == "" {
		t.Skip("MIO_TEST_* not set")
	}
	port, err := strconv.ParseInt(portStr, 10, 64)
	if err != nil {
		t.Fatal(err)
	}
	for _, transport := range []string{"auto", "tcp", "udp"} {
		t.Run(transport, func(t *testing.T) {
			if err := start(host, port, dest, pub, transport); err != nil {
				t.Fatalf("start(%s): %v", transport, err)
			}
			defer Stop()
			time.Sleep(3 * time.Second) // let router probing settle
			var body string
			var err error
			for deadline := time.Now().Add(12 * time.Second); ; {
				body, err = fetchViaSocks(target)
				if err == nil || time.Now().After(deadline) {
					break
				}
				if strings.Contains(err.Error(), "operation not permitted") {
					t.Skipf("UDP blocked in this environment: %v", err)
				}
				time.Sleep(3 * time.Second)
			}
			if err != nil {
				t.Fatalf("GET via %s: %v", transport, err)
			}
			if !strings.Contains(body, "200") || len(body) == 0 {
				t.Fatalf("unexpected response: %q", body)
			}
			t.Logf("%s ok: %s", transport, strings.TrimSpace(body))
		})
	}
}

func fetchViaSocks(target string) (string, error) {
	u, err := url.Parse(target)
	if err != nil {
		return "", err
	}
	targetHost := u.Hostname()
	targetPort, err := strconv.Atoi(u.Port())
	if err != nil {
		return "", err
	}
	conn, err := net.DialTimeout("tcp", "127.0.0.1:10808", 10*time.Second)
	if err != nil {
		return "", err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(20 * time.Second))
	// Greeting: version 5, one method, no-auth.
	if _, err := conn.Write([]byte{0x05, 0x01, 0x00}); err != nil {
		return "", err
	}
	buf := make([]byte, 2)
	if _, err := io.ReadFull(conn, buf); err != nil {
		return "", err
	}
	if buf[0] != 0x05 || buf[1] != 0x00 {
		return "", fmt.Errorf("socks greeting reply %v", buf)
	}
	// CONNECT with domain name.
	req := []byte{0x05, 0x01, 0x00, 0x03, byte(len(targetHost))}
	req = append(req, targetHost...)
	var portBuf [2]byte
	binary.BigEndian.PutUint16(portBuf[:], uint16(targetPort))
	req = append(req, portBuf[:]...)
	if _, err := conn.Write(req); err != nil {
		return "", err
	}
	head := make([]byte, 4)
	if _, err := io.ReadFull(conn, head); err != nil {
		return "", err
	}
	if head[1] != 0x00 {
		return "", fmt.Errorf("socks connect reply code %d", head[1])
	}
	// Skip bound address.
	switch head[3] {
	case 0x01:
		if _, err := io.ReadFull(conn, make([]byte, 4+2)); err != nil {
			return "", err
		}
	case 0x03:
		lenBuf := make([]byte, 1)
		if _, err := io.ReadFull(conn, lenBuf); err != nil {
			return "", err
		}
		if _, err := io.ReadFull(conn, make([]byte, int(lenBuf[0])+2)); err != nil {
			return "", err
		}
	case 0x04:
		if _, err := io.ReadFull(conn, make([]byte, 16+2)); err != nil {
			return "", err
		}
	}
	path := u.RequestURI()
	if path == "" {
		path = "/"
	}
	if _, err := fmt.Fprintf(conn, "GET %s HTTP/1.0\r\nHost: %s\r\n\r\n", path, u.Host); err != nil {
		return "", err
	}
	resp, err := io.ReadAll(bufio.NewReader(conn))
	if err != nil {
		return "", err
	}
	return string(resp), nil
}
