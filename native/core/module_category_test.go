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
