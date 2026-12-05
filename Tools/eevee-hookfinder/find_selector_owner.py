#!/usr/bin/env python3
r"""从解密 IPA 的 Spotify 二进制里，把「某个 selector 属于哪个 ObjC 类」查出来。

为什么需要它：Swift 类的方法表不在 `__objc_methname` 那种"名字一搜就到"的位置，
而 `strings` 只给出方法名、给不出归属。要判断 `toggleVocalRemoval` 到底挂在
`Lyrics_VocalRemovalImpl` 还是某个 VC 上，必须走 ObjC 的类结构：
`__objc_classlist` → class_ro_t → baseMethods 的 name 索引 → `__objc_selrefs`。

用法：
    python Tools/eevee-hookfinder/find_selector_owner.py <Spotify二进制> toggleVocalRemoval
    python Tools/eevee-hookfinder/find_selector_owner.py <Spotify二进制> --grep VocalRemoval

只读，不写任何东西。
"""

import struct
import sys

# ── Mach-O 常量 ────────────────────────────────────────────────────────────
LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x2
LC_DYLD_CHAINED_FIXUPS = 0x80000034

# section 类型
S_REGULAR = 0x0
S_CSTRING_LITERALS = 0x2

# ObjC 运行时结构里用到的相对偏移基址
FAST_DATA_MASK = 0x00007FFFFFFFFFF8

# dyld chained fixups 的 page 格式。只处理 64_OFFSET —— 这是 iOS 上
# arm64（非 arm64e）解密的第三方 IPA 里最常见的一种。
DYLD_CHAINED_PTR_64_OFFSET = 6
DYLD_CHAINED_PTR_START_NONE = 0xFFFF


class MachO:
    def __init__(self, path):
        with open(path, "rb") as handle:
            self.data = handle.read()
        magic = struct.unpack_from("<I", self.data, 0)[0]
        if magic != 0xFEEDFACF:
            raise SystemExit(f"not a little-endian 64-bit Mach-O (magic=0x{magic:08x})")
        self.header = struct.unpack_from("<IiiIIIII", self.data, 0)
        self.ncmds = self.header[4]
        self.sections = {}
        self.segments = []
        self.symtab = None
        self.image_base = None
        self._fixup_command = None
        # vmaddr -> 已解码的指针值。只装 chained fixups 覆盖到的那些地址。
        self.fixed = {}
        self._parse_load_commands()
        if self._fixup_command is not None:
            self._decode_chained_fixups(self._fixup_command)

    def _parse_load_commands(self):
        offset = 32  # mach_header_64 大小
        for _ in range(self.ncmds):
            cmd, cmdsize = struct.unpack_from("<II", self.data, offset)
            if cmd == LC_SEGMENT_64:
                self._parse_segment(offset)
            elif cmd == LC_SYMTAB:
                self.symtab = struct.unpack_from("<IIII", self.data, offset + 8)
            elif cmd == LC_DYLD_CHAINED_FIXUPS:
                self._fixup_command = struct.unpack_from("<I", self.data, offset + 8)[0]
            offset += cmdsize

    # ── chained fixups ────────────────────────────────────────────────────
    def _decode_chained_fixups(self, dataoff):
        """把磁盘上的链式指针还原成真实地址。

        为什么要这一步：iOS 15 之后打出来的二进制里，`__DATA*` 里的指针**不是**直接地址，
        而是「36 位 target + 11 位 next + bind/auth 标志」的打包值。按裸 u64 读出来
        会得到一个既不在任何 section 里、也不等于真实地址的数 —— 类名、方法表全都解析不出来。
        """
        base = dataoff
        version, starts_off = struct.unpack_from("<II", self.data, base)[0:2]
        if version != 0:
            raise SystemExit(f"unsupported chained fixups version {version}")

        segments_start = base + starts_off
        seg_count = struct.unpack_from("<I", self.data, segments_start)[0]

        # 每个段的起始 vmaddr 来自 __TEXT 的 header，image_base 就是第一个段
        text = self.sections.get("__TEXT,__text")
        if text is None:
            return
        self.image_base = 0x100000000  # arm64 非 PIE 偏移的固定基址

        for index in range(seg_count):
            seg_info_off = struct.unpack_from("<I", self.data, segments_start + 4 + index * 4)[0]
            if seg_info_off == 0:
                continue
            info = segments_start + seg_info_off
            _size, page_size, pointer_format = struct.unpack_from("<IHH", self.data, info)
            seg_offset = struct.unpack_from("<Q", self.data, info + 8)[0]
            # 布局：size(4) page_size(2) pointer_format(2) segment_offset(8)
            #       max_valid_pointer(4) page_count(2) page_starts(page_count × 2)
            page_count = struct.unpack_from("<H", self.data, info + 20)[0]
            page_starts = info + 22

            if pointer_format != DYLD_CHAINED_PTR_64_OFFSET:
                raise SystemExit(
                    f"page format {pointer_format} is not supported "
                    f"(only DYLD_CHAINED_PTR_64_OFFSET = {DYLD_CHAINED_PTR_64_OFFSET})"
                )

            segment_vmaddr = self.image_base + seg_offset
            for page in range(page_count):
                start = struct.unpack_from("<H", self.data, page_starts + page * 2)[0]
                if start == DYLD_CHAINED_PTR_START_NONE:
                    continue
                self._walk_chain(segment_vmaddr + page * page_size + start)

    def _walk_chain(self, vmaddr):
        while True:
            offset = self.file_offset(vmaddr)
            if offset is None or offset + 8 > len(self.data):
                return
            raw = struct.unpack_from("<Q", self.data, offset)[0]
            next_delta = (raw >> 51) & 0x7FF
            is_bind = (raw >> 62) & 1
            target = raw & 0xFFFFFFFFF

            if is_bind:
                # 绑定到外部符号：这里只需要它的存在，值留作 None。
                self.fixed[vmaddr] = None
            else:
                self.fixed[vmaddr] = self.image_base + target

            if next_delta == 0:
                return
            vmaddr += next_delta * 4

    def _parse_segment(self, offset):
        segname = self.data[offset + 8:offset + 24].rstrip(b"\0").decode("latin1")
        vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", self.data, offset + 24)
        self.segments.append({
            "name": segname,
            "addr": vmaddr,
            "size": vmsize,
            "offset": fileoff,
            "filesize": filesize,
        })
        nsects = struct.unpack_from("<I", self.data, offset + 64)[0]
        section_offset = offset + 72
        for _ in range(nsects):
            sectname = self.data[section_offset:section_offset + 16].rstrip(b"\0").decode("latin1")
            segname2 = self.data[section_offset + 16:section_offset + 32].rstrip(b"\0").decode("latin1")
            addr, size = struct.unpack_from("<QQ", self.data, section_offset + 32)
            sec_fileoff = struct.unpack_from("<I", self.data, section_offset + 48)[0]
            flags = struct.unpack_from("<I", self.data, section_offset + 64)[0]
            key = f"{segname2},{sectname}"
            self.sections[key] = {
                "addr": addr,
                "size": size,
                "offset": sec_fileoff,
                "flags": flags,
                "seg": segname2,
                "sect": sectname,
            }
            section_offset += 80

    # ── 地址换算 ──────────────────────────────────────────────────────────
    def file_offset(self, vmaddr):
        """VM 地址 → 文件偏移。先按 section 找，再退到整段。

        为什么必须退到整段：chained fixups 的 page 起点落在段内、但**不在任何 section 里**
        （比如 `__DATA_CONST` 里 section 之间的空隙），只按 section 找会漏掉它们。
        """
        for section in self.sections.values():
            if section["addr"] <= vmaddr < section["addr"] + section["size"]:
                return section["offset"] + (vmaddr - section["addr"])
        for segment in self.segments:
            if segment["filesize"] == 0:
                continue
            if segment["addr"] <= vmaddr < segment["addr"] + segment["filesize"]:
                return segment["offset"] + (vmaddr - segment["addr"])
        return None

    def read_cstring(self, vmaddr):
        offset = self.file_offset(vmaddr)
        if offset is None or offset >= len(self.data):
            return None
        end = self.data.find(b"\0", offset)
        if end < 0:
            return None
        return self.data[offset:end].decode("latin1", "replace")

    def read_u64(self, vmaddr):
        # chained fixups 覆盖到的地址必须用解码后的值，裸读拿到的是打包值。
        if vmaddr in self.fixed:
            return self.fixed[vmaddr]
        offset = self.file_offset(vmaddr)
        if offset is None:
            return None
        return struct.unpack_from("<Q", self.data, offset)[0]

    def read_u32(self, vmaddr):
        offset = self.file_offset(vmaddr)
        if offset is None:
            return None
        return struct.unpack_from("<I", self.data, offset)[0]

    def read_i32(self, vmaddr):
        offset = self.file_offset(vmaddr)
        if offset is None:
            return None
        return struct.unpack_from("<i", self.data, offset)[0]


def demangle_class_name(raw):
    """`_TtC23Lyrics_VocalRemovalImpl29LyricsVocalRemovalServiceImpl` → 可读名。

    只处理 `_TtC<len><Module><len><Class>` 这一种 Swift 类形状；
    不是这个形状的原样返回。
    """
    if not raw.startswith("_TtC"):
        return raw
    body = raw[4:]
    parts = []
    index = 0
    while index < len(body):
        digits_start = index
        while index < len(body) and body[index].isdigit():
            index += 1
        if digits_start == index:
            break
        length = int(body[digits_start:index])
        parts.append(body[index:index + length])
        index += length
    if len(parts) >= 2:
        return f"{parts[0]}.{parts[1]}"
    return raw


def collect_selector_owners(macho):
    """返回 {selector: set(类名)}。

    走 `__objc_classlist`：每个 class_t 的 `data` 指针带 0x...8 标记，
    掩掉之后是 class_ro_t，`baseMethods` 指向 method_list_t。
    """
    owners = {}
    classlist = macho.sections.get("__DATA,__objc_classlist") or \
        macho.sections.get("__DATA_CONST,__objc_classlist")
    if classlist is None:
        raise SystemExit("no __objc_classlist — is this really the main binary?")

    count = classlist["size"] // 8
    for i in range(count):
        class_addr = classlist["addr"] + i * 8
        class_ptr = macho.read_u64(class_addr)
        if not class_ptr:
            continue
        # class_t: isa(8) superclass(8) cache(8) vtable(8) data(8)
        data_ptr = macho.read_u64(class_ptr + 32)
        if not data_ptr:
            continue
        ro = data_ptr & FAST_DATA_MASK
        name_ptr = macho.read_u64(ro + 24)   # class_ro_t.name
        if not name_ptr:
            continue
        class_name = macho.read_cstring(name_ptr)
        if not class_name:
            continue
        pretty = demangle_class_name(class_name)

        method_list = macho.read_u64(ro + 32)  # class_ro_t.baseMethods
        if not method_list:
            continue
        _collect_methods(macho, method_list, pretty, owners)
    return owners


def _collect_methods(macho, method_list, class_name, owners):
    entsize_flags = macho.read_u32(method_list)
    if entsize_flags is None:
        return
    count = macho.read_u32(method_list + 4)
    if count is None or count > 20000:
        return
    # 低位是 flags，高位是 entry size（relative method lists 会带 0x80000000）
    entsize = entsize_flags & 0xFFFC
    if entsize < 12:
        entsize = 12
    relative = bool(entsize_flags & 0x80000000)

    for index in range(count):
        entry = method_list + 8 + index * entsize
        if relative:
            # relative method list：三个 int32，第一个是 name 相对 entry 的偏移。
            # ⚠️ 指向的是 `__objc_selrefs` 里的一个槽，**不是**字符串本身 ——
            # 那个槽自己又是 chained fixup，必须再解一次才拿到 `__objc_methname` 的地址。
            name_offset = macho.read_i32(entry)
            if name_offset is None:
                continue
            slot = entry + name_offset
            string_addr = macho.read_u64(slot)
            selector = macho.read_cstring(string_addr) if string_addr else None
        else:
            name_ptr = macho.read_u64(entry)
            if not name_ptr:
                continue
            selector = macho.read_cstring(name_ptr)
        if not selector:
            continue
        owners.setdefault(selector, set()).add(class_name)


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    path = argv[1]
    target = argv[2]
    grep_mode = target == "--grep"
    pattern = argv[3] if grep_mode and len(argv) > 3 else None

    macho = MachO(path)
    owners = collect_selector_owners(macho)
    print(f"# {len(owners)} distinct selector(s) across the class list", file=sys.stderr)

    if grep_mode:
        needle = (pattern or "").lower()
        hits = sorted(
            (sel, cls) for sel, classes in owners.items()
            for cls in classes
            if needle in sel.lower() or needle in cls.lower()
        )
        if not hits:
            print(f"no selector or class matching {pattern!r}")
            return 1
        for selector, cls in hits:
            print(f"{cls}\t{selector}")
        return 0

    classes = owners.get(target)
    if not classes:
        print(f"{target!r} not found in any ObjC class method list")
        return 1
    for cls in sorted(classes):
        print(f"{cls}\t{target}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
