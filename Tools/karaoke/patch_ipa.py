#!/usr/bin/env python3
r"""把观察式 trampoline 装进一份 IPA，输出打了补丁的 IPA。

为什么要单独一步而不是塞进 `cyan`：`cyan` 只负责注入 dylib，它不碰宿主
可执行文件的字节。而观察点必须写进 `Payload/Spotify.app/Spotify` 本身，
并且**要在重签名之前** —— 改完字节原签名就失效了。

流水线里的位置：`原始 IPA → 本脚本 → cyan 注入 dylib → 重签`。

只改一个条目（`Payload/Spotify.app/Spotify`），其余条目原样复制并保留
它们的 zip 元数据 —— 包括权限位与时间戳，否则重签会失败。

用法：
    python Tools/karaoke/patch_ipa.py <输入.ipa> -o <输出.ipa> \
        --profile Tools/karaoke/targets/spotify-9.2.2.json
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import patch_export as P  # noqa: E402

EXECUTABLE = "Payload/Spotify.app/Spotify"
INFO_PLIST = "Payload/Spotify.app/Info.plist"


def spotify_version(archive: zipfile.ZipFile) -> str | None:
    """从 Info.plist 里读版本号。

    不引 plistlib 也能做：这里只想要一个字符串，而且 plist 可能是二进制格式。
    用 plistlib 更稳 —— 它是标准库，没有额外依赖。
    """
    import plistlib

    try:
        info = plistlib.loads(archive.read(INFO_PLIST))
    except (KeyError, plistlib.InvalidFileException):
        return None
    return info.get("CFBundleShortVersionString")


def patch_ipa(source: Path, output: Path, profile: dict, skip_when_mismatch: bool = False) -> dict:
    with zipfile.ZipFile(source) as archive:
        version = spotify_version(archive)
        expected = profile.get("spotify_version")
        if expected and version and version != expected:
            if not skip_when_mismatch:
                raise P.ProfileError(
                    f"这份 IPA 是 Spotify {version}，而 profile 针对 {expected}；"
                    "观察点的地址与指令指纹只对得上后者"
                )
            # 版本对不上、调用方又允许跳过：把原始 IPA 原样抄一份出去。
            #
            # 这不是"补一半"：观察点只是缓存导出的诊断入口，宿主里没有它们的 trampoline
            # 时一份**完整**的 App 照样启动、卡拉OK的实时链路也照样工作 —— 那个符号是
            # dylib 自己定义的，宿主不提供它。所以跳过是安全且可解释的。
            archive.close()
            shutil.copyfile(source, output)
            return {
                "input": str(source),
                "output": str(output),
                "spotify_version": version,
                "profile_spotify_version": expected,
                "patched_entry": None,
                "boundaries": [],
                "skipped": f"IPA is Spotify {version}, the profile targets {expected}",
            }
        try:
            binary = archive.read(EXECUTABLE)
        except KeyError:
            raise P.ProfileError(f"IPA 里没有 {EXECUTABLE}")

        patched, report = P.patch(binary, profile)

        # 保留每个条目的 ZipInfo：权限位、时间戳、压缩方式都要原样带过去，
        # 否则重签与安装都会出问题。只替换那一个条目的内容。
        with zipfile.ZipFile(output, "w", allowZip64=True) as result:
            for item in archive.infolist():
                data = patched if item.filename == EXECUTABLE else archive.read(item.filename)
                result.writestr(item, data)

    report["input"] = str(source)
    report["output"] = str(output)
    report["spotify_version"] = version
    report["patched_entry"] = EXECUTABLE
    return report


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="把观察式 trampoline 装进一份 IPA")
    parser.add_argument("ipa", type=Path)
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--report", type=Path, help="把结果写进这个 JSON 文件")
    parser.add_argument(
        "--skip-when-mismatch",
        action="store_true",
        help="IPA 版本与 profile 不一致时原样输出、只报一行说明（用于跟新版 Spotify 发版）",
    )
    args = parser.parse_args(argv)

    profile = json.loads(args.profile.read_text(encoding="utf-8"))
    try:
        report = patch_ipa(args.ipa, args.output, profile, args.skip_when_mismatch)
    except P.ProfileError as error:
        print(f"拒绝打补丁：{error}", file=sys.stderr)
        return 1

    if report.get("skipped"):
        # 这一行要显眼：产出的包没有观察点，缓存导出探测在新版本上不会有命中。
        print(f"跳过观察点：{report['skipped']} —— 输出的是未改字节的原始 IPA")
        print(f"\n0 个观察点写入 {args.output}（{report['spotify_version']}）")
    else:
        for change in report["boundaries"]:
            print(f"  {change['boundary']:18s} kind={change['kind']:2d} "
                  f"{change['entry']} → {change['cave']}")
        print(f"\n{len(report['boundaries'])} 个观察点已装进 {args.output}")

    if args.report:
        args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
