// Package kopair provides a REST client for site events, visitor identity and experiments.
package kopair

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

type Client struct {
	key      string
	base     string
	http     *http.Client
	local    localState
	interval time.Duration
}

type Config struct {
	BaseURL string
	Timeout time.Duration
	// DisableAutoRefresh is for clients that only send events or use remote decisions.
	DisableAutoRefresh bool
	// RefreshInterval is measured in seconds. nil uses 60, a pointer to zero loads once.
	RefreshInterval *int
}
type Options struct {
	Path    string            `json:"path,omitempty"`
	Variant string            `json:"variant,omitempty"`
	Context map[string]string `json:"context,omitempty"`
}

// An empty Variant denotes a visitor outside the experiment.
type Decision struct {
	Variant    string `json:"variant"`
	DecisionID string `json:"decision_id"`
	// VisualChanges signals that the website editor records this page view.
	VisualChanges bool `json:"visual_changes,omitempty"`
}
type Receipt struct {
	Conversions int `json:"conversions,omitempty"`
	Accepted    int `json:"accepted"`
	Rejected    int `json:"rejected"`
}
type APIError struct {
	Status int
	Code   string
}

func (e *APIError) Error() string { return fmt.Sprintf("kopair HTTP %d: %s", e.Status, e.Code) }

var keyPattern = regexp.MustCompile(`^kp_secret_(test_)?[a-f0-9]{64}$`)

func New(key string, cfg Config) (*Client, error) {
	if !keyPattern.MatchString(key) {
		return nil, fmt.Errorf("invalid kopair server key")
	}
	if cfg.BaseURL == "" {
		cfg.BaseURL = "https://kopair.com/api/v1"
	}
	if cfg.Timeout == 0 {
		cfg.Timeout = 1500 * time.Millisecond
	}
	u, err := url.Parse(cfg.BaseURL)
	if err != nil || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || cfg.Timeout < 0 ||
		!(u.Scheme == "https" || u.Scheme == "http" && u.Hostname() == "127.0.0.1") {
		return nil, fmt.Errorf("invalid kopair configuration")
	}
	client := &Client{key: key, base: strings.TrimRight(cfg.BaseURL, "/"), http: &http.Client{Timeout: cfg.Timeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
	interval := 60
	if cfg.RefreshInterval != nil {
		interval = *cfg.RefreshInterval
	}
	if interval < 0 || interval > 2147483 {
		return nil, fmt.Errorf("invalid refresh interval")
	}
	client.interval = time.Duration(interval) * time.Second
	if !cfg.DisableAutoRefresh {
		client.start()
	}
	return client, nil
}

func (c *Client) post(ctx context.Context, action string, payload any, result any) error {
	body, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.base+"/"+action, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+c.key)
	req.Header.Set("Content-Type", "application/json")
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	limit := int64(65536)
	if action == "config" {
		limit = 4 << 20
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		var failure struct {
			Error string `json:"error"`
		}
		_ = json.Unmarshal(data, &failure)
		return &APIError{resp.StatusCode, failure.Error}
	}
	if int64(len(data)) > limit {
		return fmt.Errorf("oversized response")
	}
	if action == "config" {
		return json.Unmarshal(data, result)
	}
	var fields map[string]json.RawMessage
	if err = json.Unmarshal(data, &fields); err != nil {
		return err
	}
	if action == "decide" {
		if fields["variant"] == nil || fields["decision_id"] == nil {
			return fmt.Errorf("invalid decision")
		}
	} else if fields["accepted"] == nil || string(fields["rejected"]) != "0" {
		return fmt.Errorf("invalid receipt")
	}
	return json.Unmarshal(data, result)
}

func (c *Client) GetVariantRemote(ctx context.Context, experiment, visitor string, opt Options) (Decision, error) {
	body := struct {
		Experiment string `json:"experiment"`
		Visitor    string `json:"visitor_id"`
		Options
	}{experiment, visitor, opt}
	var d Decision
	if err := c.post(ctx, "decide", body, &d); err != nil {
		return Decision{}, err
	}
	if d.Variant == "" && d.DecisionID == "" {
		return d, nil
	}
	if len(d.Variant) != 1 || d.Variant[0] < 'A' || d.Variant[0] > 'H' || d.DecisionID == "" {
		return Decision{}, fmt.Errorf("invalid decision")
	}
	return d, nil
}
func (c *Client) Exposure(ctx context.Context, decisionID string) (Receipt, error) {
	var r Receipt
	err := c.post(ctx, "exposure", map[string]string{"decision_id": decisionID}, &r)
	return r, err
}

// Identify links a pre-login anonymous ID to a stable site visitor.
func (c *Client) Identify(ctx context.Context, visitor, anonymous string) (Receipt, error) {
	var r Receipt
	err := c.post(ctx, "identify", map[string]string{"visitor_id": visitor, "anonymous_id": anonymous}, &r)
	return r, err
}

// SiteEvent is independent of experiments. Experiment optionally limits conversion attribution.
type SiteEvent struct {
	VisitorID   string `json:"visitor_id"`
	Event       string `json:"event"`
	Experiment  string `json:"experiment,omitempty"`
	SessionID   string `json:"session_id,omitempty"`
	EventID     string `json:"event_id,omitempty"`
	AnonymousID string `json:"anonymous_id,omitempty"`
}

func (c *Client) TrackEvent(ctx context.Context, event SiteEvent) (Receipt, error) {
	var r Receipt
	err := c.post(ctx, "track", event, &r)
	return r, err
}

// Track records an event. Pass "" to include all matching experiments.
func (c *Client) Track(ctx context.Context, visitor, event, experiment string) (Receipt, error) {
	return c.TrackEvent(ctx, SiteEvent{VisitorID: visitor, Event: event, Experiment: experiment})
}
