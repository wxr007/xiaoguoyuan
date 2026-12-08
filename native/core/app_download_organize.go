package core

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type nativeOrganizeResult struct {
	Moved    int               `json:"moved"`
	Existing int               `json:"existing"`
	Skipped  int               `json:"skipped"`
	Pruned   int               `json:"pruned"`
	Failures map[string]string `json:"failures"`
}

// organize 把已完成的成品挪到「站源/剧名/第N集.mp4」，并同步更新下载记录。
// 只处理已完成的集；正在下载、转换或成品缺失的集会被跳过。
func (manager *nativeDownloads) organize(ctx context.Context) (nativeOrganizeResult, error) {
	result := nativeOrganizeResult{Failures: map[string]string{}}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return result, errors.New("下载记录无法读取，请先恢复下载记录")
	}
	if manager.moving {
		return result, errors.New("下载目录正在迁移，请稍后再整理")
	}
	if len(manager.converting) > 0 {
		return result, errors.New("请等待正在处理的分集完成后再整理")
	}
	changed := false
	for id, record := range manager.jobs {
		if err := ctx.Err(); err != nil {
			result.Failures[id] = "已停止，尚未整理此集"
			break
		}
		if record.State != "completed" || record.Output == "" {
			result.Skipped++
			continue
		}
		folder := nativeSourceFolderName(record.Drama.Source)
		prefix := folder + "/"
		from := record.Output
		current := from
		if strings.HasPrefix(current, prefix) {
			result.Existing++
			continue
		}
		if parts := strings.Split(current, "/"); len(parts) == 3 {
			// 老路径用站源标识符做第一段，整理时换成显示名。
			current = parts[1] + "/" + parts[2]
		}
		target := prefix + current
		if !nativeDownloadOutputValid(record.nativeDownloadJob, target) {
			result.Skipped++
			continue
		}
		targetFile := manager.outputFile(target)
		if info, err := os.Stat(targetFile); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
			// 目标位置已经有一份成品，按已整理处理，原文件留在原处不动。
			result.Existing++
			continue
		} else if err != nil && !os.IsNotExist(err) {
			result.Failures[id] = "无法检查目标文件，请检查存储权限"
			continue
		}
		sourceFile := manager.outputFile(from)
		info, err := os.Stat(sourceFile)
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
			result.Skipped++
			continue
		}
		if err := os.MkdirAll(filepath.Dir(targetFile), 0700); err != nil {
			result.Failures[id] = "无法创建分类目录，请检查存储权限"
			continue
		}
		if err := os.Rename(sourceFile, targetFile); err != nil {
			// 跨挂载点或文件被占用时退回复制。
			if copyErr := nativeOrganizeCopy(sourceFile, targetFile); copyErr != nil {
				result.Failures[id] = "文件移动失败，请稍后重试"
				continue
			}
			_ = os.Remove(sourceFile)
		}
		record.Output = target
		record.Folder = prefix + id
		result.Moved++
		result.Pruned += manager.cleanOrganizedDir(sourceFile)
		changed = true
	}
	if changed {
		if err := manager.saveLocked(); err != nil {
			return result, errors.New("整理完成但下载记录未能保存，请重新整理")
		}
	}
	result.Pruned += manager.cleanOrganizedRoots()
	return result, nil
}

// cleanOrganizedRoots 清掉下载根目录下遗留的旧文件夹：
// 只含封面等附件（或已经空了）的目录会被删除，方便整理后不留空壳。
func (manager *nativeDownloads) cleanOrganizedRoots() int {
	root := manager.root
	directories := []string{}
	_ = filepath.WalkDir(root, func(current string, entry os.DirEntry, err error) error {
		if err != nil || !entry.IsDir() || current == root {
			return nil
		}
		relative, relErr := filepath.Rel(root, current)
		if relErr != nil {
			return nil
		}
		if strings.Count(relative, string(filepath.Separator)) >= 3 {
			return filepath.SkipDir
		}
		directories = append(directories, current)
		return nil
	})
	sort.Slice(directories, func(i, j int) bool {
		return len(directories[i]) > len(directories[j])
	})
	count := 0
	for _, directory := range directories {
		if manager.removeLeftoverDir(directory) {
			count++
		}
	}
	return count
}

// removeLeftoverDir 删除只含封面附件或已空的目录；还有别的文件就保留。
func (manager *nativeDownloads) removeLeftoverDir(directory string) bool {
	entries, err := os.ReadDir(directory)
	if err != nil {
		return false
	}
	if len(entries) > 0 {
		for _, entry := range entries {
			if entry.IsDir() || !nativeOrganizeSidecar[strings.ToLower(entry.Name())] {
				return false
			}
		}
		for _, entry := range entries {
			if err := os.Remove(filepath.Join(directory, entry.Name())); err != nil {
				return false
			}
		}
	}
	return os.Remove(directory) == nil
}

// nativeOrganizeSidecar 是下载文件夹里除视频以外的附属文件，
// 整理后旧目录若只剩这些，就把它们清掉再删空目录。
var nativeOrganizeSidecar = map[string]bool{
	"cover.jpg": true, "poster.jpg": true, "folder.jpg": true,
	"fanart.jpg": true, "tvshow.nfo": true,
}

// cleanOrganizedDir 清理整理后留下的空目录：目录里只剩封面等附件时一并删除；
// 还有别的文件（没整理的集、多次重试的残留）就不动。
func (manager *nativeDownloads) cleanOrganizedDir(file string) int {
	directory := filepath.Dir(file)
	if entries, err := os.ReadDir(directory); err == nil {
		sidecarsOnly := len(entries) > 0
		for _, entry := range entries {
			if entry.IsDir() || !nativeOrganizeSidecar[strings.ToLower(entry.Name())] {
				sidecarsOnly = false
				break
			}
		}
		if sidecarsOnly {
			for _, entry := range entries {
				_ = os.Remove(filepath.Join(directory, entry.Name()))
			}
		}
	}
	return manager.pruneEmptyDirs(file)
}

// pruneEmptyDirs 从被移动的文件开始向上删空目录，最多删到下载根目录为止。
func (manager *nativeDownloads) pruneEmptyDirs(file string) int {
	root := filepath.Clean(manager.root)
	count := 0
	for dir := filepath.Dir(file); ; dir = filepath.Dir(dir) {
		dir = filepath.Clean(dir)
		if dir == root || !strings.HasPrefix(dir, root+string(filepath.Separator)) {
			return count
		}
		if err := os.Remove(dir); err != nil {
			// 目录里还有别的文件（或文件被占用）就保留下来，下次整理再清。
			return count
		}
		count++
	}
}

func nativeOrganizeCopy(source, target string) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	defer output.Close()
	if _, err := io.Copy(output, input); err != nil {
		_ = os.Remove(target)
		return err
	}
	if err := output.Sync(); err != nil {
		_ = os.Remove(target)
		return err
	}
	return nil
}

func (engine *nativeEngine) organizeDownloads(ctx context.Context) (nativeOrganizeResult, error) {
	result, err := engine.downloads.organize(ctx)
	// 整理之后新任务也按站源分目录，避免又散回根目录。
	engine.settingsMu.Lock()
	settings := engine.settings
	engine.settingsMu.Unlock()
	if !settings.DownloadBySource {
		settings.DownloadBySource = true
		_, _ = engine.saveResourceSettings(settings)
	}
	return result, err
}
