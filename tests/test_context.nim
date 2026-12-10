## Context: `createContext`, `provide` and `useContext` across owners.

import unittest
import isonim/core/[owner, context]

suite "Context":
  test "createContext and useContext with default":
    createRoot do (dispose: proc()):
      let theme = createContext("light")
      check useContext(theme) == "light"

  test "provide overrides default":
    createRoot do (dispose: proc()):
      let theme = createContext("light")
      provide(theme, "dark")
      check useContext(theme) == "dark"

  test "nested provider overrides outer":
    createRoot do (dispose: proc()):
      let theme = createContext("light")
      provide(theme, "outer")
      check useContext(theme) == "outer"
      createRoot do (dispose: proc()):
        provide(theme, "inner")
        check useContext(theme) == "inner"
      # Back in outer scope
      check useContext(theme) == "outer"

  test "child inherits parent context":
    createRoot do (dispose: proc()):
      let lang = createContext("en")
      provide(lang, "fr")
      createRoot do (dispose: proc()):
        # No provide here -- should inherit parent
        check useContext(lang) == "fr"

  test "two contexts provided on one owner keep their own values":
    createRoot do (dispose: proc()):
      let theme = createContext("light")
      let lang = createContext("en")
      provide(theme, "dark")
      provide(lang, "fr")
      check useContext(theme) == "dark"
      check useContext(lang) == "fr"
