## Message keys: the 64-bit identity of a message in every catalog and
## provider, derived from a literal's text and context, from a plural
## literal's forms, or from a typed ID.
##
## The key is the first eight bytes of SHA-256, read as a big-endian
## unsigned integer, over the UTF-8 bytes of a domain-separated string:
##
## - a literal:        "l10n-msg-1" 0 "lit" 0 ctx 0 text
## - a typed ID:       "l10n-msg-1" 0 "id" 0 id
## - a plural literal: "l10n-msg-1" 0 "tn" 0 ctx 0 count 0 singular 0 plural
##
## `text`, `singular` and `plural` are Unicode-normalised to NFC with each
## CR LF turned into LF; nothing else is normalised (the context and the
## count name are hashed as written). The catalog spelling is `t-` and the
## key in lower-case Crockford base 32, 13 digits, most significant first;
## the first digit is 0 to f. Everything here runs in the Nim VM, where keys
## are derived, and on the C and JS backends; the key is computed from the
## digest bytes, never through a JavaScript number.

import std/strutils
import ./sha256, ./unicode/nfc

type
  MsgId* = distinct uint64
    ## A message key. Not a string and not a number: nothing prints it as
    ## text by accident.

  KeyBytes* = array[8, uint8]   ## a key, big-endian

const
  keyDomain = "l10n-msg-1"
  crockford = "0123456789abcdefghjkmnpqrstvwxyz"

proc `==`*(a, b: MsgId): bool {.borrow.}

proc normalizeText*(text: string): string =
  ## NFC, with each CR LF turned into LF.
  toNfc(text.replace("\r\n", "\n"))

proc digestKey(parts: openArray[string]): KeyBytes =
  var s = keyDomain
  for p in parts:
    s.add '\0'
    s.add p
  let d = sha256(s)
  for i in 0 ..< 8: result[i] = d[i]

proc literalKeyBytes*(ctx, text: string): KeyBytes =
  digestKey(["lit", ctx, normalizeText(text)])

proc idKeyBytes*(id: string): KeyBytes =
  digestKey(["id", id])

proc pluralKeyBytes*(ctx, count, singular, plural: string): KeyBytes =
  digestKey(["tn", ctx, count, normalizeText(singular), normalizeText(plural)])

proc toMsgId*(k: KeyBytes): MsgId =
  var v = 0'u64
  for b in k: v = (v shl 8) or uint64(b)
  MsgId(v)

proc keyHex*(k: KeyBytes): string =
  ## The key as 16 lower-case hex digits.
  const hexChars = "0123456789abcdef"
  for b in k:
    result.add hexChars[int(b shr 4)]
    result.add hexChars[int(b and 0x0f)]

proc parseKeyHex*(s: string): KeyBytes =
  doAssert s.len == 16, "a key is 16 hex digits: " & s
  for i in 0 ..< 8: result[i] = uint8(parseHexInt(s[2*i .. 2*i + 1]))

proc spelling*(k: KeyBytes): string =
  ## `t-` and 13 Crockford base-32 digits: 65 bits, the top one zero, so the
  ## first digit carries the key's top 4 bits.
  result = "t-"
  for d in 0 ..< 13:
    # Digit d covers bits [64 - 5*(13-d) + 5 .. ) of a 65-bit number whose
    # top bit is 0; read 5 bits starting at bit position (from the top of
    # the 64-bit key) 5*d - 1, where position -1 is the implicit zero.
    var v = 0
    for b in 0 ..< 5:
      let pos = 5 * d - 1 + b        # 0 = the key's most significant bit
      v = v shl 1
      if pos >= 0:
        let bit = (k[pos div 8] shr (7 - pos mod 8)) and 1
        v = v or int(bit)
    result.add crockford[v]

proc literalKey*(ctx, text: string): MsgId = toMsgId(literalKeyBytes(ctx, text))
proc idKey*(id: string): MsgId = toMsgId(idKeyBytes(id))
proc pluralKey*(ctx, count, singular, plural: string): MsgId =
  toMsgId(pluralKeyBytes(ctx, count, singular, plural))
