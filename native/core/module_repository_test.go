package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestModuleRepositorySwitchAndHistory(t *testing.T) {
	index, err := json.Marshal(map[string]any{
		"format": moduleIndexFormat,
		"modules": []moduleIndexEntry{{
			ID: "example", Name: "Example", Version: "1.0.0", API: moduleAPIVersion,
			Repo: "owner/example", Tag: "v1.0.0", Path: "example",
			SHA256: map[string]string{moduleManifest: strings.Repeat("0", 64), moduleEntry: strings.Repeat("0", 64)},
		}},
	})
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/index.json" {
			_, _ = writer.Write(index)
			return
		}
		http.NotFound(writer, request)
	}))
	t.Cleanup(server.Close)

	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: server.Client()}, cacheDirectory: t.TempDir(), directory: t.TempDir()}
	ctx := context.Background()
	address := server.URL + "/index.json"

	status, err := engine.switchModuleRepository(ctx, address)
	if err != nil {
		t.Fatal(err)
	}
	if status["url"] != address || status["official"] != false || status["count"] != 1 {
		t.Fatalf("status = %v", status)
	}
	history, _ := status["history"].([]map[string]any)
	if len(history) != 1 || history[0]["url"] != address || history[0]["count"] != 1 {
		t.Fatalf("history = %v", status["history"])
	}

	restarted := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: server.Client()}, cacheDirectory: t.TempDir(), directory: engine.directory}
	if restarted.currentModuleRepositoryAddress() != address {
		t.Fatalf("address after restart = %q", restarted.currentModuleRepositoryAddress())
	}

	if _, err := engine.switchModuleRepository(ctx, "not-a-url"); err == nil {
		t.Fatal("invalid address accepted")
	}

	status, err = engine.switchModuleRepository(ctx, "")
	if err != nil || status["official"] != true || status["url"] != "" {
		t.Fatalf("official status = %v, %v", status, err)
	}

	status, err = engine.forgetModuleRepository(address)
	if err != nil {
		t.Fatal(err)
	}
	if history, _ := status["history"].([]map[string]any); len(history) != 0 {
		t.Fatalf("history after forget = %v", status["history"])
	}
}

func TestModuleIndexAddressesForGitHubMirrors(t *testing.T) {
	address := "https://raw.githubusercontent.com/owner/repo/main/index.json"
	if got := moduleIndexAddressesFor(""); len(got) != len(moduleIndexAddresses) || got[0] != moduleIndexAddresses[0] {
		t.Fatalf("official mirrors = %v", got)
	}
	if got := moduleIndexAddressesFor(address); len(got) != len(moduleIndexAddresses) {
		t.Fatalf("custom mirrors = %v", got)
	}
	if got := moduleIndexAddressesFor("https://example.com/index.json"); len(got) != 1 || got[0] != "https://example.com/index.json" {
		t.Fatalf("custom address = %v", got)
	}
	if repo, ref, file, ok := moduleIndexGitHubLocation("https://cdn.jsdelivr.net/gh/owner/repo@main/index.json"); !ok || repo != "owner/repo" || ref != "main" || file != "index.json" {
		t.Fatalf("location = %q %q %q %v", repo, ref, file, ok)
	}
	if _, _, _, ok := moduleIndexGitHubLocation("https://example.com/index.json"); ok {
		t.Fatal("non GitHub address accepted")
	}
}

func TestModuleIndexPathEntries(t *testing.T) {
	valid := moduleIndexEntry{ID: "example", Name: "Example", Version: "1.0.0", API: moduleAPIVersion,
		Repo: "owner/repo", Tag: "v1.0.0", Path: "modules/example",
		SHA256: map[string]string{moduleManifest: strings.Repeat("0", 64), moduleEntry: strings.Repeat("0", 64)}}
	if !valid.usable() {
		t.Fatal("valid path entry rejected")
	}
	escape := valid
	escape.Path = "../secret"
	if escape.usable() {
		t.Fatal("path traversal accepted")
	}
	raw, err := json.Marshal(map[string]any{"format": moduleIndexFormat, "modules": []moduleIndexEntry{
		valid,
		{ID: "example", Name: "Example New", Version: "1.1.0", API: moduleAPIVersion,
			Repo: "owner/repo", Tag: "v1.1.0",
			SHA256: map[string]string{moduleManifest: strings.Repeat("1", 64), moduleEntry: strings.Repeat("1", 64)}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	entries, err := parseModuleIndex(raw)
	if err != nil || len(entries) != 1 || entries[0].Version != "1.1.0" {
		t.Fatalf("entries = %+v, %v", entries, err)
	}
}
