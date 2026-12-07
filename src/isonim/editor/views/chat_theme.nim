## Shared palette for the editor's sidebar and assistant surfaces.
## Backed by CSS custom properties so CodeTracer-inspired Light (default) and
## IsoNim Studio Dark switch seamlessly in real time.
const
  bgSurface* = "var(--isonim-bg-surface, #E4E2DF)"
  bgSidebar* = "var(--isonim-bg-sidebar, #EFEEEC)"
  bgInput* = "var(--isonim-bg-input, #FFFFFF)"
  border* = "var(--isonim-border, #D9D6D1)"
  borderFaint* = "var(--isonim-border-faint, #E4E2DF)"
  textPrimary* = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary* = "var(--isonim-text-secondary, #4D4B48)"
  textDim* = "var(--isonim-text-dim, #6A6864)"
  textBody* = "var(--isonim-text-body, #262523)"
  textError* = "var(--isonim-error, #B91C1C)"
  errorAccent* = "var(--isonim-error, #B91C1C)"
  accent* = "var(--isonim-accent, #4F46E5)"
  gold* = "var(--isonim-warn, #9A3412)"
  green* = "var(--isonim-ok, #166534)"
