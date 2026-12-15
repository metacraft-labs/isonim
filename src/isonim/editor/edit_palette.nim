## Edit Blue: the accent of Edit mode's on-canvas chrome (selection and
## hover outlines, resize / margin / padding / spacing handles, layout
## guides, the selection breadcrumb, vector handles). The editor's own
## chrome keeps the theme's gold accent; Edit Blue marks what Edit mode
## draws over the page, so it reads the same on any page, light or dark,
## and in either editor theme.
##
## One scale built from 500 = #4599FF (hue 213°, full saturation), lighter
## steps by raising lightness, darker by lowering it. Contrast:
##   500 #4599FF  6.3:1 on #161616, 2.9:1 on white  -> outlines (2px + halo)
##   700 #0061D6  5.7:1 on white, white text 5.7:1  -> margin bars, chips
##   300 #8ABFFF  9.5:1 on #161616 (600 edge on white) -> padding bars
##
## The page preview is its own document and cannot read the editor's CSS
## variables, so `editPaletteCssVars` is written into both: the editor page
## (browser.nim) and the preview bridge (component_edit.nim). Canvas
## painters (fabric) take the hex constants.

const
  editBlue50* = "#EDF5FF"
  editBlue100* = "#DBEBFF"
  editBlue200* = "#B8D8FF"
  editBlue300* = "#8ABFFF"
  editBlue400* = "#66ABFF"
  editBlue500* = "#4599FF"
  editBlue600* = "#0A79FF"
  editBlue700* = "#0061D6"
  editBlue800* = "#004CA8"
  editBlue900* = "#093871"
  ## 500 as r, g, b for translucent uses: `rgba(` & editBlue500Rgb & `, .22)`.
  editBlue500Rgb* = "69, 153, 255"

  editPaletteCssVars* =
    "--isonim-edit-50: " & editBlue50 & "; " &
    "--isonim-edit-100: " & editBlue100 & "; " &
    "--isonim-edit-200: " & editBlue200 & "; " &
    "--isonim-edit-300: " & editBlue300 & "; " &
    "--isonim-edit-400: " & editBlue400 & "; " &
    "--isonim-edit-500: " & editBlue500 & "; " &
    "--isonim-edit-600: " & editBlue600 & "; " &
    "--isonim-edit-700: " & editBlue700 & "; " &
    "--isonim-edit-800: " & editBlue800 & "; " &
    "--isonim-edit-900: " & editBlue900 & "; " &
    "--isonim-edit-500-rgb: " & editBlue500Rgb & ";"
