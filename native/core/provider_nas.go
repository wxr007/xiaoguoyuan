package core

import (
	"context"
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type nasSettings struct {
	BaseURL  string
	Root     string
	User     string
	Password string
}

var (
	nasSettingsMu     sync.RWMutex
	nasSettingsActive nasSettings
	nasHTTPClient     = &http.Client{Timeout: 25 * time.Second}
)

func setNasSettings(settings nasSettings) {
	nasSettingsMu.Lock()
	nasSettingsActive = settings
	nasSettingsMu.Unlock()
}

func currentNasSettings() (nasSettings, error) {
	nasSettingsMu.RLock()
	settings := nasSettingsActive
	nasSettingsMu.RUnlock()
	settings.BaseURL = strings.TrimRight(strings.TrimSpace(settings.BaseURL), "/")
	settings.Root = strings.Trim(strings.TrimSpace(settings.Root), "/")
	if settings.BaseURL == "" {
		return nasSettings{}, errors.New("请先在设置中配置 NAS 地址")
	}
	return settings, nil
}

var nasDescriptor = SourceDescriptor{
	ID: "nas", Name: "NAS", Description: "本地 NAS 媒体库", Category: "service",
	Group: "local", GroupName: "本地", EntryName: "NAS",
	AllowEmptyCatalog:  true,
	ValidCategory:      func(category string) bool { return category == "" || category == "all" || strings.HasPrefix(category, nasCategoryPrefix) },
}

const nasCategoryPrefix = "dir:"

func init() {
	Register(nasDescriptor, func(host Host) Provider { return &nasProvider{host: host} })
}

type nasProvider struct {
	host Host
}

func (p *nasProvider) Descriptor() SourceDescriptor { return nasDescriptor }

func nasCategoryID(name string) string { return nasCategoryPrefix + name }

func nasCategoryName(category string) (string, bool) {
	if !strings.HasPrefix(category, nasCategoryPrefix) {
		return "", false
	}
	name := strings.Trim(strings.TrimSpace(strings.TrimPrefix(category, nasCategoryPrefix)), "/")
	if name == "" || strings.Contains(name, "/") || nasIgnoredDir(name) {
		return "", false
	}
	return name, true
}

// nasIgnoredDir 判断一级目录是否应忽略（隐藏目录、群晖 @eaDir / #recycle 等）。
func nasIgnoredDir(name string) bool {
	name = strings.TrimSpace(name)
	if name == "" || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "@") ||
		strings.HasPrefix(name, "#") || strings.HasPrefix(name, "$") {
		return true
	}
	switch strings.ToLower(name) {
	case "system volume information", "lost+found":
		return true
	}
	return false
}

type nasShow struct {
	name string
	dir  string // 相对根目录的剧集目录，如 "剧名" 或 "红果/剧名"
}

type nasGroup struct {
	name  string
	shows []nasShow
}

type nasScanResult struct {
	shows  []nasShow
	groups []nasGroup
}

func nasSeasonFolderName(name string) bool {
	value := strings.ToLower(strings.TrimSpace(name))
	if !strings.HasPrefix(value, "season") {
		return false
	}
	rest := strings.TrimSpace(strings.TrimPrefix(value, "season"))
	if rest == "" {
		return false
	}
	for _, r := range rest {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

// nasLooksLikeShow 判断一个目录里的内容是不是"剧"：含 Season NN 子目录、
// 视频文件或 tvshow.nfo。都不是的话，带子目录的目录算一级分类。
func nasLooksLikeShow(entries []nasEntry) bool {
	for _, entry := range entries {
		if entry.directory {
			if nasSeasonFolderName(entry.name) {
				return true
			}
			continue
		}
		if strings.EqualFold(entry.name, "tvshow.nfo") {
			return true
		}
		switch strings.ToLower(path.Ext(entry.name)) {
		case ".mp4", ".mkv", ".m4v", ".ts", ".webm", ".mov":
			return true
		}
	}
	return false
}

func nasShowDrama(settings nasSettings, show nasShow) Drama {
	name := show.name
	if name == "" {
		name = path.Base(show.dir)
	}
	return Drama{
		ID: ProviderDramaID("nas", show.dir), Source: "nas", SourceID: show.dir,
		Title: name, Name: name, Category: "all",
		Cover: nasFileURL(settings, path.Join(show.dir, "poster.jpg")),
	}
}

// nasScan 扫描根目录：一级目录要么是剧（nasLooksLikeShow），要么是一级分类，
// 分类目录下的每个子目录各算一部剧（只支持下探一层）。
func nasScan(ctx context.Context, settings nasSettings) (nasScanResult, error) {
	entries, err := nasList(ctx, settings, "")
	if err != nil {
		return nasScanResult{}, err
	}
	type topDir struct {
		entry    nasEntry
		children []nasEntry
		ok       bool
		show     bool
	}
	tops := make([]topDir, 0, len(entries))
	for _, entry := range entries {
		if !entry.directory || nasIgnoredDir(entry.name) {
			continue
		}
		tops = append(tops, topDir{entry: entry})
	}
	sem := make(chan struct{}, 6)
	var wg sync.WaitGroup
	for index := range tops {
		index := index
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			children, listErr := nasList(ctx, settings, tops[index].entry.name)
			if listErr != nil {
				return
			}
			tops[index].children = children
			tops[index].show = nasLooksLikeShow(children)
			tops[index].ok = true
		}()
	}
	wg.Wait()
	if err := ctx.Err(); err != nil {
		return nasScanResult{}, err
	}
	var result nasScanResult
	for _, item := range tops {
		if !item.ok {
			continue
		}
		if item.show {
			result.shows = append(result.shows, nasShow{name: item.entry.name, dir: item.entry.name})
			continue
		}
		group := nasGroup{name: item.entry.name}
		for _, child := range item.children {
			if !child.directory || nasIgnoredDir(child.name) {
				continue
			}
			group.shows = append(group.shows, nasShow{
				name: child.name,
				dir:  path.Join(item.entry.name, child.name),
			})
		}
		if len(group.shows) > 0 {
			result.groups = append(result.groups, group)
		}
	}
	return result, nil
}

func (p *nasProvider) Categories(ctx context.Context, force bool) ([]Category, error) {
	settings, err := currentNasSettings()
	if err != nil {
		return nil, err
	}
	scan, err := nasScan(ctx, settings)
	if err != nil {
		return nil, err
	}
	categories := make([]Category, 0, len(scan.groups))
	for _, group := range scan.groups {
		categories = append(categories, Category{ID: nasCategoryID(group.name), Name: group.name})
	}
	return categories, nil
}

func (p *nasProvider) CatalogPage(ctx context.Context, page int, category string) ([]Drama, bool, error) {
	if page > 1 {
		return nil, false, nil
	}
	settings, err := currentNasSettings()
	if err != nil {
		return nil, false, err
	}
	items := make([]Drama, 0)
	if category == "" || category == "all" {
		scan, scanErr := nasScan(ctx, settings)
		if scanErr != nil {
			return nil, false, scanErr
		}
		for _, show := range scan.shows {
			items = append(items, nasShowDrama(settings, show))
		}
		for _, group := range scan.groups {
			for _, show := range group.shows {
				items = append(items, nasShowDrama(settings, show))
			}
		}
		return items, false, nil
	}
	name, ok := nasCategoryName(category)
	if !ok {
		return nil, false, errors.New("未知分类")
	}
	entries, err := nasList(ctx, settings, name)
	if err != nil {
		return nil, false, err
	}
	if nasLooksLikeShow(entries) {
		items = append(items, nasShowDrama(settings, nasShow{name: name, dir: name}))
		return items, false, nil
	}
	for _, entry := range entries {
		if !entry.directory || nasIgnoredDir(entry.name) {
			continue
		}
		items = append(items, nasShowDrama(settings, nasShow{
			name: entry.name,
			dir:  path.Join(name, entry.name),
		}))
	}
	return items, false, nil
}

func (p *nasProvider) Detail(ctx context.Context, sourceID string) (Drama, []Chapter, error) {
	settings, err := currentNasSettings()
	if err != nil {
		return Drama{}, nil, err
	}
	sourceID, ok := nasSafeRelative(sourceID)
	if !ok {
		return Drama{}, nil, errors.New("NAS 剧集信息无效")
	}
	season := path.Join(sourceID, "Season 01")
	entries, err := nasList(ctx, settings, season)
	if err != nil {
		season = sourceID
		entries, err = nasList(ctx, settings, sourceID)
	}
	if err != nil {
		return Drama{}, nil, err
	}
	if season != sourceID && len(nasVideos(entries)) == 0 {
		// Season 01 目录存在但没有视频时，退回剧集根目录再找一遍。
		if fallback, fallbackErr := nasList(ctx, settings, sourceID); fallbackErr == nil {
			season = sourceID
			entries = fallback
		}
	}
	videos := nasVideos(entries)
	chapters := make([]Chapter, 0, len(videos))
	for _, entry := range videos {
		chapters = append(chapters, Chapter{
			ID:        ProviderChapterID("nas", sourceID, entry.name),
			Source:    "nas",
			Title:     strings.TrimSuffix(entry.name, path.Ext(entry.name)),
			VideoURL:  nasFileURL(settings, path.Join(season, entry.name)),
			MediaType: "video/mp4",
			MediaSize: entry.size,
		})
	}
	if len(chapters) == 0 {
		return Drama{}, nil, errors.New("该剧暂时没有可播放的分集")
	}
	nfo := nasFetchNfo(ctx, settings, sourceID)
	title := path.Base(sourceID)
	if value := strings.TrimSpace(nfo.Title); value != "" {
		title = value
	}
	category := "all"
	if value := strings.TrimSpace(nfo.Genre); value != "" {
		category = value
	}
	drama := Drama{
		ID: ProviderDramaID("nas", sourceID), Source: "nas", SourceID: sourceID,
		SourceName: strings.TrimSpace(nfo.Source),
		Title:      title, Name: title, Category: category,
		Desc:         strings.TrimSpace(nfo.Plot),
		Score:        strings.TrimSpace(nfo.Rating),
		Cover:        nasFileURL(settings, path.Join(sourceID, "poster.jpg")),
		TotalEpisode: strconv.Itoa(len(chapters)),
	}
	tags := append([]string{}, nfo.Tags...)
	size := strings.TrimSpace(nfo.Size)
	badge := "共 " + strconv.Itoa(len(chapters)) + " 集"
	if size != "" {
		badge += " · " + size
	}
	drama.Tags = tags
	drama.Badge = badge
	return drama, chapters, nil
}

func (p *nasProvider) ResolveMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	settings, err := currentNasSettings()
	if err != nil {
		return ProviderMedia{}, err
	}
	address := strings.TrimSpace(task.Chapter.VideoURL)
	if address == "" {
		return ProviderMedia{}, errors.New("NAS 文件地址缺失")
	}
	return ProviderMedia{
		URL:     address,
		Headers: map[string]string{"Authorization": nasAuthorization(settings)},
	}, nil
}

// nasSafeRelative 校验并清理 NAS 相对路径。只拦截真正的目录穿越
// （"." / ".." 段、反斜杠、控制字符），标题里合法的连续点号（如 "..."）必须保留。
func nasSafeRelative(value string) (string, bool) {
	value = strings.Trim(strings.TrimSpace(value), "/")
	if value == "" {
		return "", false
	}
	for _, segment := range strings.Split(value, "/") {
		if segment == "" || segment == "." || segment == ".." {
			return "", false
		}
		if strings.ContainsAny(segment, "\\\x00") {
			return "", false
		}
	}
	return value, true
}

func nasAuthorization(settings nasSettings) string {
	return "Basic " + base64.StdEncoding.EncodeToString(
		[]byte(settings.User+":"+settings.Password),
	)
}

func nasFileURL(settings nasSettings, relative string) string {
	target := strings.TrimRight(settings.BaseURL, "/")
	if settings.Root != "" {
		target += "/" + strings.Trim(settings.Root, "/")
	}
	for _, segment := range strings.Split(relative, "/") {
		if segment == "" {
			continue
		}
		target += "/" + url.PathEscape(segment)
	}
	return target
}

type nasEntry struct {
	name      string
	path      string
	directory bool
	size      int64
}

type nasMultiStatus struct {
	Responses []nasStatusResponse `xml:"response"`
}

type nasStatusResponse struct {
	Href      string `xml:"href"`
	PropStats []struct {
		Prop struct {
			ResourceType struct {
				Collection []struct{} `xml:"collection"`
			} `xml:"resourcetype"`
			ContentLength string `xml:"getcontentlength"`
		} `xml:"prop"`
	} `xml:"propstat"`
}

func nasList(ctx context.Context, settings nasSettings, relative string) ([]nasEntry, error) {
	request, err := http.NewRequestWithContext(
		ctx, "PROPFIND", nasFileURL(settings, relative), nil,
	)
	if err != nil {
		return nil, errors.New("NAS 目录地址无效")
	}
	request.SetBasicAuth(settings.User, settings.Password)
	request.Header.Set("Depth", "1")
	request.Header.Set("Content-Type", "application/xml")
	response, err := nasHTTPClient.Do(request)
	if err != nil {
		return nil, errors.New("无法连接 NAS，请检查地址和网络")
	}
	defer response.Body.Close()
	switch response.StatusCode {
	case http.StatusMultiStatus, http.StatusOK:
	case http.StatusUnauthorized:
		return nil, errors.New("NAS 用户名或密码不正确")
	case http.StatusNotFound:
		return nil, errors.New("NAS 目录不存在")
	case http.StatusForbidden:
		return nil, errors.New("没有访问该目录的权限")
	default:
		return nil, fmt.Errorf("NAS 返回 HTTP %d", response.StatusCode)
	}
	var status nasMultiStatus
	if err := xml.NewDecoder(response.Body).Decode(&status); err != nil {
		return nil, errors.New("无法解析 NAS 目录")
	}
	base := strings.Trim(relative, "/")
	entries := make([]nasEntry, 0, len(status.Responses))
	seen := map[string]bool{}
	for _, row := range status.Responses {
		value := nasRelativeHref(row.Href, settings.Root)
		if value == "" || value == base || seen[value] {
			continue
		}
		name := value[strings.LastIndex(value, "/")+1:]
		if name == "" || strings.HasPrefix(name, ".") {
			continue
		}
		seen[value] = true
		directory := false
		size := int64(0)
		for _, propstat := range row.PropStats {
			if len(propstat.Prop.ResourceType.Collection) > 0 {
				directory = true
			}
			if propstat.Prop.ContentLength != "" {
				if parsed, err := strconv.ParseInt(propstat.Prop.ContentLength, 10, 64); err == nil {
					size = parsed
				}
			}
		}
		entries = append(entries, nasEntry{name: name, path: value, directory: directory, size: size})
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].directory != entries[j].directory {
			return entries[i].directory
		}
		return strings.ToLower(entries[i].name) < strings.ToLower(entries[j].name)
	})
	return entries, nil
}

func nasRelativeHref(href, root string) string {
	parsed, err := url.Parse(strings.TrimSpace(href))
	if err != nil {
		return ""
	}
	value := parsed.Path
	if decoded, err := url.PathUnescape(value); err == nil {
		value = decoded
	}
	value = strings.Trim(value, "/")
	root = strings.Trim(root, "/")
	if root != "" && strings.HasPrefix(value, root) {
		value = strings.Trim(strings.TrimPrefix(value, root), "/")
	}
	return value
}

type nasShowNfo struct {
	Title        string   `xml:"title"`
	Plot         string   `xml:"plot"`
	Genre        string   `xml:"genre"`
	Rating       string   `xml:"rating"`
	Tags         []string `xml:"tag"`
	EpisodeCount string   `xml:"episodecount"`
	Size         string   `xml:"size"`
	Source       string   `xml:"source"`
}

func nasFetchNfo(ctx context.Context, settings nasSettings, sourceID string) nasShowNfo {
	request, err := http.NewRequestWithContext(
		ctx, "GET", nasFileURL(settings, path.Join(sourceID, "tvshow.nfo")), nil,
	)
	if err != nil {
		return nasShowNfo{}
	}
	request.SetBasicAuth(settings.User, settings.Password)
	response, err := nasHTTPClient.Do(request)
	if err != nil {
		return nasShowNfo{}
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nasShowNfo{}
	}
	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return nasShowNfo{}
	}
	var nfo nasShowNfo
	if err := xml.Unmarshal(body, &nfo); err != nil {
		return nasShowNfo{}
	}
	return nfo
}

func nasVideos(entries []nasEntry) []nasEntry {
	videos := make([]nasEntry, 0, len(entries))
	for _, entry := range entries {
		if entry.directory {
			continue
		}
		switch strings.ToLower(path.Ext(entry.name)) {
		case ".mp4", ".mkv", ".m4v", ".ts", ".webm", ".mov":
			videos = append(videos, entry)
		}
	}
	return videos
}
