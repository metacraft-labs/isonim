## Tests for the Wanderlust example project (`examples/wanderlust`).
##
## The editor tests compile only the example's storyboard and its trip
## planner document. Its component, page and flow-preview views are generic
## over the renderer, so nothing instantiated them until this file did: a
## framework change that broke them went unnoticed. This file renders every
## one of them and checks the text a user would read, checks the component
## ViewModels' derived values and their ownership, and checks that the views
## show what the ViewModels derive.
##
## Mocks: the views render on `MockRenderer` (`isonim/testing/mock_dom`),
## the framework's in-memory node tree. Only the display transport is
## replaced; the DSL, the views and the ViewModels run as they are. No time
## is involved: the example loads nothing.

import std/[unittest, strutils, tables]

import isonim/core/[owner, signals, computation]
import isonim/testing/mock_dom
import isonim/viewmodel

import examples/wanderlust/components/viewmodels
import examples/wanderlust/components/views
import examples/wanderlust/components/flow_previews
import examples/wanderlust/pages/views as page_views
import examples/wanderlust/mock_data

proc allText(node: MockNode): string =
  ## The text a node shows: its own and its descendants', in tree order,
  ## separated by single spaces.
  if node.kind == mnkText:
    return node.text
  var parts: seq[string]
  for child in node.children:
    let part = allText(child)
    if part.len > 0: parts.add part
  parts.join(" ")

proc findByStyle(node: MockNode; prop, value: string): MockNode =
  ## The first node, in tree order, whose style `prop` is `value`.
  if node.kind == mnkElement and node.styles.getOrDefault(prop) == value:
    return node
  for child in node.children:
    let found = findByStyle(child, prop, value)
    if found != nil: return found

template rendered(body: untyped): MockNode =
  ## Renders `body` (which uses `r`) inside a reactive root, disposed after.
  var node: MockNode
  createRoot(proc(dispose: proc()) =
    let r {.inject.} = MockRenderer()
    node = body
    dispose())
  node

suite "wanderlust component views render":
  test "destination card shows name, country, tagline, tags, rating and price":
    let node = rendered(renderDestinationCard[MockRenderer, MockNode](r,
      santoriniDest()))
    let text = node.allText
    for part in ["Santorini", "Greece", "Whitewashed cliffs",
                 "Beach", "Romance", "Photography", "4.8", "(2847)",
                 "$185", "/night"]:
      check part in text

  test "trip card shows name, destination, dates, budget and travelers":
    let node = rendered(renderTripCard[MockRenderer, MockNode](r,
      activeTrip()))
    let text = node.allText
    for part in ["Morocco Discovery", "Marrakech & Sahara", "2026-04-08",
                 "2026-04-15", "$890 / $2100", "2 travelers"]:
      check part in text

  test "activity, review, search bar, filter chip and weather badge":
    let acts = moroccoDay3Activities()
    check "Jardin Majorelle" in rendered(
      renderActivityItem[MockRenderer, MockNode](r, acts[1])).allText
    check "Sarah Chen" in rendered(
      renderReviewCard[MockRenderer, MockNode](r, santoriniReviews()[0])).allText
    check "Where do you want to go?" in rendered(
      renderSearchBar[MockRenderer, MockNode](r)).allText
    let active = rendered(renderSearchBar[MockRenderer, MockNode](r, "beach",
      @["Bali", "Maldives"])).allText
    check "beach" in active
    check "Bali" in active and "Maldives" in active
    check rendered(renderFilterChip[MockRenderer, MockNode](r, "Beach",
      true)).allText == "Beach"
    check "26" in rendered(renderWeatherBadge[MockRenderer, MockNode](r,
      santoriniWeather()[0])).allText

suite "wanderlust page and flow views render":
  test "home page shows the destinations and the trips":
    let text = rendered(page_views.renderHomePage[MockRenderer, MockNode](r)).allText
    check "Santorini" in text
    check "Morocco Discovery" in text

  test "destination detail page shows Santorini and its reviews":
    let text = rendered(
      page_views.renderDestinationDetailPage[MockRenderer, MockNode](r)).allText
    check "Santorini" in text
    check "Sarah Chen" in text

  test "day page shows the day's activities":
    let text = rendered(page_views.renderTripDayPage[MockRenderer, MockNode](r)).allText
    for act in moroccoDay3Activities():
      check act.name in text

  test "every flow preview renders some text":
    check rendered(renderMiniHome[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniDetail[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniPlanner[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniDayView[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniSearch[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniSaved[MockRenderer, MockNode](r)).allText.len > 0
    check rendered(renderMiniBudget[MockRenderer, MockNode](r)).allText.len > 0

suite "wanderlust ViewModels derive":
  test "destination card price and rating":
    let vm = createDestinationCardVM(santoriniDest())
    check vm.displayPrice.val == "$185/night"
    check vm.displayRating.val == "4.8 (2847)"
    vm.destination.val = kyotoDest()
    check vm.displayPrice.val == "$142/night"
    check vm.displayRating.val == "4.9 (3201)"
    vm.dispose()

  test "trip card status, countdown and budget for every status":
    let vm = createTripCardVM(planningTrip())
    check vm.statusLabel.val == "Planning"
    check vm.daysUntil.val == "Planning"
    check vm.budgetPercent.val == 0
    vm.trip.val = upcomingTrip()
    check vm.statusLabel.val == "Upcoming"
    check vm.daysUntil.val == "In 20 days"
    check vm.budgetPercent.val == 41
    vm.trip.val = activeTrip()
    check vm.statusLabel.val == "In Progress"
    check vm.daysUntil.val == "Day 3"
    check vm.budgetPercent.val == 42
    vm.trip.val = completedTrip()
    check vm.statusLabel.val == "Completed"
    check vm.daysUntil.val == "Completed"
    check vm.budgetPercent.val == 95
    var cancelled = completedTrip()
    cancelled.status = tsCancelled
    cancelled.totalBudget = 0
    vm.trip.val = cancelled
    check vm.statusLabel.val == "Cancelled"
    check vm.daysUntil.val == "Cancelled"
    check vm.budgetPercent.val == 0
    vm.dispose()

  test "search bar shows suggestions only while active and non-empty":
    let vm = createSearchBarVM()
    check not vm.hasSuggestions.val
    vm.suggestions.val = trendingSearches()
    check not vm.hasSuggestions.val
    vm.isActive.val = true
    check vm.hasSuggestions.val
    vm.suggestions.val = @[]
    check not vm.hasSuggestions.val
    vm.dispose()

suite "wanderlust ViewModels own their root":
  test "a ViewModel created under an owner is disposed with it":
    var dest: DestinationCardVM
    var trip: TripCardVM
    var search: SearchBarVM
    createRoot(proc(dispose: proc()) =
      dest = createDestinationCardVM(santoriniDest())
      trip = createTripCardVM(activeTrip())
      search = createSearchBarVM()
      dispose())
    check dest.isDisposed
    check trip.isDisposed
    check search.isDisposed

  test "after dispose a change no longer recomputes the derived values":
    let vm = createTripCardVM(activeTrip())
    check vm.statusLabel.val == "In Progress"
    vm.dispose()
    vm.trip.val = completedTrip()
    check vm.statusLabel.val == "In Progress"
    check vm.budgetPercent.val == 42

suite "wanderlust views show what the ViewModels derive":
  test "trip card status badge and budget bar match the ViewModel":
    var cancelled = completedTrip()
    cancelled.status = tsCancelled
    for trip in allTrips() & @[cancelled]:
      let vm = createTripCardVM(trip)
      let node = rendered(renderTripCard[MockRenderer, MockNode](r, trip))
      check vm.statusLabel.val in node.allText
      check node.findByStyle("width", $vm.budgetPercent.val & "%") != nil
      vm.dispose()

  test "destination card price and rating match the ViewModel":
    for dest in allDestinations():
      let vm = createDestinationCardVM(dest)
      let text = rendered(renderDestinationCard[MockRenderer, MockNode](r,
        dest)).allText
      # The card shows the price and its unit, and the rating and its count,
      # in separate spans; the ViewModel's labels are those parts joined.
      check vm.displayPrice.val.replace("/night", "") in text
      check vm.displayRating.val.split(" ")[0] in text
      check vm.displayRating.val.split(" ")[1] in text
      vm.dispose()
