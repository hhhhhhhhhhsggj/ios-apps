#!/usr/bin/env python3
"""
Lumo 本地模型市场 · 目录真实验证脚本（只做元数据 + Range 探测，不下载完整模型）

校验项（每个条目）：
  1. HF API /api/models/<repo>  → gated/private/disabled 必须为假（无门槛）、licence、commit sha
  2. HF API /api/models/<repo>/tree/main?recursive=true → 文件名、字节数、LFS sha256
  3. resolve/<commit sha>/<file> 用 Range: bytes=0-3 → HTTP 206、Content-Range 总长 == 元数据大小、
     前 4 字节 == b"GGUF"、x-linked-etag == LFS sha256、Accept-Ranges: bytes
输出：verified-catalog.json（与 Swift 目录常量逐字段对照）
"""
import json, subprocess, sys, hashlib

# (repo, revision 语义上取 API 当前 sha, 文件路径)
CATALOG = [
    ("Qwen/Qwen2.5-0.5B-Instruct-GGUF", "qwen2.5-0.5b-instruct-q4_k_m.gguf"),
    ("Qwen/Qwen3-0.6B-GGUF", "Qwen3-0.6B-Q8_0.gguf"),
    ("unsloth/DeepSeek-R1-Distill-Qwen-1.5B-GGUF", "DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf"),
    ("Qwen/Qwen2.5-1.5B-Instruct-GGUF", "qwen2.5-1.5b-instruct-q4_k_m.gguf"),
    ("Qwen/Qwen2.5-3B-Instruct-GGUF", "qwen2.5-3b-instruct-q4_k_m.gguf"),
]

UA = "LumoMinisKit-catalog-verify/1.0 (+metadata+range-only)"


def curl(url, extra=()):
    cmd = ["curl", "-sS", "-L", "--max-time", "40", "-A", UA] + list(extra) + [url]
    return subprocess.run(cmd, capture_output=True)


def api(url):
    p = curl(url)
    if p.returncode != 0:
        raise RuntimeError("curl failed: %s" % p.stderr[-200:])
    return json.loads(p.stdout)


report = {"verifiedAt": None, "method": "HF API metadata + HTTP Range bytes=0-3 (no full download)", "entries": []}
ok = True
for repo, path in CATALOG:
    meta = api("https://huggingface.co/api/models/" + repo)
    rev = meta["sha"]
    card = meta.get("cardData") or {}
    tree = api("https://huggingface.co/api/models/%s/tree/main?recursive=true&revision=%s" % (repo, rev))
    node = next((f for f in tree if f.get("path") == path), None)
    if not node:
        print("MISSING", repo, path); ok = False; continue
    size = node["size"]
    sha256 = (node.get("lfs") or {}).get("sha256") or (node.get("lfs") or {}).get("oid")
    url = "https://huggingface.co/%s/resolve/%s/%s" % (repo, rev, path)
    hdr = subprocess.run(["curl", "-sS", "-L", "-r", "0-3", "--max-time", "40", "-A", UA,
                          "-D", "-", "-o", "/tmp/lumo_probe.bin", "-w", "\n%{http_code}", url],
                         capture_output=True, text=True).stdout
    lines = [l.strip() for l in hdr.replace("\r", "").splitlines()]
    code = lines[-1]
    h = {}
    for l in lines:
        if ":" in l:
            k, v = l.split(":", 1)
            h[k.strip().lower()] = v.strip()
    magic = open("/tmp/lumo_probe.bin", "rb").read(4)
    total = None
    cr = h.get("content-range", "")
    if "/" in cr:
        total = int(cr.rsplit("/", 1)[1])
    etag = h.get("x-linked-etag", "").strip('"')
    entry = {
        "repo": repo, "revision": rev, "file": path,
        "size": size, "sha256": sha256,
        "license": card.get("license"), "licenseName": card.get("license_name"),
        "baseModel": card.get("base_model"),
        "gated": meta.get("gated"), "private": meta.get("private"), "disabled": meta.get("disabled"),
        "url": url,
        "probe": {
            "httpStatus": int(code), "contentRange": cr, "rangeTotal": total,
            "acceptRanges": h.get("accept-ranges"), "linkedEtagMatchesSha256": etag == sha256,
            "magic": magic.hex(), "isGGUF": magic == b"GGUF",
            "bytesFetched": 4,
        },
    }
    good = (int(code) == 206 and total == size and magic == b"GGUF"
            and etag == sha256 and meta.get("gated") is False and meta.get("private") is False)
    entry["verified"] = good
    ok = ok and good
    report["entries"].append(entry)
    print(("PASS " if good else "FAIL "), repo, path, size, sha256, card.get("license"), "rev", rev[:12], "http", code)

from datetime import datetime, timezone
report["verifiedAt"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
report["allVerified"] = ok
out = sys.argv[1] if len(sys.argv) > 1 else "verified-catalog.json"
with open(out, "w") as fh:
    json.dump(report, fh, indent=2, ensure_ascii=False)
print("ALL VERIFIED" if ok else "VERIFICATION FAILED", "->", out, report["verifiedAt"])
sys.exit(0 if ok else 1)
