package main

import (
	"context"
	"errors"
	"github.com/kopair-com/kopair-sdk/go"
	"os"
	"strings"
)

func main() {
	c, err := kopair.New(os.Getenv("TEST_KEY"), kopair.Config{BaseURL: os.Getenv("TEST_URL")})
	if err != nil {
		panic(err)
	}
	ctx := context.Background()
	if !c.Ready(ctx) {
		panic("not ready")
	}
	opt := kopair.Options{Path: "/pay", Context: map[string]string{"country": "DE"}}
	for i := 0; i < 100; i++ {
		d, err := c.GetVariant(ctx, "checkout", "user_123", opt)
		if err != nil || d.Variant != "B" || !strings.Contains(d.DecisionID, "de65f47a-0c5c-974f-d0e1-70029a2cfced") {
			panic("wrong local decision")
		}
	}
	if d, _ := c.GetVariant(ctx, "checkout", "a", kopair.Options{Path: "/pay", Context: map[string]string{"language": "ru", "viewport": "mobile"}}); d.Variant != "A" {
		panic("nested rule")
	}
	if d, _ := c.GetVariant(ctx, "checkout", "a", kopair.Options{Path: "/pay"}); d.Variant != "" {
		panic("audience")
	}
	if d, _ := c.GetVariant(ctx, "checkout", "c", opt); d.Variant != "" {
		panic("traffic")
	}
	if d, _ := c.GetVariant(ctx, "checkout", "a", opt); d.Variant != "A" {
		panic("visitor A")
	}
	if _, err := c.Identify(ctx, "a", "user_123"); err != nil {
		panic(err)
	}
	if d, _ := c.GetVariant(ctx, "checkout", "a", opt); d.Variant != "A" {
		panic("changed after login")
	}
	if err := c.RefreshLocal(ctx); err != nil {
		panic(err)
	}
	for _, expected := range []string{"A", ""} {
		if c.RefreshLocal(ctx) == nil {
			panic("refresh should fail")
		}
		if d, _ := c.GetVariant(ctx, "checkout", "a", opt); d.Variant != expected {
			panic("invalid fallback")
		}
	}
	c.StopLocal()
	zero := 0
	c, err = kopair.New(os.Getenv("TEST_KEY"), kopair.Config{BaseURL: os.Getenv("TEST_URL"), RefreshInterval: &zero})
	if err != nil || !c.Ready(ctx) {
		panic("not ready after restart")
	}
	stream := make(chan kopair.Decision, 20)
	for i := 0; i < cap(stream); i++ {
		go func() { d, _ := c.GetVariant(ctx, "checkout", "a", opt); stream <- d }()
	}
	seen := map[string]bool{}
	for i := 0; i < cap(stream); i++ {
		d := <-stream
		if d.Variant != "A" || seen[d.DecisionID] {
			panic("concurrent decisions")
		}
		seen[d.DecisionID] = true
	}
	if d, _ := c.GetVariant(ctx, "checkout", "a", opt); d.Variant != "A" {
		panic("local decision")
	}
	c.StopLocal()
	web, err := c.GetVariantRemote(ctx, "checkout", "visitor", kopair.Options{Path: "/checkout"})
	if err != nil || web.Variant != "A" || !web.VisualChanges {
		panic("visual decision")
	}
	d, err := c.GetVariantRemote(ctx, "signup", "visitor", kopair.Options{Path: "/start", Variant: "B", Context: map[string]string{"language": "en"}})
	if err != nil || d.Variant != "B" {
		panic("decision")
	}
	if r, err := c.Exposure(ctx, d.DecisionID); err != nil || r.Accepted != 2 {
		panic("exposure")
	}
	if r, err := c.Track(ctx, "visitor", "purchase", "signup"); err != nil || r.Accepted != 1 {
		panic("conversion")
	}
	if d, err := c.GetVariantRemote(ctx, "signup", "other", kopair.Options{Path: "/start"}); err != nil || d.Variant != "" {
		panic("control fallback")
	}
	if r, err := c.Identify(ctx, "visitor", "anon"); err != nil || r.Accepted != 1 {
		panic("identity")
	}
	if r, err := c.TrackEvent(ctx, kopair.SiteEvent{VisitorID: "visitor", Event: "signup", SessionID: "s1", EventID: "e1", AnonymousID: "anon"}); err != nil || r.Accepted != 1 || r.Conversions != 0 {
		panic("site event")
	}
	_, err = c.Identify(ctx, "other", "anon")
	var failure *kopair.APIError
	if !errors.As(err, &failure) || failure.Status != 409 {
		panic("missing API error")
	}
	if r, err := c.TrackEvent(ctx, kopair.SiteEvent{VisitorID: "user_123", Event: "purchase"}); err != nil || r.Accepted != 1 {
		panic("automatic session")
	}
}
