package middleware

import (
	"crypto/subtle"
	"strings"

	"quickdesk/signaling/internal/httpx"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

// DynamicSettingsProvider is the interface APIKeyAuth needs to read live settings.
type DynamicSettingsProvider interface {
	GetAPIKey() string
	GetAllowedOrigins() []string
}

type APIKeyAuth struct {
	settings   DynamicSettingsProvider
	headerOnly bool
	limiter    *service.RateLimitService
}

func NewAPIKeyAuth(settings DynamicSettingsProvider) *APIKeyAuth {
	return &APIKeyAuth{settings: settings}
}

// NewPrivateServerPasswordAuth uses the server password on the existing
// native-client header and disables legacy Origin and query fallbacks.
func NewPrivateServerPasswordAuth(password string, limiter *service.RateLimitService) *APIKeyAuth {
	return &APIKeyAuth{settings: &staticProvider{apiKey: password}, headerOnly: true, limiter: limiter}
}

// NewAPIKeyAuthStatic creates an APIKeyAuth with static values (for tests or fallback).
func NewAPIKeyAuthStatic(apiKey string, allowedOrigins []string) *APIKeyAuth {
	return &APIKeyAuth{settings: &staticProvider{apiKey: apiKey, origins: allowedOrigins}}
}

func (a *APIKeyAuth) Enabled() bool {
	return a.settings.GetAPIKey() != "" || len(a.settings.GetAllowedOrigins()) > 0
}

func (a *APIKeyAuth) validateAPIKey(c *gin.Context) bool {
	apiKey := a.settings.GetAPIKey()
	if apiKey == "" {
		return false
	}
	clientKey := c.GetHeader("X-API-Key")
	if clientKey == "" {
		clientKey = c.Query("api_key")
	}
	return clientKey == apiKey
}

func (a *APIKeyAuth) validateOrigin(c *gin.Context) bool {
	origins := a.settings.GetAllowedOrigins()
	if len(origins) == 0 {
		return false
	}
	reqOrigin := strings.TrimRight(strings.ToLower(c.GetHeader("Origin")), "/")
	if reqOrigin == "" {
		return false
	}
	for _, o := range origins {
		if strings.TrimRight(strings.ToLower(o), "/") == reqOrigin {
			return true
		}
	}
	return false
}

func (a *APIKeyAuth) Required() gin.HandlerFunc {
	if a.headerOnly {
		return a.RequiredHeader()
	}
	return func(c *gin.Context) {
		if !a.Enabled() {
			c.Next()
			return
		}
		if a.validateAPIKey(c) || a.validateOrigin(c) {
			c.Next()
			return
		}
		observability.Event("api_auth", "rejected", map[string]interface{}{
			"origin": c.GetHeader("Origin"), "path": c.Request.URL.Path, "request_id": c.GetString("request_id"),
		})
		httpx.Forbidden(c, httpx.CodeForbidden, "Invalid or missing API key / origin not allowed")
	}
}

// RequiredHeader is a stricter gate for capabilities that give the caller
// access to every device. Origin allowlists and URL parameters are insufficient.
func (a *APIKeyAuth) RequiredHeader() gin.HandlerFunc {
	return func(c *gin.Context) {
		c.Header("Cache-Control", "no-store")
		ctx := c.Request.Context()
		peerIP := c.RemoteIP()
		if a.limiter != nil {
			retryAfter, err := a.limiter.CheckPrivateServerPassword(ctx, peerIP)
			if err != nil {
				httpx.Internal(c, "Server password verification temporarily unavailable")
				return
			}
			if retryAfter > 0 {
				httpx.TooManyRequests(c, service.RLCodeRateLimited, "Too many server password attempts", retryAfter)
				return
			}
		}
		if !a.validateKeyHeader(c) {
			if a.limiter != nil && c.GetHeader("X-API-Key") != "" {
				if err := a.limiter.RecordPrivateServerPasswordFailure(ctx, peerIP); err != nil {
					httpx.Internal(c, "Server password verification temporarily unavailable")
					return
				}
			}
			httpx.Forbidden(c, httpx.CodeForbidden, "Invalid or missing X-API-Key")
			return
		}
		c.Next()
	}
}

func (a *APIKeyAuth) validateKeyHeader(c *gin.Context) bool {
	apiKey := a.settings.GetAPIKey()
	return apiKey != "" && subtle.ConstantTimeCompare([]byte(apiKey), []byte(c.GetHeader("X-API-Key"))) == 1
}

func (a *APIKeyAuth) ValidateRequest(c *gin.Context) bool {
	if a.headerOnly {
		return a.validateKeyHeader(c)
	}
	if !a.Enabled() {
		return true
	}
	return a.validateAPIKey(c) || a.validateOrigin(c)
}

// Ensure SettingsService satisfies the interface at compile time.
var _ DynamicSettingsProvider = (*service.SettingsService)(nil)

type staticProvider struct {
	apiKey  string
	origins []string
}

func (p *staticProvider) GetAPIKey() string           { return p.apiKey }
func (p *staticProvider) GetAllowedOrigins() []string { return p.origins }
