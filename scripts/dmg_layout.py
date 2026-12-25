"""Shared installer layout adapted from the local MacUnzip family installer."""
import struct
import plistlib
PAPER = (251,252,253)
ICON = 88

def alias(volume: str, path: str) -> bytes:
    """A version-3 Finder alias that names one file by volume and path alone, so nothing of the build machine is in it."""
    folder, _, name = path.rpartition("/")

    def tagged(number: int, data: bytes) -> bytes:
        return struct.pack(">hh", number, len(data)) + data + b"\0" * (len(data) & 1)  # each tag starts on an even offset

    def wide(number: int, text: str) -> bytes:
        data = text.encode("utf-16be")
        return struct.pack(">hhh", number, len(data) + 2, len(data) // 2) + data

    body = b"".join([
        struct.pack(">hQ4shIIQI14s", 0, 0, b"H+\0\0", 0, 16, 17, 0, 0, b"\0" * 14),  # a file, with no dates or ids for Finder to match
        tagged(0, folder.encode()), struct.pack(">hhQhhQ", 16, 8, 0, 17, 8, 0), tagged(1, struct.pack(">I", 16)),  # parent, dates, folder ids
        tagged(2, f"{volume}:{folder}:{name}".encode()), wide(14, name), wide(15, volume),
        tagged(18, f"/{path}".encode()), tagged(19, f"/Volumes/{volume}".encode()), struct.pack(">hh", -1, 0),
    ])
    record = struct.pack(">4shh", b"\0\0\0\0", 0, 3) + body
    return record[:4] + struct.pack(">h", len(record)) + record[6:]  # the record carries its own length


def layout(volume: str, picture_path: str, icons: dict[str, tuple[int, int]], bounds: tuple[int, int, int, int]) -> bytes:
    """A whole ``.DS_Store``: the Finder window of a disk image, as one leaf node inside the buddy allocator Finder
    expects. The format is the one ``ds_store`` writes (github.com/al45tair/ds_store); its reader and Finder both read
    this output."""
    x, y, width, height = bounds
    paper = {f"backgroundColor{channel}": value / 255 for channel, value in zip(("Red", "Green", "Blue"), PAPER)}
    records = [
        (".", b"vSrn", b"long", struct.pack(">I", 1)),
        (".", b"bwsp", b"blob", plistlib.dumps({
            "ShowStatusBar": False, "WindowBounds": f"{{{{{x}, {y}}}, {{{width}, {height}}}}}", "ContainerShowSidebar": False,
            "PreviewPaneVisibility": False, "SidebarWidth": 135, "ShowTabView": False, "ShowToolbar": False, "ShowPathbar": False, "ShowSidebar": False,
        }, fmt=plistlib.FMT_BINARY)),
        (".", b"icvp", b"blob", plistlib.dumps({
            "viewOptionsVersion": 1, "backgroundType": 2, **paper,  # Finder 27 drops the whole record, picture included, when the colour keys are missing
            "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none",
            "showIconPreview": False, "showItemInfo": False, "labelOnBottom": True, "textSize": 13.0, "iconSize": float(ICON),
            "scrollPositionX": 0.0, "scrollPositionY": 0.0, "backgroundImageAlias": alias(volume, picture_path),
        }, fmt=plistlib.FMT_BINARY)),
        (".", b"icvl", b"type", b"icnv"),
    ]
    records += [(name, b"Iloc", b"blob", struct.pack(">IIII", *point, 0xFFFFFFFF, 0xFFFF0000)) for name, point in icons.items()]

    def entry(name: str, code: bytes, kind: bytes, value: bytes) -> bytes:
        text = name.encode("utf-16be")
        return (struct.pack(">I", len(text) // 2) + text + code + kind
                + (struct.pack(">I", len(value)) if kind == b"blob" else b"") + value)

    node = struct.pack(">II", 0, len(records)) + b"".join(entry(*record) for record in sorted(records, key=lambda record: (record[0].lower(), record[1])))
    if len(node) > 4096:
        raise RuntimeError("The window's layout is too large")
    data = bytearray(8192 + 8192 + 4)
    data[:36] = struct.pack(">I4sIII16s", 1, b"Bud1", 2048, 2048, 2048, bytes.fromhex("0000100c000000870000200b00000000"))
    data[36:56] = struct.pack(">IIIII", 2, 0, len(records), 1, 4096)  # root node (block number), levels, records, nodes, page size
    free = {width: [1 << width] for width in (*range(6, 11), 12, *range(14, 31))}  # widths 5 and 13 are the two blocks in use
    root = struct.pack(">II", 3, 0) + struct.pack(">256I", 2048 | 11, 32 | 5, 8192 | 13, *([0] * 253))  # block addresses: offset OR width
    root += struct.pack(">IB4sI", 1, 4, b"DSDB", 1)  # the table of contents: one name, which is block 1
    for width in range(32):
        blocks = free.get(width, [])
        root += struct.pack(">I", len(blocks)) + struct.pack(f">{len(blocks)}I", *blocks)
    data[2052:2052 + len(root)] = root  # a block's content starts four bytes into it
    data[8196:8196 + len(node)] = node
    return bytes(data)
