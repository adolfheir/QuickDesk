package handler

import (
	"context"
	"encoding/json"
	"sync"
	"time"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/sshrelay"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

const (
	sshPairTimeout     = 15 * time.Second
	sshSessionLifetime = 24 * time.Hour
	sshSessionsTotal   = 64
)

type sshRelayHost struct {
	ctx      context.Context
	requests chan string
	active   int
}

type sshRelaySession struct {
	host   *sshRelayHost
	ready  chan *websocket.Conn
	done   chan struct{}
	paired bool
}

// SSHRelayHandler matches a controller's stream with a single, authenticated
// host agent. The server never resolves or dials a host-provided destination.
type SSHRelayHandler struct {
	upgrader websocket.Upgrader
	mu       sync.Mutex
	hosts    map[string]*sshRelayHost
	sessions map[string]*sshRelaySession
}

func NewSSHRelayHandler() *SSHRelayHandler {
	return &SSHRelayHandler{
		upgrader: websocket.Upgrader{HandshakeTimeout: 5 * time.Second},
		hosts:    make(map[string]*sshRelayHost),
		sessions: make(map[string]*sshRelaySession),
	}
}

func (h *SSHRelayHandler) RegisterHost(c *gin.Context) {
	id := middleware.MustDeviceID(c)
	ctx, cancel := context.WithCancel(c.Request.Context())
	defer cancel()
	host := &sshRelayHost{ctx: ctx, requests: make(chan string, sshrelay.SessionsPerHost)}
	h.mu.Lock()
	_, exists := h.hosts[id]
	if !exists {
		h.hosts[id] = host
	}
	h.mu.Unlock()
	if exists {
		ProblemConflict(c, ProblemCodeConflict, "An SSH relay host is already registered")
		return
	}
	defer func() {
		h.mu.Lock()
		delete(h.hosts, id)
		h.mu.Unlock()
	}()

	conn, err := h.upgrader.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	sshrelay.Limit(conn, false, 512)
	go sshrelay.Ping(ctx, conn)
	go func() {
		defer cancel()
		// The host registration socket only receives WebSocket control
		// frames. Session setup uses a fresh authenticated connection.
		_, _, _ = conn.ReadMessage()
	}()
	for {
		select {
		case <-ctx.Done():
			return
		case session := <-host.requests:
			data, _ := json.Marshal(struct {
				SessionID string `json:"session_id"`
			}{session})
			if err := sshrelay.Write(conn, websocket.TextMessage, data); err != nil {
				return
			}
		}
	}
}

func (h *SSHRelayHandler) Connect(c *gin.Context) {
	id := c.Param("device_id")
	h.mu.Lock()
	host := h.hosts[id]
	if host == nil || host.ctx.Err() != nil {
		h.mu.Unlock()
		ProblemConflict(c, ProblemCodeHostOffline, "SSH relay host is offline")
		return
	}
	if host.active >= sshrelay.SessionsPerHost || len(h.sessions) >= sshSessionsTotal {
		h.mu.Unlock()
		ProblemTooManyRequests(c, ProblemCodeRateLimited, "SSH relay session capacity reached", 1)
		return
	}
	sessionID := uuid.NewString()
	session := &sshRelaySession{host: host, ready: make(chan *websocket.Conn, 1), done: make(chan struct{})}
	h.sessions[sessionID] = session
	host.active++
	h.mu.Unlock()
	defer func() {
		h.mu.Lock()
		delete(h.sessions, sessionID)
		host.active--
		close(session.done)
		h.mu.Unlock()
	}()

	conn, err := h.upgrader.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	pair, stop := context.WithTimeout(host.ctx, sshPairTimeout)
	defer stop()
	select {
	case host.requests <- sessionID:
	case <-pair.Done():
		return
	}
	select {
	case peer := <-session.ready:
		ctx, cancel := context.WithTimeout(host.ctx, sshSessionLifetime)
		defer cancel()
		observability.Event("ssh_relay", "connected", map[string]interface{}{
			"device_id": id, "ip": c.ClientIP(), "request_id": c.GetString("request_id"),
		})
		sshrelay.Forward(ctx, conn, peer)
	case <-pair.Done():
		_ = conn.WriteControl(websocket.CloseMessage,
			websocket.FormatCloseMessage(websocket.CloseTryAgainLater, "SSH host did not accept the session"),
			time.Now().Add(sshrelay.WriteTimeout))
	}
}

func (h *SSHRelayHandler) Attach(c *gin.Context) {
	id := middleware.MustDeviceID(c)
	h.mu.Lock()
	session := h.sessions[c.Param("session_id")]
	if session == nil || session.host != h.hosts[id] || session.host.ctx.Err() != nil || session.paired {
		h.mu.Unlock()
		ProblemNotFound(c, ProblemCodeNotFound, "SSH relay session unavailable")
		return
	}
	session.paired = true
	h.mu.Unlock()

	conn, err := h.upgrader.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	select {
	case <-session.done:
		return
	case session.ready <- conn:
	}
	<-session.done
}
