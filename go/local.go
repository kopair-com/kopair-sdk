package kopair

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"math/bits"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
)

type localState struct {
	mu         sync.Mutex
	fetch      sync.Mutex
	current    atomic.Pointer[snapshot]
	cancel     context.CancelFunc
	loaded     chan struct{}
	generation uint64
}
type snapshot struct {
	loaded      time.Time
	Version     int
	Client      string `json:"client_id"`
	Issued      int64  `json:"issued_at"`
	Experiments map[string]localExperiment
}
type localExperiment struct {
	ID, Salt, Grant string
	TTL             int64
	External        bool
	Paths           []string
	Rules           []rule
	Variants        []struct {
		Label  string
		Until  int
		Visual bool
	}
}
type rule struct {
	Op, Field  string
	Conditions []rule
	Values     []string
}

func (r rule) matches(values map[string]string) bool {
	if r.Op != "" {
		all := r.Op == "all"
		for _, child := range r.Conditions {
			if child.matches(values) != all {
				return !all
			}
		}
		return all
	}
	for _, v := range r.Values {
		if v != "" && values[r.Field] == v {
			return true
		}
	}
	return false
}

// start launches one background loader per client. Never hold mu across I/O.
func (c *Client) start() {
	l := &c.local
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.cancel != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	loaded := make(chan struct{})
	l.cancel, l.loaded = cancel, loaded
	generation := l.generation
	go func() {
		_ = c.refresh(ctx, generation)
		close(loaded)
		if c.interval == 0 {
			return
		}
		tick := time.NewTicker(c.interval)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				_ = c.refresh(ctx, generation)
			}
		}
	}()
}

// Ready waits for the initial rules when loading is in progress.
func (c *Client) Ready(ctx context.Context) bool {
	l := &c.local
	l.mu.Lock()
	done := l.loaded
	l.mu.Unlock()
	if done != nil && l.current.Load() == nil {
		select {
		case <-done:
		case <-ctx.Done():
			return false
		}
	}
	s := l.current.Load()
	return s != nil && time.Since(s.loaded) < 15*time.Minute
}

// StartLocal resumes automatic updates after StopLocal.
func (c *Client) StartLocal(ctx context.Context) error {
	c.start()
	if c.Ready(ctx) {
		return nil
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	return errors.New("kopair configuration unavailable")
}

func (c *Client) StopLocal() {
	l := &c.local
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.cancel != nil {
		l.cancel()
	}
	l.cancel, l.loaded = nil, nil
	l.generation++
	l.current.Store(nil)
}

func (c *Client) RefreshLocal(ctx context.Context) error {
	c.local.mu.Lock()
	generation := c.local.generation
	c.local.mu.Unlock()
	return c.refresh(ctx, generation)
}

func (c *Client) refresh(ctx context.Context, generation uint64) error {
	l := &c.local
	l.fetch.Lock()
	defer l.fetch.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	s := snapshot{loaded: time.Now()}
	err := c.post(ctx, "config", struct{}{}, &s)
	l.mu.Lock()
	defer l.mu.Unlock()
	if generation != l.generation {
		return context.Canceled
	}
	if err != nil {
		var failure *APIError
		if errors.As(err, &failure) && (failure.Status == 401 || failure.Status == 403 || failure.Status == 404) {
			c.local.current.Store(nil)
		}
		return err
	}
	if s.Version != 1 || s.Client == "" || s.Issued <= 0 || s.Experiments == nil {
		return errors.New("invalid configuration")
	}
	for _, e := range s.Experiments {
		if e.ID == "" || e.Grant == "" || e.Salt == "" || e.TTL <= 0 || e.TTL > 900 || len(e.Paths) == 0 || e.Rules == nil || len(e.Variants) < 2 {
			return errors.New("invalid experiment")
		}
	}
	c.local.current.Store(&s)
	return nil
}

var uuidPattern = regexp.MustCompile(`^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$`)
var visitorPattern = regexp.MustCompile(`^[a-zA-Z0-9_.:-]{1,128}$`)

// GetVariant returns an empty decision if no fresh, matching configuration exists.
func (c *Client) GetVariant(ctx context.Context, experiment, visitor string, opt Options) (Decision, error) {
	if ctx.Err() != nil {
		return Decision{}, ctx.Err()
	}
	s := c.local.current.Load()
	if s == nil {
		return Decision{}, nil
	}
	x, ok := s.Experiments[experiment]
	age := int64(time.Since(s.loaded) / time.Second)
	if !ok || age < 0 || age >= x.TTL {
		return Decision{}, nil
	}
	if opt.Path == "" {
		opt.Path = "/"
	}
	if !visitorPattern.MatchString(visitor) || x.External != (opt.Variant != "") || len(opt.Path) > 500 || strings.HasPrefix(opt.Path, "//") || strings.ContainsAny(opt.Path, `\*{}:?#%`) || strings.IndexFunc(opt.Path, func(r rune) bool { return unicode.IsControl(r) || unicode.IsSpace(r) }) >= 0 {
		return Decision{}, errors.New("invalid local decision input")
	}
	match := false
	for _, p := range x.Paths {
		if strings.HasPrefix(opt.Path, p) {
			match = true
			break
		}
	}
	if !match {
		return Decision{}, nil
	}
	values := make(map[string]string)
	for _, k := range []string{"language", "country", "viewport", "referrer", "utm_source", "utm_medium", "utm_campaign"} {
		if v := opt.Context[k]; v != "" {
			values[k] = v
		}
	}
	for _, r := range x.Rules {
		if !r.matches(values) {
			return Decision{}, nil
		}
	}
	uid := siteUnit(s.Client, "visitor", visitor)
	bucket := int(murmur32("kp:v2|"+uid+"|"+x.Salt) % 10000)
	for _, v := range x.Variants {
		if x.External && opt.Variant != v.Label || !x.External && bucket >= v.Until {
			continue
		}
		var b [16]byte
		if _, err := rand.Read(b[:]); err != nil {
			return Decision{}, err
		}
		view := fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
		raw, err := json.Marshal(map[string]any{"e": x.ID, "u": uid, "v": v.Label, "p": opt.Path, "n": view, "g": x.Grant, "t": s.Issued, "age": age, "c": values})
		if err != nil {
			return Decision{}, err
		}
		return Decision{Variant: v.Label, DecisionID: "l1." + string(raw), VisualChanges: v.Visual}, nil
	}
	return Decision{}, nil
}

func siteUnit(client, kind, value string) string {
	if uuidPattern.MatchString(value) {
		return strings.ToLower(value)
	}
	var h [4]uint32
	for i := range h {
		h[i] = murmur32(fmt.Sprintf("kp:unit:%d|%s|%s|%s", i, client, kind, value))
	}
	return fmt.Sprintf("%08x-%04x-%04x-%04x-%04x%08x", h[0], h[1]>>16, h[1]&65535, h[2]>>16, h[2]&65535, h[3])
}

func murmur32(input string) uint32 {
	var hash uint32
	bytes := []byte(input)
	i := 0
	for i+4 <= len(bytes) {
		key := uint32(bytes[i]) | uint32(bytes[i+1])<<8 | uint32(bytes[i+2])<<16 | uint32(bytes[i+3])<<24
		i += 4
		key *= 0xcc9e2d51
		key = bits.RotateLeft32(key, 15)
		key *= 0x1b873593
		hash ^= key
		hash = bits.RotateLeft32(hash, 13)
		hash = hash*5 + 0xe6546b64
	}
	var tail uint32
	switch len(bytes) - i {
	case 3:
		tail ^= uint32(bytes[i+2]) << 16
		fallthrough
	case 2:
		tail ^= uint32(bytes[i+1]) << 8
		fallthrough
	case 1:
		tail ^= uint32(bytes[i])
		tail *= 0xcc9e2d51
		tail = bits.RotateLeft32(tail, 15)
		tail *= 0x1b873593
		hash ^= tail
	}
	hash ^= uint32(len(bytes))
	hash ^= hash >> 16
	hash *= 0x85ebca6b
	hash ^= hash >> 13
	hash *= 0xc2b2ae35
	hash ^= hash >> 16
	return hash
}
