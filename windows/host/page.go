package main

import (
	"context"
	"fmt"
	"html/template"
	"net"
	"net/http"
	"sync"
	"time"
)

// statusPage is what the browser shows while Pinchfork itself isn't there to answer: that it's
// starting, or why it can't. Without it, people would only see that the site can't be reached.
type statusPage struct {
	address string

	mu      sync.Mutex
	problem string
	server  *http.Server
}

var pageTemplate = template.Must(template.New("page").Parse(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Pinchfork</title>
<style>
  :root { color-scheme: light dark; }
  body { font: 16px/1.5 "Segoe UI", system-ui, sans-serif; margin: 0; min-height: 100vh; display: grid; place-items: center; }
  main { max-width: 42rem; padding: 2rem; }
  h1 { font-size: 1.5rem; margin: 0 0 .5rem; }
  p { margin: 0 0 1rem; }
  pre { white-space: pre-wrap; overflow-wrap: anywhere; padding: 1rem; border-radius: .5rem; background: color-mix(in srgb, currentColor 8%, transparent); font: 14px/1.5 Consolas, monospace; }
</style>
</head>
<body>
<main>
{{if .}}<h1>Pinchfork can't start</h1>
<pre>{{.}}</pre>
<p>It keeps trying, so this page opens Pinchfork by itself once that's fixed.</p>
{{else}}<h1>Pinchfork is starting</h1>
<p>This can take a minute, longer the first time and after an update. The page opens by itself.</p>
{{end}}</main>
<script>
  // Not a plain refresh: that would land on the browser's own error page when it comes just
  // between this page and Pinchfork
  let before;
  setInterval(async () => {
    try {
      const response = await fetch(location.href, { cache: "no-store" });
      const now = response.status + await response.text();
      if (before && before !== now) location.reload();
      before = now;
    } catch {}
  }, 1500);
</script>
</body>
</html>
`))

func (p *statusPage) ServeHTTP(w http.ResponseWriter, _ *http.Request) {
	p.mu.Lock()
	problem := p.problem
	p.mu.Unlock()

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusServiceUnavailable)
	pageTemplate.Execute(w, problem)
}

// show puts the page up, with a problem or "" for just starting
func (p *statusPage) show(problem string) error {
	p.mu.Lock()
	defer p.mu.Unlock()

	p.problem = problem
	if p.server != nil {
		return nil
	}

	listener, err := net.Listen("tcp4", p.address)
	if err != nil {
		return fmt.Errorf("can't use %s: %w", p.address, err)
	}
	p.server = &http.Server{Handler: p, ReadHeaderTimeout: 5 * time.Second}
	go p.server.Serve(listener)
	return nil
}

// hide makes way for the app, which uses the same address
func (p *statusPage) hide() {
	p.mu.Lock()
	defer p.mu.Unlock()

	if p.server != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if p.server.Shutdown(ctx) != nil {
			p.server.Close()
		}
		p.server = nil
	}
}
