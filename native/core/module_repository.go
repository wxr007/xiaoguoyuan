package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	moduleRepositoryFile    = "module-repository.json"
	moduleRepositoryHistory = 10
)

var moduleIndexProxyPrefixes = []string{
	"https://gh-proxy.org/",
	"https://gh-proxy.com/",
	"https://edgeone.gh-proxy.org/",
	"https://ghfast.top/",
}

type moduleRepositoryRecord struct {
	URL       string `json:"url"`
	UpdatedAt string `json:"updatedAt"`
	Count     int    `json:"count"`
}

type moduleRepositoryConfig struct {
	URL     string                  `json:"url"`
	History []moduleRepositoryRecord `json:"history"`
}

func (engine *nativeEngine) moduleRepositoryPath() string {
	return filepath.Join(engine.directory, moduleRepositoryFile)
}

func (engine *nativeEngine) loadModuleRepositoryLocked() moduleRepositoryConfig {
	if engine.repositoryLoaded {
		return engine.repository
	}
	engine.repositoryLoaded = true
	engine.repository = moduleRepositoryConfig{}
	data, err := os.ReadFile(engine.moduleRepositoryPath())
	if err == nil && json.Unmarshal(data, &engine.repository) == nil {
		if address, _, err := normalizeModuleRepositoryAddress(engine.repository.URL); err == nil {
			engine.repository.URL = address
		} else {
			engine.repository.URL = ""
		}
		history := make([]moduleRepositoryRecord, 0, len(engine.repository.History))
		seen := map[string]bool{}
		for _, record := range engine.repository.History {
			address, official, err := normalizeModuleRepositoryAddress(record.URL)
			if err != nil || (!official && address == "") || seen[address] {
				continue
			}
			seen[address] = true
			record.URL = address
			history = append(history, record)
		}
		engine.repository.History = history
	} else {
		engine.repository = moduleRepositoryConfig{}
	}
	return engine.repository
}

func (engine *nativeEngine) saveModuleRepositoryLocked() error {
	data, err := json.Marshal(engine.repository)
	if err != nil {
		return err
	}
	return writeNativeCacheFile(engine.moduleRepositoryPath(), data)
}

func (engine *nativeEngine) currentModuleIndexAddresses() []string {
	engine.repositoryMu.Lock()
	address := engine.loadModuleRepositoryLocked().URL
	engine.repositoryMu.Unlock()
	return moduleIndexAddressesFor(address)
}

func (engine *nativeEngine) currentModuleRepositoryAddress() string {
	engine.repositoryMu.Lock()
	address := engine.loadModuleRepositoryLocked().URL
	engine.repositoryMu.Unlock()
	return address
}

func (engine *nativeEngine) touchModuleRepository(address string, count int) {
	engine.repositoryMu.Lock()
	config := engine.loadModuleRepositoryLocked()
	if config.URL != address {
		engine.repositoryMu.Unlock()
		return
	}
	touchModuleRepositoryHistory(&config, address, count)
	engine.repository = config
	_ = engine.saveModuleRepositoryLocked()
	engine.repositoryMu.Unlock()
}

func touchModuleRepositoryHistory(config *moduleRepositoryConfig, address string, count int) {
	record := moduleRepositoryRecord{URL: address, UpdatedAt: time.Now().Format(time.RFC3339), Count: count}
	history := make([]moduleRepositoryRecord, 0, len(config.History)+1)
	history = append(history, record)
	for _, existing := range config.History {
		if existing.URL != address && len(history) < moduleRepositoryHistory {
			history = append(history, existing)
		}
	}
	config.History = history
}

func (engine *nativeEngine) moduleRepositoryStatus() map[string]any {
	engine.repositoryMu.Lock()
	config := engine.loadModuleRepositoryLocked()
	history := make([]map[string]any, 0, len(config.History))
	updatedAt, count := "", 0
	for _, record := range config.History {
		history = append(history, map[string]any{"url": record.URL, "updatedAt": record.UpdatedAt, "count": record.Count})
		if record.URL == config.URL {
			updatedAt, count = record.UpdatedAt, record.Count
		}
	}
	engine.repositoryMu.Unlock()
	return map[string]any{
		"url":       config.URL,
		"official":  config.URL == "",
		"updatedAt": updatedAt,
		"count":     count,
		"history":   history,
	}
}

func (engine *nativeEngine) switchModuleRepository(ctx context.Context, raw string) (map[string]any, error) {
	address, official, err := normalizeModuleRepositoryAddress(raw)
	if err != nil {
		return nil, err
	}
	count := 0
	if !official {
		entries, _, err := engine.fetchModuleIndex(ctx, moduleIndexAddressesFor(address))
		if err != nil {
			return nil, fmt.Errorf("切换仓库失败：%w", err)
		}
		count = len(entries)
	}
	engine.repositoryMu.Lock()
	config := engine.loadModuleRepositoryLocked()
	config.URL = address
	if !official {
		touchModuleRepositoryHistory(&config, address, count)
	}
	engine.repository = config
	saveErr := engine.saveModuleRepositoryLocked()
	engine.repositoryMu.Unlock()
	if saveErr != nil {
		return nil, saveErr
	}
	return engine.moduleRepositoryStatus(), nil
}

func (engine *nativeEngine) forgetModuleRepository(address string) (map[string]any, error) {
	address, official, err := normalizeModuleRepositoryAddress(address)
	if err != nil {
		return nil, err
	}
	if official {
		address = ""
	}
	engine.repositoryMu.Lock()
	config := engine.loadModuleRepositoryLocked()
	history := make([]moduleRepositoryRecord, 0, len(config.History))
	for _, record := range config.History {
		if record.URL != address {
			history = append(history, record)
		}
	}
	config.History = history
	if config.URL == address {
		config.URL = ""
	}
	engine.repository = config
	saveErr := engine.saveModuleRepositoryLocked()
	engine.repositoryMu.Unlock()
	if saveErr != nil {
		return nil, saveErr
	}
	return engine.moduleRepositoryStatus(), nil
}

func normalizeModuleRepositoryAddress(raw string) (string, bool, error) {
	value := strings.TrimSpace(raw)
	if value == "" {
		return "", true, nil
	}
	for _, address := range moduleIndexAddresses {
		if value == address {
			return "", true, nil
		}
	}
	parsed, err := url.Parse(value)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
		return "", false, errors.New("仓库地址无效，请填写 https:// 开头的索引地址")
	}
	return parsed.String(), false, nil
}

func moduleIndexAddressesFor(address string) []string {
	address = strings.TrimSpace(address)
	if address == "" {
		return moduleIndexAddresses
	}
	repo, ref, file, ok := moduleIndexGitHubLocation(address)
	if !ok {
		return []string{address}
	}
	return []string{
		fmt.Sprintf("https://raw.githubusercontent.com/%s/%s/%s", repo, ref, file),
		fmt.Sprintf("https://cdn.jsdelivr.net/gh/%s@%s/%s", repo, ref, file),
		fmt.Sprintf("https://fastly.jsdelivr.net/gh/%s@%s/%s", repo, ref, file),
		fmt.Sprintf("https://testingcf.jsdelivr.net/gh/%s@%s/%s", repo, ref, file),
		fmt.Sprintf("https://gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s", repo, ref, file),
		fmt.Sprintf("https://gh-proxy.com/https://raw.githubusercontent.com/%s/%s/%s", repo, ref, file),
		fmt.Sprintf("https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/%s/%s/%s", repo, ref, file),
		fmt.Sprintf("https://ghfast.top/https://raw.githubusercontent.com/%s/%s/%s", repo, ref, file),
	}
}

func moduleIndexGitHubLocation(address string) (string, string, string, bool) {
	value := strings.TrimSpace(address)
	for _, prefix := range moduleIndexProxyPrefixes {
		if strings.HasPrefix(value, prefix) {
			value = strings.TrimPrefix(value, prefix)
			break
		}
	}
	parsed, err := url.Parse(value)
	if err != nil {
		return "", "", "", false
	}
	segments := strings.Split(strings.Trim(parsed.Path, "/"), "/")
	repo, ref, file := "", "", ""
	switch strings.ToLower(parsed.Host) {
	case "raw.githubusercontent.com":
		if len(segments) < 4 {
			return "", "", "", false
		}
		repo, ref, file = segments[0]+"/"+segments[1], segments[2], strings.Join(segments[3:], "/")
	case "cdn.jsdelivr.net", "fastly.jsdelivr.net", "testingcf.jsdelivr.net":
		if len(segments) < 4 || segments[0] != "gh" {
			return "", "", "", false
		}
		name, tag, ok := strings.Cut(segments[2], "@")
		if !ok {
			return "", "", "", false
		}
		repo, ref, file = segments[1]+"/"+name, tag, strings.Join(segments[3:], "/")
	case "github.com":
		if len(segments) < 5 || (segments[2] != "raw" && segments[2] != "blob") {
			return "", "", "", false
		}
		repo, ref, file = segments[0]+"/"+segments[1], segments[3], strings.Join(segments[4:], "/")
	default:
		return "", "", "", false
	}
	if !moduleIndexRepo.MatchString(repo) || ref == "" || strings.Contains(ref, "/") || file == "" || !validModuleIndexPath(file) {
		return "", "", "", false
	}
	return repo, ref, file, true
}
