package handler

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestPrivateWebRequiresSameOriginFetch(t *testing.T) {
	router := gin.New()
	router.Any("/remote/api/session", privateWebSameOrigin, func(c *gin.Context) {
		c.Status(http.StatusNoContent)
	})

	tests := []struct {
		name, method, origin, site string
		marker                     bool
		status                     int
	}{
		{"same-origin GET", http.MethodGet, "", "same-origin", true, http.StatusNoContent},
		{"same-origin POST", http.MethodPost, "https://private.example:8443", "same-origin", true, http.StatusNoContent},
		{"missing marker", http.MethodPost, "https://private.example:8443", "same-origin", false, http.StatusForbidden},
		{"missing POST origin", http.MethodPost, "", "", true, http.StatusForbidden},
		{"foreign origin", http.MethodPost, "https://external.example", "same-site", true, http.StatusForbidden},
		{"cross-site fetch", http.MethodGet, "", "cross-site", true, http.StatusForbidden},
		{"origin with path", http.MethodPost, "https://private.example:8443/remote", "", true, http.StatusForbidden},
		{"https mismatch", http.MethodPost, "http://private.example:8443", "", true, http.StatusForbidden},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			req := httptest.NewRequest(test.method, "https://private.example:8443/remote/api/session", nil)
			req.Header.Set("Origin", test.origin)
			req.Header.Set("Sec-Fetch-Site", test.site)
			if test.marker {
				req.Header.Set("X-QuickDesk-Remote", "1")
			}
			res := httptest.NewRecorder()
			router.ServeHTTP(res, req)
			if res.Code != test.status {
				t.Fatalf("status = %d, want %d", res.Code, test.status)
			}
		})
	}
}
