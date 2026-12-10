## Shared palette for the editor's sidebar and assistant surfaces.
## Backed by CSS custom properties so the editor's themes (Gold Dark, the
## default, and Warm Light) switch seamlessly in real time.
const
  bgSurface* = "var(--isonim-bg-surface, #F2EFE9)"
  bgSidebar* = "var(--isonim-bg-sidebar, #FAF8F4)"
  bgInput* = "var(--isonim-bg-input, #FFFFFF)"
  border* = "var(--isonim-border, #E5E0D7)"
  borderFaint* = "var(--isonim-border-faint, #ECE8E1)"
  textPrimary* = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary* = "var(--isonim-text-secondary, #4A4742)"
  textDim* = "var(--isonim-text-dim, #8D887E)"
  textBody* = "var(--isonim-text-body, #2B2926)"
  textError* = "var(--isonim-error, #BE302A)"
  errorAccent* = "var(--isonim-error, #BE302A)"
  accent* = "var(--isonim-accent, #775403)"
  gold* = "var(--isonim-warn, #995C00)"
  green* = "var(--isonim-ok, #1F7738)"
