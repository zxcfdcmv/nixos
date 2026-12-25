import sys

bin_path, font_path, out_path = sys.argv[1:4]
data = bytearray(open(bin_path, "rb").read())
offset = 2389877
size = 361676
font = open(font_path, "rb").read()
region = bytes(data[offset:offset + size])
if region[:4] != b"\x00\x01\x00\x00" or "Ubuntu Light".encode("utf-16-be") not in region:
    sys.exit("Ubuntu Light font not found at expected offset")
if len(font) > size:
    sys.exit(f"CJK font too large: {len(font)} > {size}")
data[offset:offset + size] = font + b"\x00" * (size - len(font))
open(out_path, "wb").write(data)
