package core

import "testing"

func TestNasSafeRelativeKeepsDotsInTitle(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
		ok   bool
	}{
		{name: "三点省略号", in: "双马尾甜美嫩妹性感幽灵娘cos 白色丝袜破洞诱惑...", want: "双马尾甜美嫩妹性感幽灵娘cos 白色丝袜破洞诱惑...", ok: true},
		{name: "中文省略号", in: "剧名…", want: "剧名…", ok: true},
		{name: "两连点", in: "S01E01..mp4", want: "S01E01..mp4", ok: true},
		{name: "两侧斜杠", in: "  /剧名/ ", want: "剧名", ok: true},
		{name: "子目录", in: "剧名/Season 01", want: "剧名/Season 01", ok: true},
		{name: "空串", in: "   ", ok: false},
		{name: "纯点点", in: "..", ok: false},
		{name: "中间穿越", in: "剧名/../秘密", ok: false},
		{name: "当前目录", in: "剧名/./第1集", ok: false},
		{name: "反斜杠", in: "剧名\\第1集", ok: false},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			got, ok := nasSafeRelative(test.in)
			if ok != test.ok {
				t.Fatalf("nasSafeRelative(%q) ok = %v, want %v", test.in, ok, test.ok)
			}
			if ok && got != test.want {
				t.Fatalf("nasSafeRelative(%q) = %q, want %q", test.in, got, test.want)
			}
		})
	}
}
