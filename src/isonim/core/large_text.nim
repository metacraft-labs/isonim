## isonim/core/large_text.nim
##
## Appending, replacing and joining text of any length, on every backend.
##
## Up to Nim 2.2.4 the JS code generator compiles `res.add part` to
## `res.push.apply(res, part)`: one argument per byte. Later compilers append
## in a loop (seen with 2.2.10), so this module can go once every build uses
## one of those. An engine refuses a call with too many arguments ("Maximum
## call stack size exceeded" in V8, from about 120,000, in a worker from
## fewer), and a rendered page, a project document or a source file reaches
## that easily. `strutils.replace`, `join`, `%` and `&=` append the same way.
## `&` does not: it compiles to `Array.concat`.
##
## Use these wherever the length of a part is not known to be small. On a
## native backend they are the plain `add`, `replace` and `join`.

import std/strutils

when defined(js):
  proc appendSliced(res, part: string) =
    ## Appends `part` to `res`. A string is an array of bytes on this backend
    ## and is passed by reference, so `res` is the caller's. It is not a `var`
    ## parameter because its address would be taken, and every use of the
    ## caller's variable would go through a one-element array.
    ##
    ## The arguments of a call live on the stack, so the limit is lower the
    ## deeper the caller is, and lower in a worker than on the page. 4096 fit
    ## anywhere.
    ##
    ## The length is read once, so that `res` may be `part` itself.
    let size = part.len
    {.emit: ["""
    if (""", size, """ <= 4096) """, res, """.push.apply(""", res, ", ", part, """);
    else for (var at = 0; at < """, size, """; at += 4096)
      """, res, """.push.apply(""", res, ", ", part, """.slice(at, Math.min(at + 4096, """, size, """)));
    """].}

  template addLarge*(res: var string; part: string) =
    ## `res.add part`, for a part of any length.
    when nimvm:
      res.add part # evaluated by the compiler, where there is no JS to emit
    else:
      appendSliced(res, part)

  proc replaceLarge*(text, sub, by: string): string =
    ## `text.replace(sub, by)`, for text and replacements of any length.
    if sub.len == 0:
      return text
    var at = 0
    while true:
      let found = text.find(sub, at)
      if found < 0:
        break
      result.addLarge text[at ..< found]
      result.addLarge by
      at = found + sub.len
    result.addLarge text[at .. ^1]
  proc joinLarge*(parts: openArray[string]; sep = ""): string =
    ## `parts.join(sep)`, for parts of any length.
    for i, part in parts:
      if i > 0: result.addLarge sep
      result.addLarge part
else:
  template addLarge*(res: var string; part: string) =
    ## `res.add part`, for a part of any length.
    res.add part

  template replaceLarge*(text, sub, by: string): string =
    ## `text.replace(sub, by)`, for text and replacements of any length.
    strutils.replace(text, sub, by)

  template joinLarge*(parts: openArray[string]; sep = ""): string =
    ## `parts.join(sep)`, for parts of any length.
    strutils.join(parts, sep)

template addLarge*[T: not string](res: var string; part: T) =
  ## `res.add part`, for what else a string takes: a `cstring`, a `char`, or a
  ## type with an `add` of its own.
  mixin add
  res.add part
