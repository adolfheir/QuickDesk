package handler

import (
	"bytes"
	"errors"
	"image/jpeg"
	"io"
	"log"
	"net/http"
	"time"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
)

const (
	deviceThumbnailMaxBytes = 128 * 1024
	deviceThumbnailMaxEdge  = 512
	deviceThumbnailTTL      = 10 * time.Minute
)

type PrivateDeviceHandler struct {
	devices  *repository.DeviceRepository
	presence *service.PresenceService
	tokens   *service.TokenService
	cache    *redis.Client
}

func NewPrivateDeviceHandler(devices *repository.DeviceRepository, presence *service.PresenceService,
	tokens *service.TokenService, cache *redis.Client) *PrivateDeviceHandler {
	return &PrivateDeviceHandler{devices: devices, presence: presence, tokens: tokens, cache: cache}
}

type privateDevice struct {
	DeviceID           string `json:"device_id"`
	DisplayName        string `json:"display_name"`
	OS                 string `json:"os"`
	Online             bool   `json:"online"`
	ThumbnailUpdatedAt string `json:"thumbnail_updated_at,omitempty"`
}

func thumbnailKey(deviceUUID string) string {
	return "qd:private:thumbnail:" + deviceUUID
}

func (h *PrivateDeviceHandler) List(c *gin.Context) {
	ctx := c.Request.Context()
	devices, err := h.devices.ListPrivateDirectory(ctx)
	if err != nil {
		log.Printf("[PrivateDevice] list failed: %v", err)
		ProblemInternal(c, "Device directory unavailable")
		return
	}
	ids := make([]string, len(devices))
	for i, device := range devices {
		ids[i] = device.DeviceID
	}
	online := h.presence.BulkOnline(ctx, ids)
	metadata := h.cache.Pipeline()
	timestamps := make([]*redis.StringCmd, len(devices))
	for i, device := range devices {
		timestamps[i] = metadata.HGet(ctx, thumbnailKey(device.DeviceUUID), "updated_at")
	}
	// Empty/expired preview entries are ordinary cache misses.
	if _, err := metadata.Exec(ctx); err != nil && !errors.Is(err, redis.Nil) {
		log.Printf("[PrivateDevice] thumbnail metadata unavailable: %v", err)
	}

	list := make([]privateDevice, 0, len(devices))
	for i, device := range devices {
		name := device.DeviceName
		if name == "" {
			name = device.DeviceID
		}
		list = append(list, privateDevice{
			DeviceID:           device.DeviceID,
			DisplayName:        name,
			OS:                 device.OS,
			Online:             online[device.DeviceID],
			ThumbnailUpdatedAt: timestamps[i].Val(),
		})
	}
	c.JSON(http.StatusOK, gin.H{"devices": list})
}

func (h *PrivateDeviceHandler) lookup(c *gin.Context, deviceID string) *models.Device {
	device, err := h.devices.GetByDeviceID(c.Request.Context(), deviceID)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not registered")
		return nil
	}
	if err != nil {
		log.Printf("[PrivateDevice] lookup failed: %v", err)
		ProblemInternal(c, "Device directory unavailable")
		return nil
	}
	return device
}

func (h *PrivateDeviceHandler) Connect(c *gin.Context) {
	ctx := c.Request.Context()
	device := h.lookup(c, c.Param("device_id"))
	if device == nil {
		return
	}
	if device.AccessCode == "" || !h.presence.IsOnline(ctx, device.DeviceID) {
		ProblemConflict(c, ProblemCodeHostOffline, "Host is offline or not ready")
		return
	}
	token, expires, err := h.tokens.IssueSignalToken(ctx, service.SignalTokenPayload{
		DeviceID: device.DeviceID,
		Role:     service.SignalRoleClient,
	})
	if err != nil {
		log.Printf("[PrivateDevice] issue token failed: %v", err)
		ProblemInternal(c, "Unable to open a connection")
		return
	}
	observability.Event("private_device_connect", "accepted", map[string]interface{}{
		"device_id": device.DeviceID, "ip": c.ClientIP(), "request_id": c.GetString("request_id"),
	})
	c.JSON(http.StatusOK, gin.H{
		"access_code":  device.AccessCode,
		"signal_token": token,
		"expires_at":   expires.UTC().Format(time.RFC3339),
		"os":           device.OS,
	})
}

func (h *PrivateDeviceHandler) GetThumbnail(c *gin.Context) {
	device := h.lookup(c, c.Param("device_id"))
	if device == nil {
		return
	}
	data, err := h.cache.HGet(c.Request.Context(), thumbnailKey(device.DeviceUUID), "jpeg").Bytes()
	switch {
	case errors.Is(err, redis.Nil):
		ProblemNotFound(c, ProblemCodeDeviceNotFound, "No recent device thumbnail")
	case err != nil:
		log.Printf("[PrivateDevice] thumbnail lookup failed: %v", err)
		ProblemInternal(c, "Thumbnail unavailable")
	default:
		c.Header("X-Content-Type-Options", "nosniff")
		c.Data(http.StatusOK, "image/jpeg", data)
	}
}

func (h *PrivateDeviceHandler) PutThumbnail(c *gin.Context) {
	device := h.lookup(c, middleware.MustDeviceID(c))
	if device == nil {
		return
	}
	if c.ContentType() != "image/jpeg" {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Expected image/jpeg")
		return
	}
	body := http.MaxBytesReader(c.Writer, c.Request.Body, deviceThumbnailMaxBytes)
	defer body.Close()
	data, err := io.ReadAll(body)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Thumbnail exceeds 128 KiB or cannot be read")
		return
	}
	dimensions, err := jpeg.DecodeConfig(bytes.NewReader(data))
	if err != nil || dimensions.Width < 1 || dimensions.Height < 1 ||
		dimensions.Width > deviceThumbnailMaxEdge || dimensions.Height > deviceThumbnailMaxEdge {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Expected a JPEG thumbnail up to 512 × 512")
		return
	}
	if _, err := jpeg.Decode(bytes.NewReader(data)); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid JPEG thumbnail")
		return
	}

	ctx := c.Request.Context()
	key := thumbnailKey(device.DeviceUUID)
	_, err = h.cache.TxPipelined(ctx, func(tx redis.Pipeliner) error {
		tx.HSet(ctx, key, "jpeg", data, "updated_at", time.Now().UTC().Format(time.RFC3339Nano))
		tx.Expire(ctx, key, deviceThumbnailTTL)
		return nil
	})
	if err != nil {
		log.Printf("[PrivateDevice] thumbnail upload failed: %v", err)
		ProblemInternal(c, "Unable to store thumbnail")
		return
	}
	c.Status(http.StatusNoContent)
}
