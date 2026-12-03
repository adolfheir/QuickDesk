package handler

import (
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io/fs"
	"net/http"
	"net/url"
	"strings"
	"time"

	"quickdesk/signaling/internal/httpx"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
)

const (
	privateWebCookie = "quickdesk_remote_session"
	privateWebTTL    = 12 * time.Hour
)

type privateWeb struct {
	passwordHash [sha256.Size]byte
	redis        *redis.Client
	limiter      *service.RateLimitService
}

// RegisterPrivateWeb serves the bundled control pages and protects the browser
// equivalents of the native private-directory APIs with an opaque session.
func RegisterPrivateWeb(router *gin.Engine, dist fs.FS, directory *PrivateDeviceHandler,
	ice gin.HandlerFunc, cache *redis.Client, limiter *service.RateLimitService, password string) error {
	bundle, err := fs.Sub(dist, "web/dist/remote")
	if err != nil {
		return err
	}
	for _, page := range []string{"private.html", "remote.html"} {
		if _, err := fs.Stat(bundle, page); err != nil {
			return fmt.Errorf("private web bundle: %w", err)
		}
	}
	web := &privateWeb{passwordHash: sha256.Sum256([]byte(password)), redis: cache, limiter: limiter}
	group := router.Group("/remote")
	group.Use(privateWebHeaders)
	group.GET("", func(c *gin.Context) { c.Redirect(http.StatusFound, "/remote/") })
	for path, file := range map[string]string{"/": "private.html", "/remote.html": "remote.html"} {
		group.GET(path, func(c *gin.Context) {
			data, err := fs.ReadFile(bundle, file)
			if err != nil {
				c.AbortWithStatus(http.StatusNotFound)
				return
			}
			c.Data(http.StatusOK, "text/html; charset=utf-8", data)
		})
	}
	assets, err := fs.Sub(bundle, "assets")
	if err != nil {
		return err
	}
	group.GET("/assets/*path", func(c *gin.Context) {
		name := strings.TrimPrefix(c.Param("path"), "/")
		stat, err := fs.Stat(assets, name)
		if err != nil || stat.IsDir() {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		data, err := fs.ReadFile(assets, name)
		if err != nil {
			c.AbortWithStatus(http.StatusNotFound)
			return
		}
		http.ServeContent(c.Writer, c.Request, stat.Name(), stat.ModTime(), bytes.NewReader(data))
	})

	api := group.Group("/api", privateWebSameOrigin)
	api.POST("/session", web.open)
	api.DELETE("/session", web.close)
	authenticated := api.Group("", web.requireSession)
	authenticated.GET("/devices", directory.List)
	authenticated.POST("/devices/:device_id/connect", directory.Connect)
	authenticated.GET("/devices/:device_id/thumbnail", directory.GetThumbnail)
	authenticated.GET("/ice-config", ice)
	return nil
}

func privateWebHeaders(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("Referrer-Policy", "no-referrer")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Header("X-Frame-Options", "DENY")
	c.Next()
}

func privateWebSameOrigin(c *gin.Context) {
	// Browsers cannot set this custom header cross-origin without a preflight.
	// Reject foreign Origin and Fetch Metadata even if another API allows CORS.
	origin := c.GetHeader("Origin")
	u, err := url.Parse(origin)
	sameOrigin := err == nil && (u.Scheme == "http" || u.Scheme == "https") &&
		(c.Request.TLS == nil || u.Scheme == "https") && strings.EqualFold(u.Host, c.Request.Host) &&
		u.User == nil && u.Path == "" && u.RawQuery == "" && u.Fragment == ""
	site := c.GetHeader("Sec-Fetch-Site")
	if c.GetHeader("X-QuickDesk-Remote") != "1" || (site != "" && site != "same-origin") ||
		((origin != "" || c.Request.Method != http.MethodGet) && !sameOrigin) {
		httpx.Forbidden(c, httpx.CodeForbidden, "Same-origin request required")
		return
	}
	c.Next()
}

func (w *privateWeb) cookieKey(token string) string {
	digest := hmac.New(sha256.New, w.passwordHash[:])
	_, _ = digest.Write([]byte(token))
	return "qd:private-web:session:" + hex.EncodeToString(digest.Sum(nil))
}

func setPrivateWebCookie(c *gin.Context, token string, maxAge int) {
	secure := c.Request.TLS != nil || strings.HasPrefix(c.GetHeader("Origin"), "https://")
	http.SetCookie(c.Writer, &http.Cookie{
		Name: privateWebCookie, Value: token, Path: "/remote/", MaxAge: maxAge,
		Secure: secure, HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
}

func (w *privateWeb) open(c *gin.Context) {
	ctx := c.Request.Context()
	peerIP := c.RemoteIP()
	retryAfter, err := w.limiter.CheckPrivateServerPassword(ctx, peerIP)
	if err != nil {
		httpx.Internal(c, "Remote web session temporarily unavailable")
		return
	}
	if retryAfter > 0 {
		httpx.TooManyRequests(c, service.RLCodeRateLimited, "Too many server password attempts", retryAfter)
		return
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 1024)
	var body struct {
		Password string `json:"password"`
	}
	if err := c.ShouldBindJSON(&body); err != nil {
		httpx.BadRequest(c, ProblemCodeInvalidRequest, "Expected server password")
		return
	}
	passwordHash := sha256.Sum256([]byte(body.Password))
	if subtle.ConstantTimeCompare(w.passwordHash[:], passwordHash[:]) != 1 {
		if err := w.limiter.RecordPrivateServerPasswordFailure(ctx, peerIP); err != nil {
			httpx.Internal(c, "Remote web session temporarily unavailable")
			return
		}
		httpx.Unauthorized(c, httpx.CodeUnauthorized, "Incorrect server password")
		return
	}

	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		httpx.Internal(c, "Unable to generate remote web session")
		return
	}
	token := base64.RawURLEncoding.EncodeToString(secret[:])
	if err := w.redis.Set(ctx, w.cookieKey(token), 1, privateWebTTL).Err(); err != nil {
		httpx.Internal(c, "Unable to create remote web session")
		return
	}
	if old, err := c.Cookie(privateWebCookie); err == nil {
		_ = w.redis.Del(ctx, w.cookieKey(old)).Err()
	}
	setPrivateWebCookie(c, token, int(privateWebTTL.Seconds()))
	c.Status(http.StatusNoContent)
}

func (w *privateWeb) requireSession(c *gin.Context) {
	token, err := c.Cookie(privateWebCookie)
	if err != nil || len(token) != base64.RawURLEncoding.EncodedLen(32) {
		httpx.Unauthorized(c, httpx.CodeUnauthorized, "Server password required")
		return
	}

	found, err := w.redis.Exists(c.Request.Context(), w.cookieKey(token)).Result()
	switch {
	case err != nil:
		httpx.Internal(c, "Remote web session temporarily unavailable")
	case found == 0:
		httpx.Unauthorized(c, httpx.CodeUnauthorized, "Server password required")
	default:
		c.Next()
	}
}

func (w *privateWeb) close(c *gin.Context) {
	if token, err := c.Cookie(privateWebCookie); err == nil {
		if err := w.redis.Del(c.Request.Context(), w.cookieKey(token)).Err(); err != nil {
			httpx.Internal(c, "Unable to close remote web session")
			return
		}
	}
	setPrivateWebCookie(c, "", -1)
	c.Status(http.StatusNoContent)
}
