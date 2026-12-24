#!/usr/bin/env python3
"""检查 NAS 的 WebDAV 服务是否支持「目录 MOVE」（整部剧文件夹移动/重命名）。

用法（在能访问 NAS 的电脑上跑，需要 Python 3.8+）：

    python scripts/check_nas_move.py --url http://192.168.0.12:5005 --root /XiaoGuoYuan --user 你的用户名

密码可以不给，脚本会提示输入（不回显、不进命令历史）；也可以用环境变量 NAS_PASSWORD。

Windows 的 Git Bash 会把 `/XiaoGuoYuan` 这类参数改写成磁盘路径，
如果在 Git Bash 里跑，请写成 `--root XiaoGuoYuan`（不带开头的斜杠）或加 `MSYS_NO_PATHCONV=1`。

脚本只在远端目录下新建一个临时文件夹 `__xgy_move_test_<时间戳>`：
建子目录、放一个文本文件、尝试同目录 MOVE、跨目录 MOVE、文件 MOVE，最后删除整个临时目录。
不会动任何已有文件。
"""

import argparse
import getpass
import http.client
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

TEST_CONTENT = b"xiaoguoyuan move test\n"


class NasConnectionError(Exception):
    pass


class Tester:
    def __init__(self, url: str, root: str, user: str, password: str, timeout: float = 20.0):
        parsed = urllib.parse.urlsplit(url.strip())
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            raise SystemExit("--url 需要是 http://主机:端口 这样的完整地址")
        self.scheme = parsed.scheme
        self.netloc = parsed.netloc
        self.timeout = timeout
        path = parsed.path.rstrip("/")
        if root.strip():
            path = path + "/" + root.strip().strip("/")
        # 统一按段重新编码，兼容已编码或未编码的中文路径。
        self.base_path = "/" + "/".join(
            urllib.parse.quote(urllib.parse.unquote(seg), safe="")
            for seg in path.split("/")
            if seg
        )
        self.authorization = "Basic " + __import__("base64").b64encode(
            f"{user}:{password}".encode("utf-8")
        ).decode("ascii")

    def url_for(self, relative: str, include_host: bool = True) -> str:
        segments = [urllib.parse.quote(s, safe="") for s in relative.split("/") if s]
        path = self.base_path
        if segments:
            path = path.rstrip("/") + "/" + "/".join(segments)
        if not include_host:
            return path
        return urllib.parse.urlunsplit((self.scheme, self.netloc, path, "", ""))

    def request(self, method: str, relative: str, headers=None, body=None):
        request_headers = {"Authorization": self.authorization}
        if headers:
            request_headers.update(headers)
        request = urllib.request.Request(
            self.url_for(relative), data=body, method=method, headers=request_headers
        )
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return response.status, response.read(), dict(response.headers)
        except urllib.error.HTTPError as error:
            return error.code, error.read(), dict(error.headers)
        except urllib.error.URLError as error:
            raise NasConnectionError(
                f"连不上 NAS：{error.reason}（检查地址、端口、是否在同一局域网）"
            ) from None
        except (OSError, http.client.HTTPException) as error:
            raise NasConnectionError(f"与 NAS 的连接中断：{error}") from None


class Report:
    def __init__(self):
        self.lines = []
        self.dir_move_same = None
        self.dir_move_cross = None
        self.file_move = None

    def add(self, tag: str, text: str):
        line = f"[{tag}] {text}"
        self.lines.append(line)
        print(line, flush=True)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="测试 NAS WebDAV 是否支持目录 MOVE（会自建并清理一个临时目录）"
    )
    parser.add_argument("--url", required=True, help="NAS 地址，例如 http://192.168.0.12:5005")
    parser.add_argument("--root", default="", help="远端目录，例如 /XiaoGuoYuan")
    parser.add_argument("--user", required=True, help="WebDAV 用户名")
    parser.add_argument("--password", default="", help="密码；不填则交互输入或读 NAS_PASSWORD")
    args = parser.parse_args()

    password = args.password or os.environ.get("NAS_PASSWORD") or getpass.getpass(
        "NAS 密码（输入不显示）: "
    )
    tester = Tester(args.url, args.root, args.user, password)
    report = Report()
    stamp = time.strftime("%Y%m%d%H%M%S")
    test_dir = f"__xgy_move_test_{stamp}"
    created = False

    def cleanup():
        if not created:
            return
        try:
            status, _, _ = tester.request("DELETE", test_dir, headers={"Depth": "infinity"})
        except NasConnectionError as error:
            report.add("WARN", f"清理时连接中断（{error}），临时目录 {test_dir} 可能还在，请手动删除")
            return
        if status in (200, 204, 207, 404):
            report.add("OK", f"清理临时目录 {test_dir}（HTTP {status}）")
        else:
            report.add("WARN", f"临时目录 {test_dir} 没能删掉（HTTP {status}），请手动删除")

    try:
        # 1. 连通性 / 认证 / WebDAV 能力
        status, _, headers = tester.request(
            "PROPFIND", "", headers={"Depth": "0", "Content-Type": "application/xml"}
        )
        dav = headers.get("DAV") or headers.get("dav") or "未返回"
        if status == 401:
            report.add("FAIL", "认证失败（401）：用户名或密码不对，或该账号没有 WebDAV 权限")
            return 2
        if status not in (200, 207):
            report.add("FAIL", f"PROPFIND 根目录失败（HTTP {status}）：检查地址/端口/目录路径")
            return 2
        report.add("OK", f"PROPFIND 根目录成功（HTTP {status}），服务端声明 DAV: {dav}")

        # 2. 临时目录与文件
        status, body, _ = tester.request("MKCOL", test_dir)
        if status not in (201, 405):
            report.add("FAIL", f"新建临时目录失败（HTTP {status}）：可能没有写权限，无法自动测试")
            return 2
        created = status == 201
        status, _, _ = tester.request("MKCOL", f"{test_dir}/aDir")
        if status != 201:
            report.add("FAIL", f"新建子目录失败（HTTP {status}）")
            return 2
        status, _, _ = tester.request(
            "PUT",
            f"{test_dir}/aDir/hello.txt",
            headers={"Content-Type": "application/octet-stream"},
            body=TEST_CONTENT,
        )
        if status not in (201, 204):
            report.add("FAIL", f"上传测试文件失败（HTTP {status}）")
            return 2
        report.add("OK", "临时目录、子目录、测试文件已创建")

        # 3. 同目录 MOVE 目录
        status, _, _ = tester.request(
            "MOVE",
            f"{test_dir}/aDir",
            headers={
                "Destination": tester.url_for(f"{test_dir}/bDir"),
                "Overwrite": "F",
            },
        )
        if status == 400:
            # 少数服务端只接受不带 host 的 Destination 路径，换一种再试
            status, _, _ = tester.request(
                "MOVE",
                f"{test_dir}/aDir",
                headers={
                    "Destination": tester.url_for(f"{test_dir}/bDir", include_host=False),
                    "Overwrite": "F",
                },
            )
        if status in (201, 204):
            report.dir_move_same = True
            report.add("OK", f"同目录 MOVE 目录成功（HTTP {status}）")
        else:
            report.dir_move_same = False
            report.add("FAIL", f"同目录 MOVE 目录失败（HTTP {status}）")

        moved = f"{test_dir}/bDir/hello.txt" if report.dir_move_same else f"{test_dir}/aDir/hello.txt"
        status, body, _ = tester.request("GET", moved)
        if status == 200 and body == TEST_CONTENT:
            report.add("OK", "MOVE 后文件内容完整")
        else:
            report.add("FAIL", f"MOVE 后读取文件异常（HTTP {status}）")

        # 4. 跨父目录 MOVE 目录
        tester.request("MKCOL", f"{test_dir}/sub")
        source_dir = f"{test_dir}/bDir" if report.dir_move_same else f"{test_dir}/aDir"
        target_dir = f"{test_dir}/sub/cDir"
        status, _, _ = tester.request(
            "MOVE",
            source_dir,
            headers={"Destination": tester.url_for(target_dir), "Overwrite": "F"},
        )
        if status in (201, 204):
            report.dir_move_cross = True
            report.add("OK", f"跨目录 MOVE 目录成功（HTTP {status}）")
            status, body, _ = tester.request("GET", f"{target_dir}/hello.txt")
            if status == 200 and body == TEST_CONTENT:
                report.add("OK", "跨目录 MOVE 后文件内容完整")
            else:
                report.add("FAIL", f"跨目录 MOVE 后读取文件异常（HTTP {status}）")
        else:
            report.dir_move_cross = False
            report.add("FAIL", f"跨目录 MOVE 目录失败（HTTP {status}）")

        # 5. 文件 MOVE
        src_file = f"{target_dir}/hello.txt" if report.dir_move_cross else f"{test_dir}/aDir/hello.txt"
        dst_file = (
            f"{target_dir}/hello2.txt" if report.dir_move_cross else f"{test_dir}/hello2.txt"
        )
        status, _, _ = tester.request(
            "MOVE",
            src_file,
            headers={"Destination": tester.url_for(dst_file), "Overwrite": "F"},
        )
        report.file_move = status in (201, 204)
        report.add(
            "OK" if report.file_move else "FAIL",
            f"文件 MOVE {'成功' if report.file_move else '失败'}（HTTP {status}）",
        )
    except NasConnectionError as error:
        report.add("FAIL", str(error))
        return 2
    finally:
        cleanup()

    print("\n===== 结论 =====")
    if report.dir_move_same and report.dir_move_cross:
        print("支持目录 MOVE：可以把整部剧的文件夹直接移动/重命名（同一目录和跨目录都行）。")
        return 0
    if report.file_move:
        print(
            "服务端不支持或限制目录 MOVE，但支持文件 MOVE："
            "整理分类时只能「逐个文件移动 + 删除旧空目录」，"
            "或者退回到不改 NAS 目录、只用 App 内筛选。"
        )
        return 1
    print("看不出支持 MOVE：请把上面的输出发给开发者，按状态码判断。")
    return 1


if __name__ == "__main__":
    sys.exit(main())
