package middleware

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestRequiredHeaderRejectsLegacyAuthenticationAlternatives(t *testing.T) {
	const (
		key    = "test-private-key"
		origin = "https://allowed.example"
	)
	for _, tc := range []struct {
		name     string
		key      string
		header   string
		query    string
		wantCode int
	}{
		{name: "correct header", key: key, header: key, wantCode: http.StatusNoContent},
		{name: "origin only", key: key, wantCode: http.StatusForbidden},
		{name: "query key", key: key, query: "?api_key=" + key, wantCode: http.StatusForbidden},
		{name: "incorrect header", key: key, header: "wrong", wantCode: http.StatusForbidden},
		{name: "unconfigured key", wantCode: http.StatusForbidden},
	} {
		t.Run(tc.name, func(t *testing.T) {
			api := NewAPIKeyAuthStatic(tc.key, []string{origin})
			router := gin.New()
			router.GET("/private", api.RequiredHeader(), func(c *gin.Context) {
				c.Status(http.StatusNoContent)
			})

			request := httptest.NewRequest(http.MethodGet, "/private"+tc.query, nil)
			request.Header.Set("Origin", origin)
			request.Header.Set("X-API-Key", tc.header)
			response := httptest.NewRecorder()
			router.ServeHTTP(response, request)

			if response.Code != tc.wantCode {
				t.Fatalf("got status %d, want %d", response.Code, tc.wantCode)
			}
			if response.Header().Get("Cache-Control") != "no-store" {
				t.Fatal("private responses must not be stored by intermediaries")
			}
		})
	}
}

func TestPrivateServerPasswordDoesNotAcceptLegacyOriginOrQuery(t *testing.T) {
	router := gin.New()
	auth := NewPrivateServerPasswordAuth("test-server-password", nil)
	router.GET("/api", auth.Required(), func(c *gin.Context) {
		c.Status(http.StatusNoContent)
	})

	req := httptest.NewRequest(http.MethodGet, "/api?api_key=test-server-password", nil)
	req.Header.Set("Origin", "https://allowed.example")
	res := httptest.NewRecorder()
	router.ServeHTTP(res, req)
	if res.Code != http.StatusForbidden {
		t.Fatalf("legacy credentials accepted in password mode: status %d", res.Code)
	}

	req = httptest.NewRequest(http.MethodGet, "/api", nil)
	req.Header.Set("X-API-Key", "test-server-password")
	res = httptest.NewRecorder()
	router.ServeHTTP(res, req)
	if res.Code != http.StatusNoContent {
		t.Fatalf("server password rejected: status %d", res.Code)
	}
}
