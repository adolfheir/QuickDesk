// quickdesk-ssh is a host helper and an OpenSSH ProxyCommand for private QuickDesk.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"quickdesk/signaling/internal/sshrelay"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

type relayHTTPError struct {
	status int
}

func (e *relayHTTPError) Error() string {
	return fmt.Sprintf("QuickDesk SSH relay rejected the connection (HTTP %d)", e.status)
}

type relayConfig struct {
	server       url.URL
	deviceID     string
	apiKey       string
	deviceSecret string
	localPort    int
}

func main() {
	log.SetFlags(0)
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if err := run(ctx, os.Args[1:]); err != nil && ctx.Err() == nil {
		log.Fatal(err)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 0 || args[0] != "host" && args[0] != "proxy" {
		return errors.New("usage: quickdesk-ssh {host|proxy} --server wss://server --device-id 123456789 [--local-port 2222]")
	}
	mode := args[0]
	flags := flag.NewFlagSet(mode, flag.ContinueOnError)
	server := flags.String("server", "", "Private QuickDesk HTTPS or WSS server")
	device := flags.String("device-id", "", "QuickDesk nine-digit host device ID")
	localPort := flags.Int("local-port", 0, "Existing SSH service on 127.0.0.1 or ::1 (host mode only)")
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	if flags.NArg() != 0 || !validID(*device) {
		return errors.New("expected a nine-digit --device-id")
	}
	base, err := parseServer(*server)
	if err != nil {
		return err
	}
	cfg := relayConfig{
		server: base, deviceID: *device, apiKey: os.Getenv("QD_SSH_API_KEY"),
		deviceSecret: os.Getenv("QD_SSH_DEVICE_SECRET"), localPort: *localPort,
	}
	if cfg.apiKey == "" {
		return errors.New("QD_SSH_API_KEY must be set")
	}
	if mode == "host" {
		if cfg.deviceSecret == "" || cfg.localPort < 1 || cfg.localPort > 65535 {
			return errors.New("host mode requires QD_SSH_DEVICE_SECRET and --local-port")
		}
		return cfg.serve(ctx)
	}
	if cfg.localPort != 0 {
		return errors.New("--local-port is only accepted in host mode")
	}
	return cfg.proxy(ctx, os.Stdin, os.Stdout)
}

func validID(v string) bool {
	return len(v) == 9 && strings.Trim(v, "0123456789") == ""
}

func parseServer(input string) (url.URL, error) {
	u, err := url.Parse(input)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return url.URL{}, errors.New("invalid server URL")
	}
	switch u.Scheme {
	case "https", "wss":
		u.Scheme = "wss"
	case "http", "ws":
		if ip := net.ParseIP(u.Hostname()); ip == nil || !ip.IsLoopback() {
			return url.URL{}, errors.New("a non-loopback server requires HTTPS or WSS")
		}
		u.Scheme = "ws"
	default:
		return url.URL{}, errors.New("expected an HTTPS or WSS server URL")
	}
	return *u, nil
}

func (cfg relayConfig) dial(ctx context.Context, endpoint string, host bool) (*websocket.Conn, error) {
	headers := make(http.Header)
	headers.Set("X-API-Key", cfg.apiKey)
	if host {
		headers.Set("Authorization", "Bearer "+cfg.deviceSecret)
	}
	dialer := websocket.Dialer{
		HandshakeTimeout: 10 * time.Second,
		Proxy:            http.ProxyFromEnvironment,
	}
	target := cfg.server.JoinPath("v1", "private", "ssh", endpoint)
	conn, resp, err := dialer.DialContext(ctx, target.String(), headers)
	if err != nil {
		if resp != nil {
			_ = resp.Body.Close()
			return nil, &relayHTTPError{status: resp.StatusCode}
		}
		return nil, fmt.Errorf("QuickDesk SSH relay unavailable: %w", err)
	}
	return conn, nil
}

func (cfg relayConfig) serve(ctx context.Context) error {
	for {
		if err := cfg.register(ctx); err != nil && ctx.Err() == nil {
			var rejection *relayHTTPError
			if errors.As(err, &rejection) && (rejection.status == http.StatusUnauthorized ||
				rejection.status == http.StatusForbidden || rejection.status == http.StatusNotFound) {
				return err
			}
			log.Printf("SSH host registration: %v", err)
		}
		timer := time.NewTimer(3 * time.Second)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}

func (cfg relayConfig) register(ctx context.Context) error {
	conn, err := cfg.dial(ctx, "hosts/"+cfg.deviceID, true)
	if err != nil {
		return err
	}
	defer conn.Close()
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	sshrelay.Limit(conn, true, 512)
	log.Printf("SSH relay host %s ready", cfg.deviceID)
	slots := make(chan struct{}, sshrelay.SessionsPerHost)
	for {
		kind, data, err := conn.ReadMessage()
		if err != nil {
			return err
		}
		var event struct {
			SessionID string `json:"session_id"`
		}
		if kind != websocket.TextMessage || json.Unmarshal(data, &event) != nil ||
			uuid.Validate(event.SessionID) != nil {
			return errors.New("invalid SSH relay invitation")
		}
		select {
		case slots <- struct{}{}:
			go func(sessionID string) {
				defer func() { <-slots }()
				if err := cfg.attach(ctx, sessionID); err != nil && ctx.Err() == nil {
					log.Printf("SSH relay session: %v", err)
				}
			}(event.SessionID)
		default:
			log.Print("SSH relay host session capacity reached")
		}
	}
}

func (cfg relayConfig) attach(ctx context.Context, sessionID string) error {
	dialer := net.Dialer{Timeout: 3 * time.Second}
	port := strconv.Itoa(cfg.localPort)
	raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort("127.0.0.1", port))
	if err != nil && ctx.Err() == nil {
		raw, err = dialer.DialContext(ctx, "tcp", net.JoinHostPort("::1", port))
	}
	if err != nil {
		return fmt.Errorf("loopback SSH service: %w", err)
	}
	local := raw.(*net.TCPConn)
	defer local.Close()
	peer, err := cfg.dial(ctx, "hosts/"+cfg.deviceID+"/sessions/"+sessionID, true)
	if err != nil {
		return err
	}
	defer peer.Close()
	stop := context.AfterFunc(ctx, func() {
		_ = peer.Close()
		_ = local.Close()
	})
	defer stop()
	sshrelay.Limit(peer, true, sshrelay.ChunkSize)
	results := make(chan error, 2)
	go func() { results <- sshrelay.CopyIntoWebSocket(peer, local) }()
	go func() {
		err := sshrelay.CopyOutOfWebSocket(local, peer)
		_ = local.CloseWrite()
		results <- err
	}()
	for range 2 {
		if err := <-results; err != nil {
			return err
		}
	}
	return nil
}

func (cfg relayConfig) proxy(ctx context.Context, input io.Reader, output io.Writer) error {
	conn, err := cfg.dial(ctx, "devices/"+cfg.deviceID, false)
	if err != nil {
		return err
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	sshrelay.Limit(conn, true, sshrelay.ChunkSize)
	go func() {
		if err := sshrelay.CopyIntoWebSocket(conn, input); err != nil {
			_ = conn.Close()
		}
	}()
	return sshrelay.CopyOutOfWebSocket(output, conn)
}
