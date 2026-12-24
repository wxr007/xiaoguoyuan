package core

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
)

const (
	moduleCatalogFile       = "module-catalog.json"
	modulePackageCatalogExt = ".catalog.json"
)

var moduleCategories = map[string]bool{
	"drama":   true,
	"video":   true,
	"anime":   true,
	"comic":   true,
	"gallery": true,
	"novel":   true,
	"live":    true,
	"audio":   true,
	"service": true,
	"other":   true,
}

type moduleCatalog struct {
	Category string `json:"category"`
}

func normalizeModuleCategory(value string) string {
	value = strings.ToLower(strings.TrimSpace(value))
	if moduleCategories[value] {
		return value
	}
	return ""
}

func parseModuleCatalog(raw []byte) moduleCatalog {
	var catalog moduleCatalog
	if err := json.Unmarshal(raw, &catalog); err != nil {
		return moduleCatalog{}
	}
	catalog.Category = normalizeModuleCategory(catalog.Category)
	return catalog
}

func moduleCatalogForManifestBytes(raw []byte) moduleCatalog {
	var manifest ModuleManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return moduleCatalog{}
	}
	return moduleCatalog{Category: normalizeModuleCategory(manifest.Category)}
}

func resolveModuleCategory(manifestCategory string, catalog moduleCatalog) string {
	if category := normalizeModuleCategory(catalog.Category); category != "" {
		return category
	}
	return normalizeModuleCategory(manifestCategory)
}

func readModuleCatalog(directory string) moduleCatalog {
	raw, err := os.ReadFile(filepath.Join(directory, moduleCatalogFile))
	if err != nil {
		return moduleCatalog{}
	}
	return parseModuleCatalog(raw)
}

func writeModuleCatalog(directory string, catalog moduleCatalog) error {
	catalog.Category = normalizeModuleCategory(catalog.Category)
	raw, err := json.Marshal(catalog)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(directory, moduleCatalogFile), raw, 0o600)
}

func modulePackageCatalogPath(cacheDirectory, token string) string {
	return filepath.Join(cacheDirectory, modulePackageFolder, token+modulePackageCatalogExt)
}

func readModulePackageCatalog(cacheDirectory, token string) moduleCatalog {
	raw, err := os.ReadFile(modulePackageCatalogPath(cacheDirectory, token))
	if err != nil {
		return moduleCatalog{}
	}
	return parseModuleCatalog(raw)
}

func writeModulePackageCatalog(cacheDirectory, token string, catalog moduleCatalog) error {
	catalog.Category = normalizeModuleCategory(catalog.Category)
	raw, err := json.Marshal(catalog)
	if err != nil {
		return err
	}
	return os.WriteFile(modulePackageCatalogPath(cacheDirectory, token), raw, 0o600)
}
