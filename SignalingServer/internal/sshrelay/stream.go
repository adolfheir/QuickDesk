// Package sshrelay transports an existing SSH connection in binary WebSocket
// messages. SSH performs its own host and user authentication end to end.
package sshrelay

import (
	"context"
	"errors"
	"io"
	"time"

	"github.com/gorilla/websocket"
)

const (
	ChunkSize       = 32 << 10
	SessionsPerHost = 4
	WriteTimeout    = 10 * time.Second
	PingInterval    = 25 * time.Second
	readTimeout     = 3 * PingInterval
)

// Limit applies size and liveness limits. The reader must regularly process
// control messages for the read timeout to remain current.
func Limit(conn *websocket.Conn, peerSendsPings bool, maxBytes int64) {
	conn.SetReadLimit(maxBytes)
	_ = conn.SetReadDeadline(time.Now().Add(readTimeout))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(readTimeout))
	})
	if peerSendsPings {
		conn.SetPingHandler(func(data string) error {
			if err := conn.SetReadDeadline(time.Now().Add(readTimeout)); err != nil {
				return err
			}
			return conn.WriteControl(websocket.PongMessage, []byte(data), time.Now().Add(WriteTimeout))
		})
	}
}

func Ping(ctx context.Context, conn *websocket.Conn) {
	clock := time.NewTicker(PingInterval)
	defer clock.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-clock.C:
			if err := conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(WriteTimeout)); err != nil {
				_ = conn.Close()
				return
			}
		}
	}
}

func Write(conn *websocket.Conn, kind int, data []byte) error {
	_ = conn.SetWriteDeadline(time.Now().Add(WriteTimeout))
	return conn.WriteMessage(kind, data)
}

func ReadBinary(conn *websocket.Conn) ([]byte, error) {
	kind, data, err := conn.ReadMessage()
	if err != nil {
		return nil, err
	}
	if kind != websocket.BinaryMessage {
		return nil, errors.New("SSH relay expects binary WebSocket messages")
	}
	return data, nil
}

// CopyIntoWebSocket sends an empty message on stream EOF so the destination
// can half-close its write side without interrupting the opposite direction.
func CopyIntoWebSocket(conn *websocket.Conn, in io.Reader) error {
	buffer := make([]byte, ChunkSize)
	for {
		n, err := in.Read(buffer)
		if n > 0 {
			if writeErr := Write(conn, websocket.BinaryMessage, buffer[:n]); writeErr != nil {
				return writeErr
			}
		}
		if err != nil {
			if errors.Is(err, io.EOF) {
				return Write(conn, websocket.BinaryMessage, nil)
			}
			return err
		}
	}
}

func CopyOutOfWebSocket(out io.Writer, conn *websocket.Conn) error {
	withDeadline, _ := out.(interface{ SetWriteDeadline(time.Time) error })
	for {
		data, err := ReadBinary(conn)
		if err != nil {
			return err
		}
		if len(data) == 0 {
			return nil
		}
		if withDeadline != nil {
			_ = withDeadline.SetWriteDeadline(time.Now().Add(WriteTimeout))
		}
		n, err := out.Write(data)
		if err != nil {
			return err
		}
		if n != len(data) {
			return io.ErrShortWrite
		}
	}
}

// Forward runs until both peers half-close, a peer breaks the connection,
// or the registration that owns the session ends.
func Forward(ctx context.Context, a, b *websocket.Conn) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer a.Close()
	defer b.Close()

	Limit(a, false, ChunkSize)
	Limit(b, false, ChunkSize)
	go Ping(ctx, a)
	go Ping(ctx, b)
	results := make(chan error, 2)
	forward := func(from, to *websocket.Conn) {
		for {
			data, err := ReadBinary(from)
			if err == nil {
				err = Write(to, websocket.BinaryMessage, data)
			}
			if err != nil || len(data) == 0 {
				results <- err
				return
			}
		}
	}
	go forward(a, b)
	go forward(b, a)
	for range 2 {
		select {
		case <-ctx.Done():
			return
		case err := <-results:
			if err != nil {
				return
			}
		}
	}
}
