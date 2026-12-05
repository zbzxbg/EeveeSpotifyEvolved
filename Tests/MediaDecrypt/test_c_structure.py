"""C/ObjC 源码的结构检查（不需要编译器）。

本机与 CI 的 Swift 侧守卫脚本覆盖不到 C/ObjC，而 `Sources/EeveeSpotifyC/MediaDecrypt`
里那段解密代码又只能在带 iOS SDK 的机器上真正编译。这里补一层**结构性**检查：
它挡不住类型错误，但挡得住最容易犯、且最难在真机上定位的那几类 ——

- 括号 / 花括号不配对（编辑时漏删一行就会这样）；
- `#pragma clang diagnostic push` 没有配对的 `pop`（会把后续所有诊断都关掉）；
- 头文件里声明了、实现文件里没有定义的函数（链接期才报，且符号名对不上时
  错误信息指向别处）；
- `#pragma once` 缺失（重复包含时会重定义 static 常量）。

刻意不做的事：不判断类型、不展开宏、不解析 ObjC 语法。
"""

import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
TARGET = ROOT / "Sources/EeveeSpotifyC/MediaDecrypt"

failures = []


def fail(message):
    failures.append(message)


def strip_code(text):
    """去掉注释与字符串字面量，只留结构性字符。

    保留换行，让行号还能对得上；字符串换成空占位，避免里面的括号干扰配对。
    """
    out = []
    i = 0
    n = len(text)
    while i < n:
        two = text[i:i + 2]
        if two == "//":
            while i < n and text[i] != "\n":
                i += 1
        elif two == "/*":
            i += 2
            while i < n and text[i:i + 2] != "*/":
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
        elif text[i] == '"':
            out.append('""')
            i += 1
            while i < n and text[i] != '"':
                if text[i] == "\\":
                    i += 1
                i += 1
            i += 1
        elif text[i] == "'":
            out.append("''")
            i += 1
            while i < n and text[i] != "'":
                if text[i] == "\\":
                    i += 1
                i += 1
            i += 1
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def check_balance(path, code):
    pairs = {")": "(", "]": "[", "}": "{"}
    stack = []
    for index, char in enumerate(code):
        if char in "([{":
            stack.append((char, index))
        elif char in pairs:
            if not stack or stack[-1][0] != pairs[char]:
                line = code[:index].count("\n") + 1
                fail(f"{path.name}:{line}: 多余的 `{char}`")
                return
            stack.pop()
    if stack:
        char, index = stack[-1]
        line = code[:index].count("\n") + 1
        fail(f"{path.name}:{line}: `{char}` 没有闭合")


def check_pragmas(path, text):
    pushes = len(re.findall(r"#pragma clang diagnostic push", text))
    pops = len(re.findall(r"#pragma clang diagnostic pop", text))
    if pushes != pops:
        fail(f"{path.name}: diagnostic push {pushes} 个、pop {pops} 个，不配对")


def check_pragma_once(path, text):
    if path.suffix == ".h" and "#pragma once" not in text:
        fail(f"{path.name}: 头文件缺 `#pragma once`")


# 头文件里用 `返回类型 名字(...);` 形式声明、且名字以 SAP 开头的函数，
# 必须在某个 .c/.m 里真的定义。
DECL = re.compile(r"^[A-Za-z_][\w \t\*]*?\b(SAP\w+)\s*\([^;]*\)\s*;", re.M)


def declared_functions():
    declared = {}
    for header in sorted(TARGET.glob("*.h")):
        text = header.read_text(encoding="utf-8")
        code = strip_code(text)
        for match in DECL.finditer(code):
            name = match.group(1)
            # 宏与 static inline 不算外部符号。
            line_start = code.rfind("\n", 0, match.start()) + 1
            line = code[line_start:match.start()].strip()
            if line.startswith("#") or "static inline" in text[max(0, match.start() - 200):match.start()]:
                continue
            declared[name] = header.name
    return declared


def defined_functions():
    defined = set()
    for source in sorted(list(TARGET.glob("*.c")) + list(TARGET.glob("*.m"))):
        code = strip_code(source.read_text(encoding="utf-8"))
        # 定义：名字后面跟参数表，且这一行末尾是 `{`（可能跨行，所以看括号配对后）。
        for match in re.finditer(r"\b(SAP\w+)\s*\([^;{}]*\)\s*\{", code):
            defined.add(match.group(1))
    return defined


files = sorted(list(TARGET.glob("*.c")) + list(TARGET.glob("*.m")) + list(TARGET.glob("*.h")))
if not files:
    fail("没有找到任何 C/ObjC 源文件")

for path in files:
    text = path.read_text(encoding="utf-8")
    code = strip_code(text)
    check_balance(path, code)
    check_pragmas(path, text)
    check_pragma_once(path, text)

declared = declared_functions()
defined = defined_functions()
for name, header in sorted(declared.items()):
    if name not in defined:
        fail(f"{header} 声明了 {name}，但没有源文件定义它")

# `_Static_assert` 是 C11 的，Objective-C 编译单元也支持；但要确认 ABI 断言还在。
frame = (TARGET / "ExportRegisterFrame.h").read_text(encoding="utf-8")
for expected in ("== 248", "== 256", "== 768", "== 800"):
    if expected not in frame:
        fail(f"ExportRegisterFrame.h 缺少 offsetof/sizeof 断言 {expected}")

if failures:
    print("C/ObjC 结构检查失败：")
    for failure in failures:
        print(f"  · {failure}")
    raise SystemExit(1)

print(f"C/ObjC 结构检查通过：{len(files)} 个文件，括号配对、pragma 配对、"
      f"{len(declared)} 个外部声明的定义、ABI 断言都齐全。")
