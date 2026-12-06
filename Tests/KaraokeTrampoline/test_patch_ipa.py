"""patch_ipa 的版本闸门回归测试（纯 Python，不需要工具链，也不需要真 IPA）。

`--skip-when-mismatch` 存在的理由：观察点的地址与指令指纹是按一份具体的 Spotify
二进制定位的，而跟新版发版时不该被这一步卡住。这条测试钉住三件事：

  · 版本不一致、又没给开关时**拒绝**，且不留下输出文件 —— 绝不能产出"看起来
    打过补丁、其实没打"的包，那种包在设备上只会表现为缓存导出永远 0 命中；
  · 给了开关时输出与输入**逐字节相同**，报告里带 skipped 原因、boundaries 为空；
  · 两条路的报告都带 input / output，工作流直接读它打印。
"""

import pathlib
import plistlib
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/karaoke"))

import patch_export as P  # noqa: E402
import patch_ipa as I  # noqa: E402

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def make_ipa(path: pathlib.Path, version: str) -> pathlib.Path:
    info = {"CFBundleShortVersionString": version}
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(I.INFO_PLIST, plistlib.dumps(info))
        # 内容不重要：跳过那条路只复制、不解析；拒绝那条路在读它之前就返回了。
        archive.writestr(I.EXECUTABLE, b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    return path


with tempfile.TemporaryDirectory() as temporary:
    folder = pathlib.Path(temporary)
    source = make_ipa(folder / "spotify-9.2.6.ipa", "9.2.6")
    profile = {"spotify_version": "9.2.2"}

    strict_output = folder / "strict.ipa"
    try:
        I.patch_ipa(source, strict_output, profile)
    except P.ProfileError:
        rejected = True
    else:
        rejected = False

    check(rejected, "版本不一致且没给 --skip-when-mismatch 时必须拒绝")
    check(not strict_output.exists(), "拒绝时不该留下输出文件")

    skipped_output = folder / "skipped.ipa"
    report = I.patch_ipa(source, skipped_output, profile, skip_when_mismatch=True)

    skipped = report.get("skipped") or ""
    check("9.2.6" in skipped and "9.2.2" in skipped,
          "跳过报告里要写清两边版本，否则日志读不出为什么没装观察点")
    check(report.get("boundaries") == [], "跳过时 boundaries 必须是空数组")
    check(report.get("patched_entry") is None, "跳过时不该声称改了哪个条目")
    check(report.get("spotify_version") == "9.2.6", "报告里的 IPA 版本取自 Info.plist")
    check(report.get("input") == str(source) and report.get("output") == str(skipped_output),
          "报告要写出输入与输出路径")
    check(skipped_output.exists(), "跳过时仍要产出一份可用的 IPA")
    check(skipped_output.read_bytes() == source.read_bytes(),
          "跳过的输出必须与输入逐字节相同")

if failures:
    print("patch_ipa 版本闸门测试失败：")
    for failure in failures:
        print(f"  · {failure}")
    raise SystemExit(1)

print("patch_ipa 版本闸门测试通过：不一致时拒绝、给开关时输出原样 IPA 并写明原因。")
