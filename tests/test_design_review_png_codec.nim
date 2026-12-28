## test_design_review_png_codec — `decodePng32` on files whose size and data do
## not agree. Every refusal is a `PngDecodeError`.
##
## falsifying_mutation: compare `raw.len` with `height * (stride + 1)` — "a size
##   its data does not have" fails.
## negative_control: "a picture round-trips".

import std/unittest
import isonim/editor/design_review/png_codec

proc withSize(file: seq[byte]; width, height: int64): seq[byte] =
  ## `file` with another size in its header, the first chunk of the file.
  result = file
  for i in 0 .. 3:
    result[16 + i] = byte((width shr (24 - 8 * i)) and 0xFF)
    result[20 + i] = byte((height shr (24 - 8 * i)) and 0xFF)

suite "design review PNG codec":
  let picture = PngImage(width: 2, height: 3, pixels: @[
    1'u8, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24])
  let file = encodePng32(picture)

  test "a picture round-trips":
    let back = decodePng32(file)
    check back.width == 2 and back.height == 3
    check back.pixels == picture.pixels

  test "a size its data does not have is refused":
    for (w, h) in [(3'i64, 3'i64), (2'i64, 2'i64), (2'i64, 4'i64), (0'i64, 3'i64), (2'i64, 0'i64),
                   (0'i64, 27'i64), (0xFFFFFFFF'i64, 0xFFFFFFFF'i64), (0x7FFFFFFF'i64, 0x7FFFFFFF'i64),
                   (0xC0000000'i64, 0x80000000'i64), (0xFFFFFFFF'i64, 1'i64), (1'i64, 0xFFFFFFFF'i64)]:
      checkpoint($w & "x" & $h)
      expect PngDecodeError: discard decodePng32(withSize(file, w, h))
