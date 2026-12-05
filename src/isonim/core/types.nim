## isonim/core/types.nim
##
## Core type definitions: `Accessor[T]`, `Setter[T]`, `ComputationState` enum.
## These are the foundational types used throughout the reactive system.
##
## Port of SolidJS signal.ts type definitions.

type
  ComputationState* = enum
    ## Whether a computation is up to date, as the flush sees it.
    csClean = 0    ## No pending updates
    csStale = 1    ## Definitely needs re-execution
    csPending = 2  ## May need update (ancestor changed)

  Accessor*[T] = proc(): T {.closure.}
    ## A read of a reactive value; tracked when it reads a signal or a memo.
  Setter*[T] = proc(value: T) {.closure.}
    ## A write of a reactive value.
  EqualityFn*[T] = proc(prev, next: T): bool
    ## A comparator: true when `next` equals `prev`, so the write or the
    ## new value of a memo does not notify the readers.

type
  NotReadyError* = object of CatchableError
    ## Raised by a read that needs a value that has not arrived yet (an
    ## async value read with `read` while it is loading). It is a wait, not
    ## a failure: a loading boundary above the read (`core/loading`) shows
    ## its fallback for it, and the other error handlers (`onError`, an
    ## effect's error arm, an error boundary) pass it on to the handlers
    ## above them. With no loading boundary above the read it is an
    ## ordinary unhandled error, so a read that needs a value cannot pass
    ## unnoticed where nothing would show a fallback.
    waiting*: proc(): bool
      ## A tracked check that is true while the read would still wait, or
      ## nil. A loading boundary whose body raised the wait while it was
      ## being built calls it from a computation, so it builds the body
      ## again once the value is no longer loading.

const isonimDiagnostics* {.booldefine.} = not defined(release)
  ## Whether the build has the development diagnostics (`core/diagnostics`):
  ## by default every build that does not define `release` (`-d:danger`
  ## defines it too). `-d:isonimDiagnostics=false` turns them off in a debug
  ## build, and `-d:isonimDiagnostics` turns them on in a release build.
  ## Without them every check is compiled out.
