package core

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type nativeStorageInfo struct {
	Directory string `json:"directory"`
	Bytes     int64  `json:"bytes"`
	Free      int64  `json:"free"`
	Files     int    `json:"files"`
	Default   bool   `json:"default"`
}

type nativeStorageMove struct {
	Leftover string `json:"leftover"`
	Reason   string `json:"leftoverReason"`
	Copied   int    `json:"copied"`
	Kept     int    `json:"kept"`
}

func (engine *nativeEngine) storage() (nativeStorageInfo, error) {
	manager := engine.downloads
	manager.mu.Lock()
	root := manager.root
	manager.mu.Unlock()
	info := nativeStorageInfo{Directory: root, Default: root == engine.defaultDownloads}
	err := filepath.WalkDir(root, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if !entry.IsDir() {
			if stat, err := entry.Info(); err == nil {
				info.Bytes += stat.Size()
				info.Files++
			}
		}
		return nil
	})
	if err != nil {
		return info, errors.New("无法读取下载目录，请检查存储设备")
	}
	if !nativePathInside(root, engine.cacheDirectory) {
		info.Bytes += engine.cacheBytes()
	}
	info.Free = nativeFreeSpace(root)
	return info, nil
}

func nativeDownloadLocation(directory, fallback string) string {
	var value struct {
		Directory string `json:"directory"`
	}
	location := filepath.Join(directory, "download-location.json")
	body, _ := os.ReadFile(location)
	if json.Unmarshal(body, &value) == nil && filepath.IsAbs(value.Directory) {
		return filepath.Clean(value.Directory)
	}
	legacy := nativeDefaultDownloads(directory)
	if fallback != legacy && nativeDownloadsInUse(legacy) {
		data, _ := json.Marshal(map[string]string{"directory": legacy})
		_ = nativeDownloadWrite(location, data)
		return legacy
	}
	return fallback
}

func nativeSaveDownloadLocation(directory, root string) error {
	location := filepath.Join(directory, "download-location.json")
	if root == nativeDefaultDownloads(directory) {
		if err := os.Remove(location); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	data, _ := json.Marshal(map[string]string{"directory": root})
	return nativeDownloadWrite(location, data)
}

func nativeDownloadsInUse(root string) bool {
	entries, err := os.ReadDir(root)
	if err != nil {
		return false
	}
	for _, entry := range entries {
		if entry.Name() != "index.json" {
			return true
		}
	}
	body, err := os.ReadFile(filepath.Join(root, "index.json"))
	if os.IsNotExist(err) {
		return false
	}
	var records []json.RawMessage
	return err != nil || json.Unmarshal(body, &records) != nil || len(records) > 0
}

func nativeDefaultDownloads(directory string) string {
	return filepath.Join(directory, "downloads")
}

func nativeEnsureNoMedia(directory string) error {
	path := filepath.Join(directory, ".nomedia")
	if _, err := os.Stat(path); err == nil {
		return nil
	} else if !os.IsNotExist(err) {
		return err
	}
	return os.WriteFile(path, nil, 0644)
}

func nativeReadDownloadIndex(root string) ([]nativeDownloadRecord, []byte, error) {
	path := filepath.Join(root, "index.json")
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return nil, nil, nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > 32<<20 {
		return nil, nil, errors.New("目标目录中的下载记录无法读取，请先备份该目录后再试")
	}
	data, err := os.ReadFile(path)
	var records []nativeDownloadRecord
	if err != nil || json.Unmarshal(data, &records) != nil || records == nil {
		return nil, nil, errors.New("目标目录中的下载记录无法解析，请先备份该目录后再试")
	}
	return records, data, nil
}

func nativeMergeDownloadRecords(existing []nativeDownloadRecord, current map[string]*nativeDownloadRecord) []nativeDownloadRecord {
	merged := make([]nativeDownloadRecord, 0, len(existing)+len(current))
	positions := make(map[string]int, len(existing)+len(current))
	for _, record := range existing {
		positions[record.ID] = len(merged)
		merged = append(merged, record)
	}
	for id, record := range current {
		position, found := positions[id]
		if !found {
			positions[id] = len(merged)
			merged = append(merged, *record)
			continue
		}
		if merged[position].File == "" && record.File != "" {
			merged[position] = *record
		}
	}
	sort.Slice(merged, func(i, j int) bool { return merged[i].Created < merged[j].Created })
	return merged
}

func nativeCopyTree(ctx context.Context, source, target string, keepExisting bool) (int, int, error) {
	copied, kept := 0, 0
	err := filepath.WalkDir(source, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if entry.Type()&os.ModeSymlink != 0 {
			return errors.New("下载目录中包含符号链接，无法迁移")
		}
		relative, err := filepath.Rel(source, path)
		if err != nil {
			return err
		}
		destination := filepath.Join(target, relative)
		if entry.IsDir() {
			return os.MkdirAll(destination, 0700)
		}
		if keepExisting {
			if relative == "index.json" {
				return nil
			}
			if _, err := os.Lstat(destination); err == nil {
				kept++
				return nil
			} else if !os.IsNotExist(err) {
				return err
			}
		}
		input, err := os.Open(path)
		if err != nil {
			return err
		}
		defer input.Close()
		output, err := os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return err
		}
		defer output.Close()
		buffer := make([]byte, 512<<10)
		for {
			if err := ctx.Err(); err != nil {
				return err
			}
			count, readErr := input.Read(buffer)
			if count > 0 {
				written, err := output.Write(buffer[:count])
				if err != nil {
					return err
				}
				if written != count {
					return io.ErrShortWrite
				}
			}
			if readErr == io.EOF {
				break
			}
			if readErr != nil {
				return readErr
			}
		}
		if err := output.Sync(); err != nil {
			return err
		}
		copied++
		return nil
	})
	return copied, kept, err
}

func (engine *nativeEngine) moveDownloads(ctx context.Context, parent string) (nativeStorageMove, error) {
	target := engine.defaultDownloads
	if parent != "" {
		if !filepath.IsAbs(parent) {
			return nativeStorageMove{}, errors.New("请选择有效的保存目录")
		}
		resolved, err := filepath.EvalSymlinks(parent)
		if err != nil {
			return nativeStorageMove{}, errors.New("无法打开所选目录")
		}
		target = filepath.Join(filepath.Clean(resolved), "xiaoguoyuan-downloads")
	}
	manager := engine.downloads
	engine.mu.Lock()
	defer engine.mu.Unlock()
	manager.mu.Lock()
	if manager.loadErr != nil {
		manager.mu.Unlock()
		return nativeStorageMove{}, errors.New("下载记录无法读取，已停止迁移并保留原索引和文件；请先恢复下载记录")
	}
	if manager.moving {
		manager.mu.Unlock()
		return nativeStorageMove{}, errors.New("下载目录正在处理，请稍后重试")
	}
	if len(manager.converting) > 0 {
		manager.mu.Unlock()
		return nativeStorageMove{}, errors.New("请等待下载的分集处理完成后再迁移")
	}
	if target == manager.root {
		manager.mu.Unlock()
		return nativeStorageMove{}, nil
	}
	if nativePathsOverlap(manager.root, target) {
		manager.mu.Unlock()
		return nativeStorageMove{}, errors.New("新目录不能与原下载目录互相包含")
	}
	existing := []nativeDownloadRecord{}
	var previous []byte
	merging := false
	if info, err := os.Stat(target); err == nil {
		if !info.IsDir() {
			manager.mu.Unlock()
			return nativeStorageMove{}, errors.New("目标位置已有同名文件，请选择其他目录")
		}
		records, data, err := nativeReadDownloadIndex(target)
		if err != nil {
			manager.mu.Unlock()
			return nativeStorageMove{}, err
		}
		existing, previous, merging = records, data, true
	} else if !os.IsNotExist(err) {
		manager.mu.Unlock()
		return nativeStorageMove{}, errors.New("无法检查目标目录：" + err.Error())
	}
	manager.moving = true
	for id, job := range manager.jobs {
		if job.State == "queued" || job.State == "downloading" {
			job.State = "paused"
		}
		if cancel := manager.active[id]; cancel != nil {
			cancel()
		}
	}
	saveErr := manager.saveLocked()
	manager.mu.Unlock()
	manager.workers.Wait()
	manager.mu.Lock()
	defer manager.mu.Unlock()
	defer func() { manager.moving = false }()
	if saveErr != nil {
		return nativeStorageMove{}, saveErr
	}
	source := manager.root
	if merging {
		if err := os.MkdirAll(target, 0700); err != nil {
			return nativeStorageMove{}, errors.New("无法创建目标目录，请检查权限或选择其他位置")
		}
	} else if err := os.Mkdir(target, 0700); err != nil {
		return nativeStorageMove{}, errors.New("无法创建目标目录，请检查权限或选择其他位置")
	}
	copied, kept, err := nativeCopyTree(ctx, source, target, merging)
	if err != nil {
		if !merging {
			_ = os.RemoveAll(target)
		}
		return nativeStorageMove{Copied: copied, Kept: kept}, errors.New("文件迁移未完成，原文件已保留，请检查空间与目录权限")
	}
	_ = nativeEnsureNoMedia(target)
	rollback := func() {
		manager.root = source
		manager.jobs = map[string]*nativeDownloadRecord{}
		_ = manager.load()
		_ = nativeSaveDownloadLocation(engine.directory, source)
		if merging {
			if previous == nil {
				_ = os.Remove(filepath.Join(target, "index.json"))
				return
			}
			_ = nativeDownloadWrite(filepath.Join(target, "index.json"), previous)
			return
		}
		_ = os.RemoveAll(target)
	}
	if merging {
		merged, marshalErr := json.Marshal(nativeMergeDownloadRecords(existing, manager.jobs))
		if marshalErr != nil {
			rollback()
			return nativeStorageMove{Copied: copied, Kept: kept}, errors.New("合并下载记录失败，原目录已保留")
		}
		if err := nativeDownloadWrite(filepath.Join(target, "index.json"), merged); err != nil {
			rollback()
			return nativeStorageMove{Copied: copied, Kept: kept}, errors.New("合并下载记录失败，原目录已保留")
		}
	}
	if err := ctx.Err(); err != nil {
		rollback()
		return nativeStorageMove{Copied: copied, Kept: kept}, err
	}
	manager.root = target
	manager.jobs = map[string]*nativeDownloadRecord{}
	if err := manager.load(); err != nil {
		rollback()
		return nativeStorageMove{Copied: copied, Kept: kept}, errors.New("合并后的下载记录无法读取，已保留原目录；请先备份目标目录")
	}
	if err := nativeSaveDownloadLocation(engine.directory, target); err != nil {
		rollback()
		return nativeStorageMove{Copied: copied, Kept: kept}, errors.New("保存下载目录失败，原文件已保留")
	}
	if err := os.RemoveAll(source); err != nil {
		return nativeStorageMove{Leftover: source, Reason: err.Error(), Copied: copied, Kept: kept}, nil
	}
	return nativeStorageMove{Copied: copied, Kept: kept}, nil
}

func nativePathInside(base, path string) bool {
	relative, err := filepath.Rel(base, path)
	return err == nil && relative != ".." && !strings.HasPrefix(relative, ".."+string(os.PathSeparator))
}

func nativePathsOverlap(first, second string) bool {
	return nativePathInside(first, second) || nativePathInside(second, first)
}

func (engine *nativeEngine) workLease(id, command string) (int, error) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.work == nil {
		engine.work = map[string]bool{}
	}
	manager := engine.downloads
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if id != "" {
		if id != "storage" && id != "merge" {
			return 0, errors.New("无效的本地任务")
		}
		if command != "start" && command != "end" {
			return 0, errors.New("无效的本地任务操作")
		}
		if command == "start" {
			if engine.work[id] || manager.moving {
				return 0, errors.New("已有本地任务正在运行，请稍后重试")
			}
			if id == "storage" && engine.work["merge"] {
				return 0, errors.New("正在合并视频，请等合并完成后再迁移下载目录")
			}
			if id == "merge" && engine.work["storage"] {
				return 0, errors.New("正在迁移下载目录，请稍后再合并")
			}
			engine.work[id] = true
		} else {
			delete(engine.work, id)
		}
	}
	return len(engine.work) + len(manager.converting), nil
}
