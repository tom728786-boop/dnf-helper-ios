#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
本地静态校验：在推 CI 之前抓出会导致编译失败的明显问题。

检查：
  1. 括号/方括号/花括号平衡（忽略字符串与注释）
  2. 每个 swift 文件都能被 UTF-8 解码
  3. 用到的 iOS API 是否在 iOS 16 可用（黑名单式）
  4. Endpoint 常量与 Python 参考实现一致（AES key / RSA 公钥 / 已知签名）
  5. 活动 actId 与线上 /ide/page/{actId} 一致，声明的 flow 都存在（--online）

用法：
    python3 Tools/precheck.py
    python3 Tools/precheck.py --online
"""
import base64
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SWIFT_FILES = sorted(ROOT.glob("*.swift"))

# iOS 16 不可用的 API（会导致运行时崩溃或编译警告升级为错误）
IOS17_ONLY = [
    (".topBarTrailing", "iOS 17+，用 .navigationBarTrailing"),
    (".topBarLeading", "iOS 17+，用 .navigationBarLeading"),
    (".foregroundStyle(", "iOS 17 才完整支持 Style 语义，iOS 16 用 foregroundColor"),
    (".bold()", "iOS 16 无此 modifier，用 .fontWeight(.bold)"),
    (".monospaced()", "iOS 16 无此 modifier，用 .system(_:design:.monospaced)"),
    (".dateTime", "Text(_:format:.dateTime) 是 iOS 17 API"),
    ("@Observable", "iOS 17 Observation 框架，iOS 16 用 ObservableObject"),
    ("NavigationSplitView", "iOS 16 可用但布局差异大，本项目不用"),
    (".scrollBounceBehavior", "iOS 16.4+"),
    (".contentMargins", "iOS 17+"),
    (".sensoryFeedback", "iOS 17+"),
]

SPKI_B64 = (
    "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAoYepGcQuSHKCJK3HMQCWiPVKJ2BGDILSFNWjD5k6"
    "Ass77+ZHmhy58zG96eD9jMwjnZwItA8jMGfGBlWTkPp6yaKWJq0Dxqik99xBaLKnZN+Sxcfk3L8W7Mk+HoZZj"
    "urqdIjr73jDQbEzDeS3IzZGXBm6AkuopduhMHfGAOaENJ3LjxcTN/KKNBfiIzg4CI/TX2RPTawlivlBsKXLKN8"
    "zzziA5PQZfomld+jZX+f7Nn7ki08kqqCVINLVNJnj9JMXQI/2E6s6OVRQP1YE6wF/qcLB0aEeDZWZyTA6h5a3h"
    "+CpCxOtmmTTX0wqH38XBwTMRHFxn9IhiIUTiTSJ053SEQIDAQAB"
)

EXPECTED_SIGN_PREFIX = "1e5adbbce20d1c163e8ef9d2dbde34ba88e948953a9bc63218ea92b91f658527"


def strip_code(text: str) -> str:
    """去掉注释和字符串内容，只留结构性字符"""
    out = []
    i = 0
    n = len(text)
    in_line_comment = False
    in_block_comment = 0
    in_string = False
    in_multiline = False

    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if c == "\n":
                in_line_comment = False
                out.append(c)
            i += 1
            continue

        if in_block_comment:
            if c == "*" and nxt == "/":
                in_block_comment -= 1
                i += 2
                continue
            if c == "/" and nxt == "*":
                in_block_comment += 1
                i += 2
                continue
            i += 1
            continue

        if in_multiline:
            if c == '"' and text[i:i + 3] == '"""':
                in_multiline = False
                i += 3
                continue
            i += 1
            continue

        if in_string:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_string = False
            i += 1
            continue

        if c == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if c == "/" and nxt == "*":
            in_block_comment = 1
            i += 2
            continue
        if text[i:i + 3] == '"""':
            in_multiline = True
            i += 3
            continue
        if c == '"':
            in_string = True
            i += 1
            continue

        out.append(c)
        i += 1

    return "".join(out)


def strip_spki(der: bytes) -> bytes:
    def read_tlv(buf, pos):
        tag = buf[pos]; pos += 1
        ln = buf[pos]; pos += 1
        if ln & 0x80:
            k = ln & 0x7F
            ln = int.from_bytes(buf[pos:pos + k], "big")
            pos += k
        return tag, buf[pos:pos + ln], pos + ln

    tag, outer, _ = read_tlv(der, 0)
    assert tag == 0x30
    t1, _, p = read_tlv(outer, 0)
    assert t1 == 0x30
    t2, bitstr, _ = read_tlv(outer, p)
    assert t2 == 0x03
    return bitstr[1:]


def main() -> int:
    fails = []
    warns = []

    if not SWIFT_FILES:
        print("[FAIL] 找不到 .swift 文件")
        return 1

    print(f"== 1. 语法结构（{len(SWIFT_FILES)} 个文件）==")
    for f in SWIFT_FILES:
        raw = f.read_bytes()
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError as e:
            fails.append(f"{f.name}: UTF-8 解码失败 {e}")
            continue

        code = strip_code(text)
        pairs = [("{", "}"), ("(", ")"), ("[", "]")]
        ok = True
        for o, c in pairs:
            d = code.count(o) - code.count(c)
            if d != 0:
                fails.append(f"{f.name}: {o}{c} 不平衡，差 {d}")
                ok = False
        if ok:
            print(f"  [OK] {f.name}  ({len(text.splitlines())} 行)")

    print()
    print("== 2. iOS 16 API 兼容性 ==")
    for f in SWIFT_FILES:
        text = f.read_text(encoding="utf-8")
        code = strip_code(text)
        for bad, hint in IOS17_ONLY:
            if bad in code:
                warns.append(f"{f.name}: 出现 {bad} —— {hint}")
    if not warns:
        print("  [OK] 未发现 iOS 17+ 专属 API")
    else:
        for w in warns:
            print(f"  [WARN] {w}")

    print()
    print("== 3. 常量一致性 ==")
    net = (ROOT / "Net.swift").read_text(encoding="utf-8")

    m = re.search(r'aesKey\s*=\s*"([^"]+)"', net)
    if not m or m.group(1) != "se35d32s63r7m23m":
        fails.append("AES key 与 djc_helper 不一致")
    else:
        print("  [OK] AES key = se35d32s63r7m23m")

    m = re.search(r'rsaPublicKeyBase64\s*=\s*"([^"]+)"', net)
    if not m:
        fails.append("找不到 rsaPublicKeyBase64")
    else:
        swift_der = base64.b64decode(m.group(1))
        expect = strip_spki(base64.b64decode(SPKI_B64))
        if len(swift_der) != 270:
            fails.append(f"RSA 公钥长度 {len(swift_der)}，应为 270")
        elif swift_der != expect:
            fails.append("RSA 公钥与 APK 原件剥头结果不一致")
        else:
            print(f"  [OK] RSA 公钥 {len(swift_der)} 字节 PKCS#1，与 APK 一致")

    runner = (ROOT / "Runner.swift").read_text(encoding="utf-8")
    if EXPECTED_SIGN_PREFIX not in runner:
        fails.append(f"自检里的期望签名前缀不对，应为 {EXPECTED_SIGN_PREFIX[:32]}…")
    else:
        print(f"  [OK] 自检期望签名与 Python 参考实现一致")

    print()
    print("== 4. 活动表 ==")
    acts = re.findall(r'name:\s*"([^"]+)",\s*\n\s*actId:\s*"([^"]+)"', net)
    flow_ids = re.findall(r'flowId:\s*"(\d+)"', net)
    if len(acts) < 5:
        fails.append(f"活动表只解析到 {len(acts)} 个活动")
    else:
        print(f"  [OK] {len(acts)} 个活动，{len(flow_ids)} 个 flow")
        for name, aid in acts:
            print(f"       {name:14s} {aid}")

    # 自检要求活动数 >=5 且 flow >=30
    if len(flow_ids) < 30:
        fails.append(f"flow 总数 {len(flow_ids)} < 30，与自检断言不符")

    print()
    if "--online" in sys.argv:
        print("== 5. 线上校验 ==")
        for name, aid in acts:
            if not re.match(r"^\d+_", aid):
                print(f"  {name:14s} 跳过（非 IDE actId）")
                continue
            url = f"https://comm.ams.game.qq.com/ide/page/{aid}"
            try:
                with urllib.request.urlopen(url, timeout=10) as r:
                    body = r.read().decode("utf-8", "replace")
            except Exception as e:
                fails.append(f"{name}: 请求 {aid} 失败 {e}")
                continue

            live = set(re.findall(r'"(\d{6})":\s*\{', body))
            block = net.split(f'actId: "{aid}"', 1)[-1].split("Activity(", 1)[0]
            declared = set(re.findall(r'flowId:\s*"(\d+)"', block))
            declared |= set(re.findall(r'probeFlow:\s*"(\d+)"', block))
            missing = declared - live
            if missing:
                fails.append(f"{name}: 线上不存在 {sorted(missing)}")
            else:
                print(f"  [OK] {name:14s} {len(declared)} 个 flow 全部在线")

    print()
    if fails:
        print(f"===== 失败 {len(fails)} 项 =====")
        for f in fails:
            print(f"  [FAIL] {f}")
        return 1

    print("全部通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
