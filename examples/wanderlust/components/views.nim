## Wanderlust — Component Views
##
## Renders travel app components using IsoNim's ui DSL.
## All styling uses Wanderlust design tokens from foundations/tokens.nim.
##
## A component with a ViewModel (components/viewmodels.nim) renders from it:
## the data comes from its signals and every derived value from its memos, so
## the view computes no label or figure of its own, only presentation (colors,
## gradients, layout). A view renders the ViewModel's state when it is built.

import isonim/core/[signals, computation]
import isonim/dsl/ui
import examples/wanderlust/foundations/tokens
import examples/wanderlust/components/viewmodels

# ===========================================================================
# DestinationCard
# ===========================================================================

proc destGradient(dest: Destination): string =
  ## Unique warm gradient per destination based on name hash.
  let h = dest.id mod 6
  case h
  of 0: "linear-gradient(135deg, #E07A5F 0%, #C45A3C 40%, #3D7C8C 100%)"  # terracotta → teal
  of 1: "linear-gradient(135deg, #F2A68B 0%, #D4A654 50%, #2A5A66 100%)"  # peach → gold → teal
  of 2: "linear-gradient(135deg, #D4A654 0%, #E07A5F 50%, #C45A3C 100%)"  # gold → terracotta
  of 3: "linear-gradient(135deg, #5BA3B5 0%, #2A5A66 40%, #1C1917 100%)"  # light teal → dark
  of 4: "linear-gradient(135deg, #F2CC8F 0%, #E07A5F 50%, #3D7C8C 100%)"  # amber → terracotta → teal
  else: "linear-gradient(135deg, #3D7C8C 0%, #5BA3B5 40%, #F2A68B 100%)"  # teal → peach

proc renderDestinationCard*[R, E](r: R; vm: DestinationCardVM): E =
  let dest = vm.destination.val
  let priceAmount = vm.priceAmount.val
  let reviewCountLabel = vm.reviewCountLabel.val
  let saved = dest.isSaved
  let gradient = destGradient(dest)
  ui(r):
    tdiv(width = "260px", min_width = "260px",
         border_radius = radiusLg & "px",
         overflow = "hidden", background_color = colorBgPrimary,
         box_shadow = elevationMd, cursor = "pointer",
         transition = "box-shadow " & durationNormal & " " & easingDefault):

      # Image placeholder (colored gradient based on destination)
      tdiv(height = "160px", position = "relative",
           background = gradient):
        # Destination name overlay
        tdiv(position = "absolute", bottom = "0", left = "0", right = "0",
             padding = space4 & "px " & space4 & "px",
             background = "linear-gradient(transparent, rgba(0,0,0,0.6))"):
          span(font_family = fontFamilyDisplay, font_size = fontSizeXl & "px",
               font_weight = fontWeightBold, color = colorTextInverse,
               line_height = lineHeightTight):
            text dest.name
          tdiv(font_size = fontSizeXs & "px", color = colorTextInverse,
               opacity = "0.8", margin_top = space1 & "px"):
            text dest.country
        # Save heart icon
        tdiv(position = "absolute", top = space3 & "px", right = space3 & "px",
             width = "32px", height = "32px", border_radius = radiusFull & "px",
             background_color = (if saved: colorPrimary else: "rgba(255,255,255,0.8)"),
             display = "flex", align_items = "center", justify_content = "center",
             font_size = "14px", cursor = "pointer"):
          text(if saved: "\xE2\x9D\xA4" else: "\xE2\x99\xA1")

      # Card body
      tdiv(padding = space4 & "px"):
        # Tagline (max 2 lines with ellipsis)
        tdiv(font_size = fontSizeSm & "px", color = colorTextSecondary,
             line_height = lineHeightNormal,
             font_style = "italic",
             overflow = "hidden", text_overflow = "ellipsis",
             display = "-webkit-box"):
          text dest.tagline

        # Tags row
        tdiv(display = "flex", gap = space2 & "px", margin_top = space3 & "px",
             flex_wrap = "wrap"):
          for tag in dest.tags:
            let t = tag
            tdiv(padding = space1 & "px " & space2 & "px",
                 border_radius = radiusFull & "px",
                 background_color = colorSecondarySubtle,
                 font_size = fontSizeXs & "px", color = colorSecondary,
                 font_weight = fontWeightMedium):
              text t

        # Bottom row: rating + price
        tdiv(display = "flex", justify_content = "space-between",
             align_items = "center", margin_top = space3 & "px"):
          # Rating
          tdiv(display = "flex", align_items = "center", gap = space1 & "px"):
            span(font_size = "12px", color = colorAccentDark):
              text "\xE2\x98\x85"
            span(font_size = fontSizeSm & "px", font_weight = fontWeightSemibold,
                 color = colorTextPrimary):
              text $dest.rating
            span(font_size = fontSizeXs & "px", color = colorTextTertiary):
              text reviewCountLabel
          # Price
          tdiv(display = "flex", align_items = "baseline", gap = "2px"):
            span(font_size = fontSizeLg & "px", font_weight = fontWeightBold,
                 color = colorTextPrimary):
              text priceAmount
            span(font_size = fontSizeXs & "px", color = colorTextTertiary):
              text "/night"

# ===========================================================================
# TripCard
# ===========================================================================

proc renderTripCard*[R, E](r: R; vm: TripCardVM): E =
  let trip = vm.trip.val
  let statusColor = case trip.status
    of tsPlanning: colorAccent
    of tsUpcoming: colorSecondary
    of tsActive: colorPrimary
    of tsCompleted: colorSuccess
    of tsCancelled: colorNeutral400

  let statusLabel = vm.statusLabel.val
  let budgetPct = vm.budgetPercent.val

  ui(r):
    tdiv(width = "320px", border_radius = radiusLg & "px",
         overflow = "hidden", background_color = colorBgPrimary,
         box_shadow = elevationSm, border = "1px solid " & colorNeutral200):

      # Header with status-colored gradient
      let tripGrad = case trip.status
        of tsPlanning: "linear-gradient(135deg, " & colorAccentDark & ", " & colorAccent & ")"
        of tsUpcoming: "linear-gradient(135deg, " & colorSecondaryDark & ", " & colorSecondary & ")"
        of tsActive: "linear-gradient(135deg, " & colorPrimaryDark & ", " & colorPrimary & ")"
        of tsCompleted: "linear-gradient(135deg, #166534, " & colorSuccess & ")"
        of tsCancelled: "linear-gradient(135deg, " & colorNeutral700 & ", " & colorNeutral500 & ")"
      tdiv(height = "80px", position = "relative",
           background = tripGrad):
        tdiv(position = "absolute", bottom = space3 & "px", left = space4 & "px"):
          span(font_family = fontFamilyDisplay, font_size = fontSizeLg & "px",
               font_weight = fontWeightBold, color = colorTextInverse):
            text trip.name
        # Status badge
        tdiv(position = "absolute", top = space3 & "px", right = space3 & "px",
             padding = space1 & "px " & space2 & "px",
             border_radius = radiusFull & "px",
             background_color = statusColor, font_size = fontSizeXs & "px",
             font_weight = fontWeightSemibold, color = colorTextInverse):
          text statusLabel

      # Body
      tdiv(padding = space4 & "px", display = "flex",
           flex_direction = "column", gap = space3 & "px"):
        # Destination + dates
        tdiv:
          span(font_size = fontSizeSm & "px", color = colorTextSecondary):
            text trip.destination
          tdiv(font_size = fontSizeXs & "px", color = colorTextTertiary,
               margin_top = space1 & "px"):
            text trip.startDate & " \xE2\x86\x92 " & trip.endDate

        # Budget progress bar
        tdiv(display = "flex", flex_direction = "column", gap = space1 & "px"):
          tdiv(display = "flex", justify_content = "space-between",
               font_size = fontSizeXs & "px"):
            span(color = colorTextSecondary):
              text "Budget"
            span(color = colorTextTertiary):
              text "$" & $trip.spentBudget & " / $" & $trip.totalBudget
          tdiv(height = "6px", background_color = colorNeutral200,
               border_radius = "3px", overflow = "hidden"):
            tdiv(height = "100%", border_radius = "3px",
                 background_color = statusColor,
                 width = $budgetPct & "%")

        # Footer: travelers count
        tdiv(display = "flex", align_items = "center", gap = space2 & "px"):
          tdiv(display = "flex"):
            for i in 0 ..< trip.travelerCount:
              tdiv(width = "24px", height = "24px", border_radius = "12px",
                   background_color = colorNeutral300,
                   border = "2px solid " & colorBgPrimary,
                   margin_left = (if i > 0: "-8px" else: "0"))
          span(font_size = fontSizeXs & "px", color = colorTextTertiary):
            text $trip.travelerCount & " traveler" & (if trip.travelerCount > 1: "s" else: "")

# ===========================================================================
# ActivityItem
# ===========================================================================

proc renderActivityItem*[R, E](r: R; vm: ActivityItemVM): E =
  let act = vm.activity.val
  let catColor = case act.category
    of "Sightseeing": colorSecondary
    of "Food": colorPrimary
    of "Rest": colorAccentDark
    of "Transport": colorNeutral500
    else: colorNeutral400

  let catIcon = vm.categoryIcon.val

  ui(r):
    tdiv(display = "flex", gap = space3 & "px", padding = space3 & "px " & space4 & "px",
         background_color = colorBgPrimary, border_radius = radiusMd & "px",
         border = "1px solid " & colorNeutral200):

      # Time column
      tdiv(display = "flex", flex_direction = "column", align_items = "center",
           min_width = "48px"):
        span(font_size = fontSizeSm & "px", font_weight = fontWeightSemibold,
             color = colorTextPrimary):
          text act.time
        span(font_size = fontSizeXs & "px", color = colorTextTertiary):
          text act.duration

      # Category dot + line
      tdiv(display = "flex", flex_direction = "column", align_items = "center",
           gap = "2px", padding_top = "4px"):
        tdiv(width = "10px", height = "10px", border_radius = "5px",
             background_color = catColor)
        tdiv(width = "2px", flex = "1", min_height = "20px",
             background_color = colorNeutral200)

      # Content
      tdiv(flex = "1", display = "flex", flex_direction = "column",
           gap = space1 & "px"):
        tdiv(display = "flex", align_items = "center", gap = space2 & "px"):
          span(font_size = "14px"):
            text catIcon
          span(font_size = fontSizeMd & "px", font_weight = fontWeightMedium,
               color = colorTextPrimary):
            text act.name
        span(font_size = fontSizeSm & "px", color = colorTextSecondary):
          text act.location
        if act.notes.len > 0:
          span(font_size = fontSizeXs & "px", color = colorTextTertiary,
               font_style = "italic"):
            text act.notes
        # Price + booked status
        tdiv(display = "flex", align_items = "center", gap = space2 & "px",
             margin_top = space1 & "px"):
          if act.price > 0:
            span(font_size = fontSizeSm & "px", font_weight = fontWeightSemibold,
                 color = colorTextPrimary):
              text "$" & $act.price
          if act.isBooked:
            tdiv(padding = "2px 6px", border_radius = radiusFull & "px",
                 background_color = colorSuccess, font_size = fontSizeXs & "px",
                 color = colorTextInverse, font_weight = fontWeightMedium,
                 opacity = "0.9"):
              text "\xE2\x9C\x93 Booked"

# ===========================================================================
# ReviewCard
# ===========================================================================

proc renderReviewCard*[R, E](r: R; vm: ReviewCardVM): E =
  let rev = vm.review.val
  let fullStars = vm.filledStars.val
  ui(r):
    tdiv(padding = space4 & "px", background_color = colorBgPrimary,
         border_radius = radiusMd & "px",
         border = "1px solid " & colorNeutral200):
      # Author row
      tdiv(display = "flex", align_items = "center", gap = space3 & "px"):
        tdiv(width = "36px", height = "36px", border_radius = "18px",
             background_color = colorSecondarySubtle,
             display = "flex", align_items = "center", justify_content = "center",
             font_size = fontSizeSm & "px", font_weight = fontWeightBold,
             color = colorSecondary):
          text $rev.authorName[0]
        tdiv(flex = "1"):
          span(font_size = fontSizeSm & "px", font_weight = fontWeightSemibold,
               color = colorTextPrimary):
            text rev.authorName
          tdiv(font_size = fontSizeXs & "px", color = colorTextTertiary):
            text rev.date
        # Stars
        tdiv(display = "flex", gap = "1px"):
          for i in 1..5:
            span(font_size = "12px",
                 color = (if i <= fullStars: colorAccentDark else: colorNeutral300)):
              text "\xE2\x98\x85"

      # Review text
      tdiv(margin_top = space3 & "px", font_size = fontSizeSm & "px",
           color = colorTextSecondary, line_height = lineHeightRelaxed):
        text rev.text

      # Helpful count
      tdiv(display = "flex", align_items = "center", gap = space2 & "px",
           margin_top = space3 & "px"):
        tdiv(padding = space1 & "px " & space2 & "px",
             border_radius = radiusSm & "px", border = "1px solid " & colorNeutral200,
             font_size = fontSizeXs & "px", color = colorTextTertiary,
             cursor = "pointer"):
          text "\xF0\x9F\x91\x8D " & $rev.helpfulCount & " helpful"

# ===========================================================================
# SearchBar
# ===========================================================================

proc renderSearchBar*[R, E](r: R; vm: SearchBarVM): E =
  ## The suggestions dropdown shows while the ViewModel says it is open
  ## (`hasSuggestions`: the bar is active and has suggestions).
  let query = vm.query.val
  let hasQuery = vm.hasQuery.val
  let showSuggestions = vm.hasSuggestions.val
  let suggestions = vm.suggestions.val
  ui(r):
    tdiv(display = "flex", flex_direction = "column", width = "100%",
         position = "relative"):
      # Search input row
      tdiv(display = "flex", align_items = "center", gap = space3 & "px",
           height = "48px", padding = "0 " & space4 & "px",
           background_color = colorBgPrimary, border_radius = radiusLg & "px",
           border = "2px solid " & (if hasQuery: colorSecondary else: colorNeutral200),
           box_shadow = (if hasQuery: elevationMd else: elevationSm)):
        span(font_size = "18px", color = colorNeutral400):
          text "\xF0\x9F\x94\x8D"
        tdiv(flex = "1", font_size = fontSizeMd & "px",
             color = (if hasQuery: colorTextPrimary else: colorTextTertiary)):
          text(if hasQuery: query else: "Where do you want to go?")
        if hasQuery:
          tdiv(width = "24px", height = "24px", border_radius = "12px",
               background_color = colorNeutral200,
               display = "flex", align_items = "center", justify_content = "center",
               font_size = "12px", color = colorTextSecondary, cursor = "pointer"):
            text "\xC3\x97"

      # Suggestions dropdown
      if showSuggestions:
        tdiv(position = "absolute", top = "52px", left = "0", right = "0",
             background_color = colorBgPrimary, border_radius = radiusMd & "px",
             box_shadow = elevationLg, border = "1px solid " & colorNeutral200,
             overflow = "hidden", z_index = "100"):
          for s in suggestions:
            let sug = s
            tdiv(padding = space3 & "px " & space4 & "px",
                 font_size = fontSizeSm & "px", color = colorTextSecondary,
                 cursor = "pointer"):
              text sug

# ===========================================================================
# Profile
# ===========================================================================

proc renderProfile*[R, E](r: R; vm: ProfileVM): E =
  ## A traveler's profile: the avatar (the image, or else the name's
  ## initial) and the name, the three counts, the saved destinations and the
  ## past trips, each list with a line in place of an empty one.
  let name = vm.name.val
  let avatarUrl = vm.avatarUrl.val
  let initial = vm.initial.val
  let tripsLabel = vm.tripsLabel.val
  let countriesLabel = vm.countriesLabel.val
  let savedLabel = vm.savedLabel.val
  let saved = vm.savedDestinations.val
  let past = vm.pastTrips.val
  ui(r):
    tdiv(display = "flex", flex_direction = "column", gap = space4 & "px",
         padding = space5 & "px", background_color = colorBgPrimary,
         border_radius = radiusLg & "px", box_shadow = elevationSm):

      # Avatar and name
      tdiv(display = "flex", align_items = "center", gap = space4 & "px"):
        if avatarUrl.len > 0:
          img(src = avatarUrl, alt = name, width = "64px", height = "64px",
              border_radius = "32px")
        else:
          tdiv(width = "64px", height = "64px", border_radius = "32px",
               background_color = colorPrimarySubtle,
               display = "flex", align_items = "center",
               justify_content = "center",
               font_family = fontFamilyDisplay, font_size = fontSizeXl & "px",
               font_weight = fontWeightBold, color = colorPrimary):
            text initial
        span(font_family = fontFamilyDisplay, font_size = fontSizeXl & "px",
             font_weight = fontWeightBold, color = colorTextPrimary):
          text name

      # Counts
      tdiv(display = "flex", gap = space3 & "px", flex_wrap = "wrap"):
        for label in [tripsLabel, countriesLabel, savedLabel]:
          let l = label
          tdiv(flex = "1", padding = space3 & "px",
               background_color = colorBgSecondary,
               border_radius = radiusMd & "px", text_align = "center",
               font_size = fontSizeSm & "px", font_weight = fontWeightSemibold,
               color = colorTextPrimary):
            text l

      # Saved destinations
      tdiv(display = "flex", flex_direction = "column", gap = space2 & "px"):
        span(font_family = fontFamilyDisplay, font_size = fontSizeLg & "px",
             font_weight = fontWeightBold, color = colorTextPrimary):
          text "Saved destinations"
        if saved.len == 0:
          span(font_size = fontSizeSm & "px", color = colorTextTertiary):
            text "Nothing saved yet"
        for dest in saved:
          let d = dest
          tdiv(display = "flex", justify_content = "space-between",
               align_items = "baseline", padding = space2 & "px 0",
               border_bottom = "1px solid " & colorNeutral200):
            span(font_size = fontSizeMd & "px", font_weight = fontWeightMedium,
                 color = colorTextPrimary):
              text d.name
            span(font_size = fontSizeSm & "px", color = colorTextSecondary):
              text d.country

      # Past trips
      tdiv(display = "flex", flex_direction = "column", gap = space2 & "px"):
        span(font_family = fontFamilyDisplay, font_size = fontSizeLg & "px",
             font_weight = fontWeightBold, color = colorTextPrimary):
          text "Past trips"
        if past.len == 0:
          span(font_size = fontSizeSm & "px", color = colorTextTertiary):
            text "No past trips yet"
        for trip in past:
          let t = trip
          tdiv(display = "flex", flex_direction = "column", gap = "2px",
               padding = space2 & "px 0",
               border_bottom = "1px solid " & colorNeutral200):
            span(font_size = fontSizeMd & "px", font_weight = fontWeightMedium,
                 color = colorTextPrimary):
              text t.name
            span(font_size = fontSizeSm & "px", color = colorTextSecondary):
              text t.destination
            span(font_size = fontSizeXs & "px", color = colorTextTertiary):
              text t.startDate & " \xE2\x86\x92 " & t.endDate

# ===========================================================================
# FilterChip
# ===========================================================================

proc renderFilterChip*[R, E](r: R; label: string; selected: bool): E =
  ui(r):
    tdiv(padding = space2 & "px " & space3 & "px",
         border_radius = radiusFull & "px",
         background_color = (if selected: colorSecondary else: colorBgPrimary),
         color = (if selected: colorTextInverse else: colorTextSecondary),
         border = "1px solid " & (if selected: colorSecondary else: colorNeutral300),
         font_size = fontSizeSm & "px", font_weight = fontWeightMedium,
         cursor = "pointer",
         transition = "all " & durationFast & " " & easingDefault):
      text label

# ===========================================================================
# WeatherBadge
# ===========================================================================

proc renderWeatherBadge*[R, E](r: R; weather: WeatherInfo): E =
  ui(r):
    tdiv(display = "flex", align_items = "center", gap = space1 & "px",
         padding = space1 & "px " & space2 & "px",
         border_radius = radiusMd & "px",
         background_color = colorAccentSubtle):
      span(font_size = "14px"):
        text weather.icon
      span(font_size = fontSizeSm & "px", font_weight = fontWeightMedium,
           color = colorTextPrimary):
        text $weather.temp & "\xC2\xB0"
