## Wanderlust — the Pages / Trip Planner story as a document.
##
## The web page preview shows a page story as a document in its iframe
## (`documentHtml`). Without one it falls back to the story's title and summary
## line. This module writes the planner's document from the same mock data the
## Day View page uses, so the preview shows the itinerary builder and the budget
## summary a user would see.
##
## The document is self-contained HTML: no scripts, no external resources. It
## is written with the `ui:` DSL in its string mode, which renders markup and
## escapes text and attribute values. Outside a hydratable render (the editor
## preview is not one) it carries no hydration keys, so the document is plain
## HTML.

import isonim/dsl/ui
import isonim/ssr/escape
import examples/wanderlust/components/viewmodels
import examples/wanderlust/mock_data

const plannerStyles = "\n" & """
body { margin: 0; padding: 24px; background: #F8FAFC; color: #111827;
  font: 14px/1.5 system-ui, sans-serif; }
h1 { margin: 0; font-size: 24px; }
h2 { margin: 0 0 12px; font-size: 16px; }
.meta { margin: 4px 0 20px; color: #4B5563; }
.planner { display: flex; gap: 24px; align-items: flex-start; }
.itinerary { flex: 2; background: #FFFFFF; border: 1px solid #E2E8F0;
  border-radius: 8px; padding: 16px; }
.budget { flex: 1; background: #FFFFFF; border: 1px solid #E2E8F0;
  border-radius: 8px; padding: 16px; }
ol { margin: 0; padding: 0; list-style: none; }
.slot { display: grid; grid-template-columns: 56px 1fr 1fr 80px 64px;
  gap: 8px; padding: 8px 0; border-top: 1px solid #F1F5F9; }
.state { color: #4B5563; }
.price { text-align: right; font-variant-numeric: tabular-nums; }
dl { display: grid; grid-template-columns: 1fr auto; gap: 8px 16px; margin: 0; }
dd { margin: 0; text-align: right; font-variant-numeric: tabular-nums; }
"""
  ## The document's stylesheet, inserted as it is (`raw`): a constant, not
  ## data. It starts on the line after `<style>`.

proc tripPlannerDocument*(): string =
  ## The planner for the active trip: the day's itinerary builder (its slots,
  ## booked or still to book, with prices) and the budget summary (the trip's
  ## budget, what is spent, what remains, and the day's total).
  let trip = activeTrip()
  let activities = moroccoDay3Activities()
  let dayTotal = activities.totalCostOf
  let remaining = trip.totalBudget - trip.spentBudget
  let summary = trip.destination & " - " & trip.startDate & " to " &
    trip.endDate & " - " & $trip.travelerCount & " travelers"
  let page = ui:
    html(lang = "en"):
      head:
        meta(charset = "utf-8")
        title: text "Trip Planner"
        style: raw plannerStyles
      body:
        header:
          h1: text trip.name
          p(class = "meta"): text summary
        main(class = "planner"):
          section(class = "itinerary", `aria-label` = "Itinerary builder"):
            h2: text "Itinerary builder"
            p: text "Day 3 of " & $trip.dayCount
            ol:
              for activity in activities:
                li(class = "slot"):
                  span(class = "time"): text activity.time
                  span(class = "name"): text activity.name
                  span(class = "where"): text activity.location
                  span(class = "state"):
                    text(if activity.isBooked: "Booked" else: "To book")
                  span(class = "price"): text "$" & $activity.price
          section(class = "budget", `aria-label` = "Budget summary"):
            h2: text "Budget summary"
            dl:
              dt: text "Trip budget"
              dd: text "$" & $trip.totalBudget
              dt: text "Spent so far"
              dd: text "$" & $trip.spentBudget
              dt: text "Remaining"
              dd: text "$" & $remaining
              dt: text "Day 3 total"
              dd: text "$" & $dayTotal
  "<!doctype html>" & page & "\n"
