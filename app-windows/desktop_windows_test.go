// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"runtime"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

func TestWebView2Demo(t *testing.T) {
	if os.Getenv("ORECCHINO_WEBVIEW2_SMOKE") != "1" {
		t.Skip("requires an interactive Windows runner with WebView2")
	}

	// Go tests can run on a different thread from the package initializer.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := windows.CoInitializeEx(0, windows.COINIT_APARTMENTTHREADED); err != nil && err != syscall.Errno(windows.S_FALSE) {
		t.Fatal(err)
	}
	defer windows.CoUninitialize()

	dataDir, err := os.MkdirTemp("", "orecchino-webview2-")
	if err != nil {
		t.Fatal(err)
	}
	// The native runtime may still hold profile files while it shuts down.
	defer os.RemoveAll(dataDir)
	a := &app{receiver: NewReceiver(), dataDir: dataDir}
	a.receiver.SetDemo(true)
	defer a.receiver.SetDemo(false)

	mux := http.NewServeMux()
	a.register(mux)
	var stateRequests atomic.Int32
	server := httptest.NewUnstartedServer(nil)
	token := strings.Repeat("a", 64)
	server.Config.Handler = localAccess(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/state" {
			stateRequests.Add(1)
		}
		mux.ServeHTTP(w, r)
	}), server.Listener.Addr().String(), token)
	server.Start()
	defer server.Close()

	t.Log("Opening the native WebView2 window")
	window, err := openDesktopWindow(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	defer window.Destroy()
	var ready atomic.Bool
	if err := window.Bind("orecchinoDemoReady", func() {
		ready.Store(true)
		window.Destroy()
	}); err != nil {
		t.Fatal(err)
	}
	window.Init(`window.addEventListener('DOMContentLoaded', () => {
  const timer = setInterval(() => {
    const banner = document.getElementById('simulation-banner');
    if (banner && !banner.hidden && banner.getClientRects().length > 0) {
      clearInterval(timer);
      window.orecchinoDemoReady();
    }
  }, 50);
});`)
	timeout := time.AfterFunc(45*time.Second, window.Destroy)
	defer timeout.Stop()
	window.Navigate(server.URL + "/?start=" + token)
	window.Run()
	if !ready.Load() || stateRequests.Load() == 0 {
		t.Fatalf("the native demo banner did not render (%d state requests)", stateRequests.Load())
	}
}
