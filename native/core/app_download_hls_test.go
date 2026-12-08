package core

import "testing"

func TestDownloadAssetFileNameUsesIndex(t *testing.T) {
	cases := map[int]string{1: "00001.ts", 42: "00042.m4s", 19999: "19999.key"}
	for index, want := range cases {
		extension := want[len(want)-4:]
		if got := nativeDownloadAssetFileName(index, extension); got != want {
			t.Fatalf("序号 %d 的文件名为 %q，期望 %q", index, got, want)
		}
	}
}

func TestDownloadPlaylistIdentityIgnoresAssetNames(t *testing.T) {
	body := func(segment string) []byte {
		return []byte("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"00001.key\"\n" +
			"#EXTINF:4.000,\n" + segment + "\n#EXT-X-DISCONTINUITY\n#EXTINF:4.000,\n" + segment + "\n")
	}
	first := nativeDownloadPlaylistIdentity(map[string][]byte{"index.m3u8": body("00002.ts")})
	second := nativeDownloadPlaylistIdentity(map[string][]byte{"index.m3u8": body("00007.ts")})
	if first != second {
		t.Fatal("分片文件名变化不应改变内容指纹")
	}
	resliced := nativeDownloadPlaylistIdentity(map[string][]byte{"index.m3u8": []byte(
		"#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"00001.key\"\n" +
			"#EXTINF:6.000,\n00002.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2.000,\n00002.ts\n")})
	if first == resliced {
		t.Fatal("分片时长变化应改变内容指纹")
	}
}

func TestDownloadPlaylistIdentityIsOrderStable(t *testing.T) {
	index := []byte("#EXTM3U\n#EXTINF:4.000,\n00001.ts\n")
	variant := []byte("#EXTM3U\n#EXTINF:4.000,\n00002.ts\n")
	left := nativeDownloadPlaylistIdentity(map[string][]byte{"index.m3u8": index, "part-01.m3u8": variant})
	right := nativeDownloadPlaylistIdentity(map[string][]byte{"part-01.m3u8": variant, "index.m3u8": index})
	if left != right {
		t.Fatal("播放列表的遍历顺序不应影响内容指纹")
	}
}
