package core

import "strings"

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

func normalizeModuleCategory(value string) string {
	value = strings.ToLower(strings.TrimSpace(value))
	if moduleCategories[value] {
		return value
	}
	return ""
}
