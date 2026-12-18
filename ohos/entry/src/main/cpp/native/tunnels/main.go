package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/cloudflare/cloudflared/cmd/cloudflared/cliutil"
	"github.com/cloudflare/cloudflared/cmd/cloudflared/tunnel"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/urfave/cli/v2"
	"golang.ngrok.com/ngrok/v2"
)

type endpointStatus struct {
	URL   string `json:"url"`
	Valid bool   `json:"valid"`
}

type tunnelStatus struct {
	State     string           `json:"state"`
	Provider  string           `json:"provider"`
	Endpoints []endpointStatus `json:"endpoints"`
	Message   string           `json:"message"`
}

var (
	stateMu      sync.Mutex
	currentGen   int64 = 0
	currentState       = tunnelStatus{State: "disconnected", Endpoints: []endpointStatus{}}
	stopCurrent  func()
	quickURLExpr       = regexp.MustCompile(`https://[-a-zA-Z0-9]+\.trycloudflare\.com`)
)

func setState(gen int64, state string, endpoints []endpointStatus, message string) {
	stateMu.Lock()
	defer stateMu.Unlock()
	if gen != currentGen {
		return
	}
	if endpoints == nil {
		endpoints = []endpointStatus{}
	}
	currentState = tunnelStatus{State: state, Provider: currentState.Provider, Endpoints: endpoints, Message: message}
}

func statusJSON() string {
	stateMu.Lock()
	defer stateMu.Unlock()
	copyStatus := currentState
	if copyStatus.Endpoints == nil {
		copyStatus.Endpoints = []endpointStatus{}
	}
	data, _ := json.Marshal(copyStatus)
	return string(data)
}

func stopRunning() {
	stateMu.Lock()
	currentGen++
	stop := stopCurrent
	stopCurrent = nil
	currentState = tunnelStatus{State: "disconnected", Endpoints: []endpointStatus{}}
	stateMu.Unlock()
	if stop != nil {
		stop()
	}
}

//export NativeStartTunnel
func NativeStartTunnel(provider *C.char, localURL *C.char, arg1 *C.char, arg2 *C.char, logFile *C.char) C.int {
	p := C.GoString(provider)
	urlStr := C.GoString(localURL)
	a1 := C.GoString(arg1)
	a2 := C.GoString(arg2)
	logPath := C.GoString(logFile)

	stopRunning()
	stateMu.Lock()
	currentGen++
	gen := currentGen
	currentState = tunnelStatus{State: "connecting", Provider: p, Endpoints: []endpointStatus{}}
	stateMu.Unlock()

	switch p {
	case "cloudflare":
		if a1 == "token" {
			if strings.TrimSpace(a2) == "" {
				setState(gen, "error", nil, "Cloudflare tunnel token is required")
				return 0
			}
			startCloudflare(gen, urlStr, true, a2, logPath)
		} else {
			startCloudflare(gen, urlStr, false, "", logPath)
		}
	case "ngrok":
		if strings.TrimSpace(a1) == "" {
			setState(gen, "error", nil, "ngrok authtoken is required")
			return 0
		}
		startNgrok(gen, urlStr, a1, a2)
	default:
		setState(gen, "error", nil, fmt.Sprintf("unsupported native tunnel provider: %s", p))
	}
	return 0
}

//export NativeStopTunnel
func NativeStopTunnel() {
	stopRunning()
}

//export NativeGetStatus
func NativeGetStatus() *C.char {
	return C.CString(statusJSON())
}

//export FreeCString
func FreeCString(p *C.char) {
	C.free(unsafe.Pointer(p))
}

func registerStop(gen int64, stop func()) bool {
	stateMu.Lock()
	defer stateMu.Unlock()
	if gen != currentGen {
		return false
	}
	stopCurrent = stop
	return true
}

func startNgrok(gen int64, localURL string, token string, domain string) {
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	var once sync.Once
	stop := func() {
		once.Do(func() {
			cancel()
			select {
			case <-done:
			case <-time.After(5 * time.Second):
			}
		})
	}
	if !registerStop(gen, stop) {
		cancel()
		return
	}
	go func() {
		defer close(done)
		agent, err := ngrok.NewAgent(
			ngrok.WithAuthtoken(token),
			ngrok.WithAutoConnect(true),
			ngrok.WithAgentMetadata("MobileMCP HarmonyOS"),
		)
		if err != nil {
			setState(gen, "error", nil, fmt.Sprintf("ngrok: %v", err))
			return
		}
		opts := []ngrok.EndpointOption{}
		trimmedDomain := strings.TrimSpace(domain)
		if trimmedDomain != "" {
			urlSpec := trimmedDomain
			if !strings.Contains(urlSpec, "://") {
				urlSpec = "https://" + urlSpec
			}
			opts = append(opts, ngrok.WithURL(urlSpec))
		}
		listener, err := agent.Listen(ctx, opts...)
		if err != nil {
			if ctx.Err() == nil {
				setState(gen, "error", nil, fmt.Sprintf("ngrok: %v", err))
			}
			return
		}
		publicURL := listener.URL().String()
		setState(gen, "connected", []endpointStatus{{URL: publicURL, Valid: true}}, "")
		proxy, err := newLocalProxy(localURL)
		if err != nil {
			setState(gen, "error", nil, fmt.Sprintf("local proxy: %v", err))
			_ = listener.CloseWithContext(context.Background())
			_ = agent.Disconnect()
			return
		}
		serveErr := make(chan error, 1)
		go func() {
			serveErr <- http.Serve(listener, proxy)
		}()
		select {
		case <-ctx.Done():
			_ = listener.CloseWithContext(context.Background())
			_ = agent.Disconnect()
		case err := <-serveErr:
			_ = agent.Disconnect()
			if ctx.Err() == nil {
				msg := "ngrok tunnel stopped"
				if err != nil {
					msg = fmt.Sprintf("ngrok: %v", err)
				}
				setState(gen, "error", nil, msg)
			}
		}
	}()
}

func newLocalProxy(localURL string) (http.Handler, error) {
	target, err := url.Parse(localURL)
	if err != nil {
		return nil, err
	}
	if target.Scheme != "http" && target.Scheme != "https" {
		return nil, errors.New("local URL must be http or https")
	}
	proxy := httputil.NewSingleHostReverseProxy(target)
	transport := http.DefaultTransport.(*http.Transport).Clone()
	if target.Scheme == "https" {
		transport.TLSClientConfig = &tls.Config{InsecureSkipVerify: true} // local self-signed certificate
	}
	proxy.Transport = transport
	proxy.FlushInterval = -1
	baseDirector := proxy.Director
	proxy.Director = func(req *http.Request) {
		originalHost := req.Host
		baseDirector(req)
		if originalHost != "" {
			req.Header.Set("X-Forwarded-Host", originalHost)
		}
		req.Header.Set("X-Forwarded-Proto", "https")
	}
	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		http.Error(w, "tunnel local service unavailable: "+err.Error(), http.StatusBadGateway)
	}
	return proxy, nil
}

func startCloudflare(gen int64, localURL string, tokenMode bool, token string, logFile string) {
	ctx, cancel := context.WithCancel(context.Background())
	shutdown := make(chan struct{})
	done := make(chan struct{})
	var once sync.Once
	stop := func() {
		once.Do(func() {
			cancel()
			close(shutdown)
			select {
			case <-done:
			case <-time.After(5 * time.Second):
			}
		})
	}
	if !registerStop(gen, stop) {
		cancel()
		return
	}
	if strings.TrimSpace(logFile) == "" {
		logFile = filepath.Join(os.TempDir(), "cloudflared-tunnel.log")
	}
	runLogPath := fmt.Sprintf("%s.%d", logFile, gen)
	_ = os.Remove(runLogPath)
	go func() {
		defer close(done)
		_ = os.Setenv("QUIC_GO_DISABLE_ECN", "1")
		if len(os.Args) == 0 {
			os.Args = []string{"cloudflared"}
		}
		cli.OsExiter = func(code int) {}
		registry := prometheus.NewRegistry()
		prometheus.DefaultRegisterer = registry
		prometheus.DefaultGatherer = registry
		logHandle, logErr := os.OpenFile(runLogPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o644)
		oldStderr := os.Stderr
		oldStdout := os.Stdout
		if logErr == nil {
			os.Stderr = logHandle
			os.Stdout = logHandle
		}
		defer func() {
			os.Stderr = oldStderr
			os.Stdout = oldStdout
			if logHandle != nil {
				_ = logHandle.Close()
			}
		}()
		info := cliutil.GetBuildInfo("", "")
		tunnel.Init(info, shutdown)
		app := &cli.App{Name: "cloudflared"}
		app.Flags = tunnel.Flags()
		app.Commands = tunnel.Commands()
		args := []string{"cloudflared", "tunnel", "--no-autoupdate", "--output", "json", "--metrics", "127.0.0.1:0"}
		if tokenMode {
			args = append(args, "run", "--token", token)
		} else {
			args = append(args, "--url", localURL)
			if strings.HasPrefix(localURL, "https://") {
				args = append(args, "--no-tls-verify")
			}
		}
		go tailCloudflareLog(ctx, gen, runLogPath, tokenMode, localURL)
		err := app.RunContext(ctx, args)
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			setState(gen, "error", nil, fmt.Sprintf("cloudflared: %v", err))
		} else {
			setState(gen, "error", nil, "cloudflared exited unexpectedly")
		}
	}()
}

func tailCloudflareLog(ctx context.Context, gen int64, logFile string, tokenMode bool, localURL string) {
	var offset int64 = 0
	var pending string
	for {
		select {
		case <-ctx.Done():
			return
		default:
		}
		file, err := os.Open(logFile)
		if err == nil {
			info, statErr := file.Stat()
			if statErr == nil && info.Size() > offset {
				if _, seekErr := file.Seek(offset, io.SeekStart); seekErr == nil {
					data, readErr := io.ReadAll(file)
					if readErr == nil {
						offset += int64(len(data))
						pending += string(data)
						for {
							idx := strings.IndexByte(pending, '\n')
							if idx < 0 {
								break
							}
							line := pending[:idx]
							pending = pending[idx+1:]
							handleCloudflareLine(gen, line, tokenMode, localURL)
						}
					}
				}
			}
			_ = file.Close()
		}
		time.Sleep(250 * time.Millisecond)
	}
}

func handleCloudflareLine(gen int64, line string, tokenMode bool, localURL string) {
	line = strings.TrimSpace(line)
	if line == "" {
		return
	}
	message := line
	var parsed map[string]interface{}
	if json.Unmarshal([]byte(line), &parsed) == nil {
		if msg, ok := parsed["message"].(string); ok {
			message = msg
		}
	}
	if !tokenMode {
		if match := quickURLExpr.FindString(line); match != "" && !strings.Contains(match, "//api.") {
			setState(gen, "connected", []endpointStatus{{URL: match, Valid: true}}, "")
		}
		return
	}
	if strings.Contains(message, "Registered tunnel connection") {
		stateMu.Lock()
		current := currentState.State
		var existing []endpointStatus
		if currentState.Provider == "cloudflare" {
			existing = append(existing, currentState.Endpoints...)
		}
		stateMu.Unlock()
		if current == "connecting" || current == "error" {
			setState(gen, "connected", existing, "")
		}
	}
	if strings.Contains(message, "Updated to new configuration") {
		endpoints := parseCloudflareIngress(parsed, localURL)
		if endpoints != nil {
			setState(gen, "connected", endpoints, "")
		}
	}
}

func parseCloudflareIngress(logLine map[string]interface{}, localURL string) []endpointStatus {
	var configValue interface{}
	if logLine != nil {
		configValue = logLine["config"]
	}
	var configMap map[string]interface{}
	switch value := configValue.(type) {
	case string:
		_ = json.Unmarshal([]byte(value), &configMap)
	case map[string]interface{}:
		configMap = value
	}
	if configMap == nil {
		return nil
	}
	ingress, ok := configMap["ingress"].([]interface{})
	if !ok {
		return nil
	}
	localPort := ""
	if parsed, err := url.Parse(localURL); err == nil {
		localPort = parsed.Port()
		if localPort == "" {
			if parsed.Scheme == "https" {
				localPort = "443"
			} else {
				localPort = "80"
			}
		}
	}
	endpoints := []endpointStatus{}
	for _, item := range ingress {
		entry, ok := item.(map[string]interface{})
		if !ok {
			continue
		}
		hostname, _ := entry["hostname"].(string)
		if hostname == "" {
			continue
		}
		service, _ := entry["service"].(string)
		endpoints = append(endpoints, endpointStatus{
			URL:   "https://" + hostname,
			Valid: cloudflareServiceMatches(service, localPort),
		})
	}
	return endpoints
}

func cloudflareServiceMatches(service string, localPort string) bool {
	parsed, err := url.Parse(service)
	if err != nil {
		return false
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "localhost" && host != "127.0.0.1" {
		return false
	}
	port := parsed.Port()
	if port == "" {
		if strings.EqualFold(parsed.Scheme, "https") {
			port = "443"
		} else {
			port = "80"
		}
	}
	path := parsed.Path
	if path != "" && path != "/" {
		return false
	}
	return port == localPort && (strings.EqualFold(parsed.Scheme, "http") || strings.EqualFold(parsed.Scheme, "https"))
}

func main() {}
