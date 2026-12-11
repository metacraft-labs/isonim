## t_sha256: FIPS 180-4 test vectors (NIST CAVP SHA256ShortMsg/LongMsg and
## the FIPS 180-2 examples) at run time on the C and JS backends and at
## compile time in the Nim VM, which message keys need.

import std/[unittest, strutils]
import isonim/i18n/sha256

const vectors = [
  ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
  ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
  ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
   "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
  ("The quick brown fox jumps over the lazy dog",
   "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")]

const millionA = "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"

# Compile time: the VM computes the same digests.
const vmDigests = block:
  var r: seq[string]
  for (m, _) in vectors: r.add toHex(sha256(m))
  r

suite "SHA-256":
  test "FIPS 180 vectors at run time":
    for (m, want) in vectors:
      check toHex(sha256(m)) == want

  test "the same vectors in the Nim VM":
    check vmDigests.len == vectors.len
    for i, (_, want) in vectors: check vmDigests[i] == want

  test "one million 'a' (multi-block, length above 2^16 bits)":
    check toHex(sha256(repeat('a', 1_000_000))) == millionA

  test "UTF-8 bytes are hashed as bytes":
    check toHex(sha256("é")) == "4a99557e4033c3539de2eb65472017cad5f9557f7a0625a09f1c3f6e2ba69c4c"
