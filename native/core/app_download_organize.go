package core

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
)

type nativeOrganizeResult struct {
	Moved    int               `json:"moved"`
	Existing int               `json:"existing"`
	Skipped  int               `json:"skipped"`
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
		changed = true
	}
	if changed {
		if err := manager.saveLocked(); err != nil {
			return result, errors.New("整理完成但下载记录未能保存，请重新整理")
		}
	}
	return result, nil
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
