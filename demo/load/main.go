// load drives the example programs from outside and prints one JSON line per run.
//
//	load http     ADDR CLIENTS SECONDS        keep-alive clients, each asks again as soon as it is answered
//	load streams  ADDR CLIENTS [MAX_SECONDS]  every client opens one stream and reads it to its end
//	load upstream ADDR DELAY_MS               a web site whose every page takes DELAY_MS
//	load racer    ADDR COUNT                  EasyRacer's scenario 3: once COUNT requests are open, answers one of them
//
// With -timeline FILE a run also writes one line per finished request or stream: milliseconds since the start.
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"sort"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	ipBindAddressNoPort = 24 // IP_BIND_ADDRESS_NO_PORT in linux/in.h
	soReusePort         = 15 // SO_REUSEPORT in asm-generic/socket.h
	dialLimit           = 4 * time.Second
)

var timeline = flag.String("timeline", "", "write the time of every finished request or stream to this file")

type report struct {
	Mode       string  `json:"mode"`
	Clients    int     `json:"clients"`
	Connected  int64   `json:"connected"`
	Served     int64   `json:"clients_served"` // clients that got at least one answer (or first token)
	Seconds    float64 `json:"seconds"`
	Done       int64   `json:"done"` // answers, or streams read to their end
	PerSecond  float64 `json:"per_second"`
	FirstP50   float64 `json:"first_p50_ms"` // time to a client's first answer or first token
	FirstP99   float64 `json:"first_p99_ms"`
	FirstMax   float64 `json:"first_max_ms"`
	P50        float64 `json:"p50_ms"`
	P99        float64 `json:"p99_ms"`
	Max        float64 `json:"max_ms"`
	LoadCores  float64 `json:"load_cores"`
	Errors     int64   `json:"errors"`
	FirstError string  `json:"first_error,omitempty"`
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "load:", err)
	os.Exit(1)
}

func number(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		fail(err)
	}
	return n
}

func quantile(sorted []float64, q float64) float64 {
	if len(sorted) == 0 {
		return -1
	}
	return sorted[min(int(q*float64(len(sorted))), len(sorted)-1)]
}

func cpuTime() time.Duration {
	var u syscall.Rusage
	_ = syscall.Getrusage(syscall.RUSAGE_SELF, &u)
	return time.Duration(u.Utime.Nano() + u.Stime.Nano())
}

// dialer gives client i a source address of its own per 10,000, and lets the kernel pick the port at connect.
func dialer(i int) *net.Dialer {
	return &net.Dialer{
		LocalAddr: &net.TCPAddr{IP: net.IPv4(127, 0, byte(1+os.Getpid()%200), byte(2+i/10_000))},
		Control: func(_, _ string, c syscall.RawConn) error {
			var set error
			if err := c.Control(func(fd uintptr) {
				set = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, ipBindAddressNoPort, 1)
			}); err != nil {
				return err
			}
			return set
		},
	}
}

type clients struct {
	conns  []net.Conn
	errs   atomic.Int64
	once   sync.Once
	first  string
	joined atomic.Int64
}

func (c *clients) note(err error) {
	c.errs.Add(1)
	c.once.Do(func() { c.first = err.Error() })
}

// dialAll opens n connections. A server that has stopped accepting must not hold the run up, so whatever is not
// connected after dialLimit stays out.
func dialAll(addr string, n int) *clients {
	c := &clients{conns: make([]net.Conn, n)}
	ctx, cancel := context.WithTimeout(context.Background(), dialLimit)
	defer cancel()
	next := atomic.Int64{}
	var wg sync.WaitGroup
	for range 256 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := int(next.Add(1)) - 1; i < n; i = int(next.Add(1)) - 1 {
				conn, err := dialer(i).DialContext(ctx, "tcp", addr)
				if err != nil {
					c.note(err)
					continue
				}
				c.conns[i] = conn
				c.joined.Add(1)
			}
		}()
	}
	wg.Wait()
	return c
}

var request = []byte("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")

func writeTimeline(at [][]float64) {
	if *timeline == "" {
		return
	}
	var all []float64
	for _, a := range at {
		all = append(all, a...)
	}
	sort.Float64s(all)
	var b bytes.Buffer
	for _, v := range all {
		fmt.Fprintf(&b, "%.2f\n", v)
	}
	if err := os.WriteFile(*timeline, b.Bytes(), 0o644); err != nil {
		fail(err)
	}
}

func runHTTP(addr string, n, seconds int) {
	c := dialAll(addr, n)
	first := make([]float64, n)
	took := make([][]float64, n)
	at := make([][]float64, n)
	var done, served atomic.Int64
	cpu := cpuTime()
	start := time.Now()
	end := start.Add(time.Duration(seconds) * time.Second)
	var wg sync.WaitGroup
	for i, conn := range c.conns {
		first[i] = -1
		if conn == nil {
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer conn.Close()
			_ = conn.SetDeadline(end)
			r := bufio.NewReaderSize(conn, 256)
			for {
				sent := time.Now()
				if _, err := conn.Write(request); err != nil {
					if !os.IsTimeout(err) {
						c.note(err)
					}
					return
				}
				resp, err := http.ReadResponse(r, nil)
				if err != nil {
					if !os.IsTimeout(err) {
						c.note(err)
					}
					return
				}
				if _, err := io.Copy(io.Discard, resp.Body); err != nil || resp.StatusCode != 200 {
					if err != nil && !os.IsTimeout(err) {
						c.note(err)
					}
					return
				}
				now := time.Now()
				if now.After(end) {
					return
				}
				if first[i] < 0 {
					first[i] = float64(now.Sub(start).Microseconds()) / 1e3
					served.Add(1)
				}
				took[i] = append(took[i], float64(now.Sub(sent).Microseconds())/1e3)
				if *timeline != "" {
					at[i] = append(at[i], float64(now.Sub(start).Microseconds())/1e3)
				}
				done.Add(1)
			}
		}()
	}
	wg.Wait()
	wall := time.Since(start).Seconds()
	writeTimeline(at)
	finish("http", c, n, wall, done.Load(), served.Load(), first, took, cpuTime()-cpu)
}

func runStreams(addr string, n, maxSeconds int) {
	c := dialAll(addr, n)
	first := make([]float64, n)
	took := make([][]float64, n)
	at := make([][]float64, n)
	var done, served atomic.Int64
	cpu := cpuTime()
	start := time.Now()
	end := start.Add(time.Duration(maxSeconds) * time.Second)
	var wg sync.WaitGroup
	for i, conn := range c.conns {
		first[i] = -1
		if conn == nil {
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer conn.Close()
			_ = conn.SetDeadline(end)
			if _, err := conn.Write(request); err != nil {
				c.note(err)
				return
			}
			buf := make([]byte, 4096)
			tail := []byte{}
			for {
				k, err := conn.Read(buf)
				if k > 0 && first[i] < 0 {
					tail = append(tail, buf[:k]...)
					if bytes.Contains(tail, []byte("data: ")) {
						first[i] = float64(time.Since(start).Microseconds()) / 1e3
						served.Add(1)
						if *timeline != "" {
							at[i] = append(at[i], first[i])
						}
						tail = nil
					}
				}
				if err == io.EOF {
					took[i] = append(took[i], float64(time.Since(start).Microseconds())/1e3)
					done.Add(1)
					return
				}
				if err != nil {
					if !os.IsTimeout(err) {
						c.note(err)
					}
					return
				}
			}
		}()
	}
	wg.Wait()
	wall := time.Since(start).Seconds()
	writeTimeline(at)
	finish("streams", c, n, wall, done.Load(), served.Load(), first, took, cpuTime()-cpu)
}

func finish(mode string, c *clients, n int, wall float64, done, served int64, first []float64, took [][]float64, cpu time.Duration) {
	var got, all []float64
	for _, f := range first {
		if f >= 0 {
			got = append(got, f)
		}
	}
	for _, t := range took {
		all = append(all, t...)
	}
	sort.Float64s(got)
	sort.Float64s(all)
	out, _ := json.Marshal(report{
		Mode: mode, Clients: n, Connected: c.joined.Load(), Served: served, Seconds: wall, Done: done,
		PerSecond: float64(done) / wall,
		FirstP50:  quantile(got, 0.5), FirstP99: quantile(got, 0.99), FirstMax: quantile(got, 1),
		P50: quantile(all, 0.5), P99: quantile(all, 0.99), Max: quantile(all, 1),
		LoadCores: cpu.Seconds() / wall, Errors: c.errs.Load(), FirstError: c.first,
	})
	fmt.Println(string(out))
}

// runUpstream answers every request after the delay. With -timeline it writes, on exit, when each request came in.
func runUpstream(addr string, delayMs int) {
	var mu sync.Mutex
	var start time.Time
	var seen []float64
	var open, peak atomic.Int64
	serveWide(addr, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/reset" || r.URL.Path == "/report" {
			mu.Lock()
			defer mu.Unlock()
			if r.URL.Path == "/report" {
				_ = json.NewEncoder(w).Encode(map[string]any{"requests": len(seen), "peak_at_once": peak.Load(), "finished_ms": seen})
			}
			start, seen = time.Time{}, nil
			peak.Store(0)
			return
		}
		mu.Lock()
		if start.IsZero() {
			start = time.Now()
		}
		mu.Unlock()
		now := open.Add(1)
		for p := peak.Load(); now > p && !peak.CompareAndSwap(p, now); p = peak.Load() {
		}
		time.Sleep(time.Duration(delayMs) * time.Millisecond)
		open.Add(-1)
		w.Header().Set("Connection", "close")
		_, _ = io.WriteString(w, "a page\n")
		mu.Lock()
		seen = append(seen, float64(time.Since(start).Microseconds())/1e3)
		mu.Unlock()
	}))
}

// serveWide serves on eight sockets of one address. One socket queues at most 4,096 new connections here (net.core.somaxconn).
// A client that opens 10,000 faster than that overflows it, and the kernel tries those again a full second later: the run then
// measures this server and not the client.
func serveWide(addr string, handler http.Handler) {
	config := net.ListenConfig{Control: func(_, _ string, c syscall.RawConn) error {
		var err error
		if e := c.Control(func(fd uintptr) { err = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, soReusePort, 1) }); e != nil {
			return e
		}
		return err
	}}
	ended := make(chan error)
	for range 8 {
		listener, err := config.Listen(context.Background(), "tcp", addr)
		if err != nil {
			fail(err)
		}
		go func() { ended <- http.Serve(listener, handler) }()
	}
	fail(<-ended)
}

// runRacer holds every request until count are open, answers one and leaves the others hanging until they go away.
func runRacer(addr string, count int) {
	var open, peak atomic.Int64
	var won atomic.Bool
	ready := make(chan struct{})
	mux := http.NewServeMux()
	mux.HandleFunc("/report", func(w http.ResponseWriter, _ *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{"open": open.Load(), "peak_at_once": peak.Load()})
	})
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		now := open.Add(1)
		defer open.Add(-1)
		for p := peak.Load(); now > p && !peak.CompareAndSwap(p, now); p = peak.Load() {
		}
		if now == int64(count) {
			close(ready)
		}
		select {
		case <-ready:
			if won.CompareAndSwap(false, true) {
				w.Header().Set("Connection", "close")
				_, _ = io.WriteString(w, "right")
				return
			}
			<-r.Context().Done()
		case <-r.Context().Done():
		}
	})
	serveWide(addr, mux)
}

func main() {
	flag.Parse()
	a := flag.Args()
	var l syscall.Rlimit
	if syscall.Getrlimit(syscall.RLIMIT_NOFILE, &l) == nil && l.Cur < l.Max {
		l.Cur = l.Max
		_ = syscall.Setrlimit(syscall.RLIMIT_NOFILE, &l)
	}
	switch {
	case len(a) == 4 && a[0] == "http":
		runHTTP(a[1], number(a[2]), number(a[3]))
	case len(a) >= 3 && a[0] == "streams":
		limit := 120
		if len(a) > 3 {
			limit = number(a[3])
		}
		runStreams(a[1], number(a[2]), limit)
	case len(a) == 3 && a[0] == "upstream":
		runUpstream(a[1], number(a[2]))
	case len(a) == 3 && a[0] == "racer":
		runRacer(a[1], number(a[2]))
	default:
		flag.Usage()
		os.Exit(2)
	}
}
