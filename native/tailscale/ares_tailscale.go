// Copyright (c) 2026 Ares contributors
// SPDX-License-Identifier: BSD-3-Clause

// ares_tailscale is a deliberately small tsnet C ABI. It never creates a TUN,
// VpnService, HTTP proxy, inbound listener, or LocalAPI TCP endpoint.
package main

/*
#include <stdlib.h>
#include <string.h>
*/
import "C"

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net"
	"net/url"
	"strconv"
	"sync"
	"time"
	"unsafe"

	"tailscale.com/envknob"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/socks5"
	"tailscale.com/tsnet"
)

const proxyUsername = "ares"

var processNode struct {
	sync.Mutex
	server *tsnet.Server
	proxy  net.Listener
	addr   string
	cred   string
}

type startResult struct {
	OK            bool     `json:"ok"`
	State         string   `json:"state"`
	TailscaleIPs  []string `json:"tailscale_ips,omitempty"`
	ProxyHost     string   `json:"proxy_host,omitempty"`
	ProxyPort     int      `json:"proxy_port,omitempty"`
	ProxyUsername string   `json:"proxy_username,omitempty"`
	ProxyPassword string   `json:"proxy_password,omitempty"`
	Error         string   `json:"error,omitempty"`
}

type statusResult struct {
	OK           bool     `json:"ok"`
	State        string   `json:"state"`
	TailscaleIPs []string `json:"tailscale_ips,omitempty"`
	Error        string   `json:"error,omitempty"`
}

func jsonResult(v any) *C.char {
	raw, err := json.Marshal(v)
	if err != nil {
		return C.CString(`{"ok":false,"error":"status_unavailable"}`)
	}
	return C.CString(string(raw))
}

func validControlURL(raw string) bool {
	if raw == "" {
		return true
	}
	u, err := url.Parse(raw)
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") &&
		u.Host != "" && u.User == nil && u.RawQuery == "" && u.Fragment == ""
}

func randomCredential() (string, error) {
	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(raw[:]), nil
}

func statusFrom(st *ipnstate.Status) statusResult {
	result := statusResult{OK: true, State: "running"}
	if st == nil {
		result.State = "stopped"
		return result
	}
	if st.BackendState != "" {
		result.State = st.BackendState
	}
	for _, ip := range st.TailscaleIPs {
		result.TailscaleIPs = append(result.TailscaleIPs, ip.String())
	}
	return result
}

// start is synchronous by design; Dart invokes it on a helper isolate.
func start(dir, authKey, controlURL, hostname string, ephemeral bool) startResult {
	processNode.Lock()
	defer processNode.Unlock()
	if processNode.server != nil {
		return startResult{Error: "already_started"}
	}
	if dir == "" || hostname == "" || len(hostname) > 253 || !validControlURL(controlURL) {
		return startResult{Error: "invalid_configuration"}
	}

	// Belt and suspenders: disable uploads before constructing tsnet, and build
	// with ts_omit_logtail so release artifacts omit the uploader altogether.
	envknob.SetNoLogsNoSupport()
	s := &tsnet.Server{
		Dir:        dir,
		Hostname:   hostname,
		AuthKey:    authKey,
		ControlURL: controlURL,
		Ephemeral:  ephemeral,
		Logf:       func(string, ...any) {},
		// Tun is intentionally nil: userspace netstack, never Android VpnService.
	}
	processNode.server = s
	fail := func(code string) startResult {
		s.AuthKey = ""
		if processNode.proxy != nil {
			_ = processNode.proxy.Close()
		}
		_ = s.Close()
		processNode.server = nil
		processNode.proxy = nil
		processNode.addr = ""
		processNode.cred = ""
		return startResult{Error: code}
	}
	if err := s.Start(); err != nil {
		return fail("start_failed")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	st, err := s.Up(ctx)
	// tsnet ignores AuthKey after state exists. Do not retain it in the server.
	s.AuthKey = ""
	if err != nil {
		return fail("registration_failed")
	}

	cred, err := randomCredential()
	if err != nil {
		return fail("credential_generation_failed")
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return fail("loopback_failed")
	}
	proxy := &socks5.Server{
		Logf:     func(string, ...any) {},
		Username: proxyUsername,
		Password: cred,
		Dialer: func(ctx context.Context, network, address string) (net.Conn, error) {
			// The Dart layer applies the per-SavedConnection destination allow-list
			// before any request reaches this listener.
			return s.Dial(ctx, network, address)
		},
	}
	processNode.proxy = ln
	processNode.addr = ln.Addr().String()
	processNode.cred = cred
	go func() { _ = proxy.Serve(ln) }()

	host, portText, err := net.SplitHostPort(processNode.addr)
	if err != nil {
		return fail("loopback_failed")
	}
	port, err := strconv.Atoi(portText)
	if err != nil {
		return fail("loopback_failed")
	}
	status := statusFrom(st)
	return startResult{
		OK: true, State: status.State, TailscaleIPs: status.TailscaleIPs,
		ProxyHost: host, ProxyPort: port, ProxyUsername: proxyUsername,
		ProxyPassword: cred,
	}
}

//export ares_ts_start
func ares_ts_start(dir, authKey, controlURL, hostname *C.char, ephemeral C.int) *C.char {
	// C.CString inputs are owned and wiped by the Dart caller. GoString makes
	// the Go copy required by tsnet; start clears Server.AuthKey after Up.
	return jsonResult(start(C.GoString(dir), C.GoString(authKey), C.GoString(controlURL), C.GoString(hostname), ephemeral != 0))
}

//export ares_ts_status_json
func ares_ts_status_json() *C.char {
	processNode.Lock()
	defer processNode.Unlock()
	if processNode.server == nil {
		return jsonResult(statusResult{OK: true, State: "stopped"})
	}
	lc, err := processNode.server.LocalClient()
	if err != nil {
		return jsonResult(statusResult{Error: "status_unavailable"})
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	st, err := lc.Status(ctx)
	if err != nil {
		return jsonResult(statusResult{Error: "status_unavailable"})
	}
	return jsonResult(statusFrom(st))
}

func closeLocked() error {
	var errs []error
	if processNode.proxy != nil {
		errs = append(errs, processNode.proxy.Close())
	}
	if processNode.server != nil {
		processNode.server.AuthKey = ""
		errs = append(errs, processNode.server.Close())
	}
	processNode.proxy = nil
	processNode.server = nil
	processNode.addr = ""
	processNode.cred = ""
	return errors.Join(errs...)
}

//export ares_ts_close
func ares_ts_close() *C.char {
	processNode.Lock()
	defer processNode.Unlock()
	_ = closeLocked()
	return jsonResult(statusResult{OK: true, State: "stopped"})
}

//export ares_ts_logout
func ares_ts_logout() *C.char {
	processNode.Lock()
	defer processNode.Unlock()
	logoutFailed := false
	if processNode.server != nil {
		lc, err := processNode.server.LocalClient()
		if err != nil {
			logoutFailed = true
		} else {
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			if err := lc.Logout(ctx); err != nil {
				logoutFailed = true
			}
			cancel()
		}
	}
	_ = closeLocked()
	if logoutFailed {
		return jsonResult(statusResult{Error: "logout_failed"})
	}
	return jsonResult(statusResult{OK: true, State: "stopped"})
}

//export ares_ts_free
func ares_ts_free(ptr *C.char) {
	if ptr != nil {
		raw := unsafe.Pointer(ptr)
		length := C.strlen(ptr)
		C.memset(raw, 0, length)
		C.free(raw)
	}
}

func main() {}
