## Constant-time comparison of secrets.
##
## A credential check that returns at the first differing byte answers faster
## the more leading bytes of a guess are right, and an attacker who can time
## many attempts can recover the secret one byte at a time. `constantTimeEquals`
## inspects every byte of equal-length inputs before it answers, so its running
## time depends only on the length of the inputs, never on where they differ.
## See https://codahale.com/a-lesson-in-timing-attacks/ for the attack.
##
## The length is not secret: every credential compared here has a fixed,
## public length (a hex encoding of a fixed number of random bytes), so a
## length mismatch is answered at once. The module uses only `string`
## indexing and integer operations and compiles for the C and JS backends.

proc constantTimeEquals*(a, b: string): bool =
  ## Whether `a` and `b` are equal, without an early exit on the first
  ## difference. Two empty strings are equal; callers that require a
  ## non-empty credential check its length themselves.
  if a.len != b.len:
    return false
  var diff = 0
  for i in 0 ..< a.len:
    diff = diff or (ord(a[i]) xor ord(b[i]))
  diff == 0
