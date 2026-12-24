package core

import (
	"strings"
	"testing"
)

func TestNormalizeModuleCategory(t *testing.T) {
	for _, value := range []string{"drama", "video", "anime", "comic", "gallery", "novel", "live", "audio", "service", "other"} {
		if got := normalizeModuleCategory(value); got != value {
			t.Errorf("normalizeModuleCategory(%q) = %q", value, got)
		}
		if got := normalizeModuleCategory(" " + strings.ToUpper(value) + " "); got != value {
			t.Errorf("normalizeModuleCategory(%q) = %q", value, got)
		}
	}
	for _, value := range []string{"", "unknown", "影视", "../drama"} {
		if got := normalizeModuleCategory(value); got != "" {
			t.Errorf("normalizeModuleCategory(%q) = %q, want empty", value, got)
		}
	}
}

func TestModuleCatalogCategoryResolution(t *testing.T) {
	directory := t.TempDir()
	if got := resolveModuleCategory("", readModuleCatalog(directory)); got != "" {
		t.Fatalf("missing catalog = %q", got)
	}
	if err := writeModuleCatalog(directory, moduleCatalog{Category: " Comic "}); err != nil {
		t.Fatal(err)
	}
	if got := resolveModuleCategory("", readModuleCatalog(directory)); got != "comic" {
		t.Fatalf("catalog category = %q", got)
	}
	if got := resolveModuleCategory("drama", moduleCatalog{Category: "comic"}); got != "comic" {
		t.Fatalf("catalog precedence = %q", got)
	}
	if got := resolveModuleCategory("drama", moduleCatalog{}); got != "drama" {
		t.Fatalf("manifest fallback = %q", got)
	}
	if got := resolveModuleCategory("drama", moduleCatalog{Category: "invalid"}); got != "drama" {
		t.Fatalf("invalid catalog fallback = %q", got)
	}
}

