## Tests for the Wanderlust example project (`examples/wanderlust`).
##
## The editor tests compile only the example's storyboard and its trip
## planner document. Its component, page and flow-preview views are generic
## over the renderer, so nothing instantiated them until this file did: a
## framework change that broke them went unnoticed. This file renders every
## one of them and checks the text a user would read, checks the component
## ViewModels' derived values and their ownership, checks that the views
## render what the ViewModels derive (the profile view included, before and
## after its ViewModel's signals change), and checks the trip planner document
## against the document it is known to produce (a golden file).
##
## Mocks: the views render on `MockRenderer` (`isonim/testing/mock_dom`),
## the framework's in-memory node tree. Only the display transport is
## replaced; the DSL, the views and the ViewModels run as they are. No time
## is involved: the example loads nothing.

import std/[unittest, strutils, sequtils, tables]

import isonim/core/[owner, signals, computation]
import isonim/testing/mock_dom
import isonim/viewmodel

import examples/wanderlust/foundations/tokens
import examples/wanderlust/components/viewmodels
import examples/wanderlust/components/views
import examples/wanderlust/components/flow_previews
import examples/wanderlust/pages/views as page_views
import examples/wanderlust/pages/trip_planner_document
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

proc countByStyle(node: MockNode; prop, value: string): int =
  ## How many nodes, this one and its descendants, have style `prop` `value`.
  if node.kind == mnkElement and node.styles.getOrDefault(prop) == value:
    result = 1
  for child in node.children:
    result += countByStyle(child, prop, value)

template rendered(body: untyped): MockNode =
  ## Renders `body` (which uses `r`) inside a reactive root, disposed after.
  var node: MockNode
  createRoot(proc(dispose: proc()) =
    let r {.inject.} = MockRenderer()
    node = body
    dispose())
  node

proc searchBarVM(query: string; suggestions: seq[string];
                 active: bool): SearchBarVM =
  ## A search bar ViewModel in the given state.
  result = createSearchBarVM()
  result.query.val = query
  result.suggestions.val = suggestions
  result.isActive.val = active

suite "wanderlust component views render":
  test "destination card shows name, country, tagline, tags, rating and price":
    let node = rendered(renderDestinationCard[MockRenderer, MockNode](r,
      createDestinationCardVM(santoriniDest())))
    let text = node.allText
    for part in ["Santorini", "Greece", "Whitewashed cliffs",
                 "Beach", "Romance", "Photography", "4.8", "(2847)",
                 "$185", "/night"]:
      check part in text

  test "trip card shows name, destination, dates, budget and travelers":
    let node = rendered(renderTripCard[MockRenderer, MockNode](r,
      createTripCardVM(activeTrip())))
    let text = node.allText
    for part in ["Morocco Discovery", "Marrakech & Sahara", "2026-04-08",
                 "2026-04-15", "$890 / $2100", "2 travelers"]:
      check part in text

  test "activity, review, search bar, filter chip and weather badge":
    let acts = moroccoDay3Activities()
    check "Jardin Majorelle" in rendered(
      renderActivityItem[MockRenderer, MockNode](r,
        createActivityItemVM(acts[1]))).allText
    check "Sarah Chen" in rendered(
      renderReviewCard[MockRenderer, MockNode](r,
        createReviewCardVM(santoriniReviews()[0]))).allText
    check "Where do you want to go?" in rendered(
      renderSearchBar[MockRenderer, MockNode](r, createSearchBarVM())).allText
    let active = rendered(renderSearchBar[MockRenderer, MockNode](r,
      searchBarVM("beach", @["Bali", "Maldives"], active = true))).allText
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
      let node = rendered(renderTripCard[MockRenderer, MockNode](r, vm))
      check vm.statusLabel.val in node.allText
      check node.findByStyle("width", $vm.budgetPercent.val & "%") != nil
      vm.dispose()

  test "destination card price and rating match the ViewModel":
    for dest in allDestinations():
      let vm = createDestinationCardVM(dest)
      let text = rendered(renderDestinationCard[MockRenderer, MockNode](r,
        vm)).allText
      # The card shows the price and its unit, and the rating and its count,
      # in separate spans; the ViewModel's labels are those parts joined.
      check vm.displayPrice.val.replace("/night", "") in text
      check vm.displayRating.val.split(" ")[0] in text
      check vm.displayRating.val.split(" ")[1] in text
      vm.dispose()

suite "wanderlust search bar follows its ViewModel":
  test "the search bar shows its suggestions exactly when the ViewModel opens them":
    # Every combination of query, suggestions and focus: the dropdown (whose
    # first entry is the first trending search) shows if and only if the
    # ViewModel's `hasSuggestions` holds, and the placeholder if and only if
    # nothing is typed.
    for query in ["", "sea"]:
      for suggestions in [newSeq[string](), trendingSearches()]:
        for active in [false, true]:
          let vm = searchBarVM(query, suggestions, active)
          let text = rendered(renderSearchBar[MockRenderer, MockNode](r,
            vm)).allText
          checkpoint "query=" & query & " suggestions=" & $suggestions.len &
            " active=" & $active
          check (trendingSearches()[0] in text) == vm.hasSuggestions.val
          check ("Where do you want to go?" in text) == (query.len == 0)
          vm.dispose()

  test "the search bar ViewModel knows whether something is typed":
    let vm = createSearchBarVM()
    check not vm.hasQuery.val
    vm.query.val = "sea"
    check vm.hasQuery.val
    vm.dispose()

suite "wanderlust views and pages render from their ViewModels":
  test "destination card ViewModel derives the price and review count it shows":
    let vm = createDestinationCardVM(santoriniDest())
    check vm.priceAmount.val == "$185"
    check vm.reviewCountLabel.val == "(2847)"
    let text = rendered(renderDestinationCard[MockRenderer, MockNode](r,
      vm)).allText
    check vm.priceAmount.val in text
    check vm.reviewCountLabel.val in text
    vm.destination.val = kyotoDest()
    check vm.priceAmount.val == "$142"
    check vm.reviewCountLabel.val == "(3201)"
    vm.dispose()

  test "activity item shows the icon its ViewModel derives, for every category":
    let other = Activity(id: 7, name: "Museum", location: "Medina",
                         time: "18:00", duration: "1h", category: "Culture")
    check categoryIconOf("Sightseeing") == "\xF0\x9F\x8F\x9B"
    check categoryIconOf("Food") == "\xF0\x9F\x8D\xBD"
    check categoryIconOf("Rest") == "\xF0\x9F\x92\x86"
    check categoryIconOf("Transport") == "\xF0\x9F\x9A\x97"
    check categoryIconOf("Culture") == "\xF0\x9F\x93\x8D"
    for act in moroccoDay3Activities() & @[other]:
      let vm = createActivityItemVM(act)
      check vm.categoryIcon.val == act.category.categoryIconOf
      let text = rendered(renderActivityItem[MockRenderer, MockNode](r,
        vm)).allText
      check vm.categoryIcon.val in text
      check act.name in text
      vm.dispose()
    let vm = createActivityItemVM(moroccoDay3Activities()[1])
    check vm.categoryIcon.val == "\xF0\x9F\x8F\x9B"
    vm.activity.val = other
    check vm.categoryIcon.val == "\xF0\x9F\x93\x8D"
    vm.dispose()

  test "itinerary day ViewModel totals the day's activities":
    let day = createItineraryDayVM(3, "2026-04-10", moroccoDay3Activities())
    check day.totalCost.val == 174
    check not day.isExpanded.val
    day.activities.val = moroccoDay3Activities()[0 .. 2]
    check day.totalCost.val == 39
    day.activities.val = @[]
    check day.totalCost.val == 0
    day.dispose()

  test "day page shows the day's cost and activity count from its ViewModel":
    let day = createItineraryDayVM(3, "2026-04-10", moroccoDay3Activities())
    let text = rendered(page_views.renderTripDayPage[MockRenderer, MockNode](r)).allText
    check ("$" & $day.totalCost.val) in text
    check ($day.activities.val.len & " activities") in text
    day.dispose()

  test "destination detail page shows the rating and price its ViewModel derives":
    let vm = createDestinationCardVM(santoriniDest())
    let text = rendered(
      page_views.renderDestinationDetailPage[MockRenderer, MockNode](r)).allText
    check vm.displayRating.val in text
    check vm.priceAmount.val in text
    vm.dispose()

  test "the activity and day ViewModels are disposed with their owner":
    var item: ActivityItemVM
    var day: ItineraryDayVM
    createRoot(proc(dispose: proc()) =
      item = createActivityItemVM(moroccoDay3Activities()[0])
      day = createItineraryDayVM(3, "2026-04-10", moroccoDay3Activities())
      dispose())
    check item.isDisposed
    check day.isDisposed

suite "wanderlust review card renders from its ViewModel":
  test "the review card ViewModel counts the filled stars once":
    # A rating fills its whole stars, never fewer than none or more than five.
    check filledStarsOf(5.0) == 5
    check filledStarsOf(4.9) == 4
    check filledStarsOf(4.5) == 4
    check filledStarsOf(0.0) == 0
    check filledStarsOf(-1.0) == 0
    check filledStarsOf(7.0) == 5
    let vm = createReviewCardVM(santoriniReviews()[1])
    check vm.filledStars.val == 4
    check vm.starsDisplay.val == "\xE2\x98\x85".repeat(4) & "\xE2\x98\x86"
    vm.review.val = santoriniReviews()[0]
    check vm.filledStars.val == 5
    check vm.starsDisplay.val == "\xE2\x98\x85".repeat(5)
    vm.dispose()

  test "the review card draws as many filled stars as its ViewModel counts":
    let fair = Review(authorName: "Lena Berg", rating: 3.2,
                      text: "Pretty, but busy.", date: "2026-03-02",
                      helpfulCount: 2)
    for rev in santoriniReviews() & @[fair]:
      let vm = createReviewCardVM(rev)
      let node = rendered(renderReviewCard[MockRenderer, MockNode](r, vm))
      checkpoint rev.authorName & " rating=" & $rev.rating
      check node.countByStyle("color", colorAccentDark) == vm.filledStars.val
      check node.countByStyle("color", colorNeutral300) ==
        5 - vm.filledStars.val
      check rev.authorName in node.allText
      check rev.text in node.allText
      vm.dispose()

  test "the review card ViewModel is disposed with its owner":
    var vm: ReviewCardVM
    createRoot(proc(dispose: proc()) =
      vm = createReviewCardVM(santoriniReviews()[0])
      dispose())
    check vm.isDisposed

proc texts(node: MockNode): seq[string] =
  ## Every text the node shows, one entry per text node, in tree order.
  if node.kind == mnkText:
    if node.text.len > 0: result.add node.text
    return
  for child in node.children:
    result.add texts(child)

proc findByTag(node: MockNode; tag: string): MockNode =
  ## The first element, in tree order, with the given tag.
  if node.kind == mnkElement and node.tag == tag:
    return node
  for child in node.children:
    let found = findByTag(child, tag)
    if found != nil: return found

proc sampleProfileVM(): ProfileVM =
  ## The profile the Profile page shows, from the example's mock data.
  createProfileVM(travelerName(), "", travelerTripsCount(),
                  travelerCountriesVisited(), savedDestinations(),
                  pastTrips())

template checkProfileShows(node: MockNode; vm: ProfileVM) =
  ## The profile view shows exactly what `vm` holds and derives: its name,
  ## its avatar (the image, or else the initial), its three count labels,
  ## one row per saved destination and per past trip, and no destination or
  ## trip it does not hold. A template, not a proc: `unittest` attributes a
  ## failed `check` to the test it is written in, and a proc's checks are
  ## written outside any test. Each argument is evaluated once.
  let pnode = node
  let pvm = vm
  let shown = pnode.texts
  checkpoint "shown: " & shown.join(" | ")
  check pvm.name.val in shown
  check pvm.tripsLabel.val in shown
  check pvm.countriesLabel.val in shown
  check pvm.savedLabel.val in shown
  let img = pnode.findByTag("img")
  if pvm.avatarUrl.val.len > 0:
    check img != nil
    if img != nil:
      check img.attributes.getOrDefault("src") == pvm.avatarUrl.val
      check img.attributes.getOrDefault("alt") == pvm.name.val
    check pvm.initial.val notin shown
  else:
    check img == nil
    check pvm.initial.val in shown
  for dest in allDestinations():
    let held = dest.name in pvm.savedDestinations.val.mapIt(it.name)
    check (dest.name in shown) == held
  for dest in pvm.savedDestinations.val:
    check dest.country in shown
  for trip in allTrips():
    let held = trip.name in pvm.pastTrips.val.mapIt(it.name)
    check (trip.name in shown) == held
  for trip in pvm.pastTrips.val:
    check trip.destination in shown
    check (trip.startDate & " \xE2\x86\x92 " & trip.endDate) in shown

suite "wanderlust profile renders from its ViewModel":
  test "the profile ViewModel derives its initial and its count labels":
    check initialOf("Alex Rivera") == "A"
    check initialOf("\xC3\xA9mile Zola") == "\xC3\x89"
    check initialOf("") == ""
    check countLabelOf(1, "trip", "trips") == "1 trip"
    check countLabelOf(0, "trip", "trips") == "0 trips"
    check countLabelOf(12, "trip", "trips") == "12 trips"
    let vm = sampleProfileVM()
    check vm.initial.val == "A"
    check vm.tripsLabel.val == "12 trips"
    check vm.countriesLabel.val == "9 countries visited"
    check vm.savedLabel.val == "2 saved destinations"
    vm.name.val = "kim Lee"
    vm.tripsCount.val = 1
    vm.countriesVisited.val = 1
    vm.savedDestinations.val = @[kyotoDest()]
    check vm.initial.val == "K"
    check vm.tripsLabel.val == "1 trip"
    check vm.countriesLabel.val == "1 country visited"
    check vm.savedLabel.val == "1 saved destination"
    vm.dispose()

  test "the profile view shows exactly what its ViewModel derives":
    let vm = sampleProfileVM()
    let node = rendered(renderProfile[MockRenderer, MockNode](r, vm))
    checkProfileShows(node, vm)
    vm.dispose()

  test "the profile view changes when its ViewModel's signals change":
    let vm = sampleProfileVM()
    let before = rendered(renderProfile[MockRenderer, MockNode](r, vm)).texts
    check "12 trips" in before
    check "Santorini" in before
    vm.name.val = "Kim Lee"
    vm.tripsCount.val = 1
    vm.countriesVisited.val = 3
    vm.savedDestinations.val = @[kyotoDest(), lisbonDest(), banffDest()]
    vm.pastTrips.val = @[completedTrip(), upcomingTrip()]
    let node = rendered(renderProfile[MockRenderer, MockNode](r, vm))
    checkProfileShows(node, vm)
    let after = node.texts
    check "1 trip" in after
    check "12 trips" notin after
    check "3 countries visited" in after
    check "3 saved destinations" in after
    check "Santorini" notin after
    check "Japan Golden Week" in after
    vm.avatarUrl.val = "https://example.com/kim.jpg"
    checkProfileShows(
      rendered(renderProfile[MockRenderer, MockNode](r, vm)), vm)
    vm.dispose()

  test "the profile view says so when nothing is saved and no trip is past":
    let vm = createProfileVM("Kim Lee", "", 0, 0, @[], @[])
    let node = rendered(renderProfile[MockRenderer, MockNode](r, vm))
    checkProfileShows(node, vm)
    check "0 trips" in node.texts
    check "0 saved destinations" in node.texts
    vm.dispose()

  test "the profile page shows the profile its ViewModel derives":
    let vm = sampleProfileVM()
    let node = rendered(page_views.renderProfilePage[MockRenderer, MockNode](r))
    checkProfileShows(node, vm)
    vm.dispose()

  test "the profile ViewModel is disposed with its owner":
    var vm: ProfileVM
    createRoot(proc(dispose: proc()) =
      vm = sampleProfileVM()
      dispose())
    check vm.isDisposed

const tripPlannerGolden = staticRead(
  "fixtures/wanderlust_trip_planner_document.html")
  ## The trip planner document as the module wrote it by string
  ## concatenation, before it was written with the DSL, saved byte for byte.

func inDslMarkupForm(html: string): string =
  ## The golden document written as the DSL's string mode writes markup. Two
  ## differences, neither visible in the page: the hand-written document put
  ## a line break between adjacent tags (`>` newline `<`), which is
  ## whitespace the browser drops between these block, list and grid
  ## elements; and the DSL closes the void `meta` element as `<meta ... />`.
  ## Line breaks inside the stylesheet are not between tags and stay.
  html.replace(">\n<", "><").replace("<meta charset=\"utf-8\">",
    "<meta charset=\"utf-8\" />")

suite "wanderlust trip planner document":
  test "the document is the golden document in the DSL's markup form":
    check tripPlannerDocument() == tripPlannerGolden.inDslMarkupForm

  test "the document has the golden document's content":
    let doc = tripPlannerDocument()
    check doc.inDslMarkupForm == tripPlannerGolden.inDslMarkupForm
    check doc.startsWith("<!doctype html><html lang=\"en\">")
    check doc.endsWith("</html>\n")
    # What the editor preview's browser test reads in the iframe, the trip's
    # escaped name, the day's total, and no hydration keys: the preview is
    # not a hydratable render.
    for part in ["Itinerary builder", "Budget summary", "Morocco Discovery",
                 "Marrakech &amp; Sahara", "<dt>Day 3 total</dt><dd>$174</dd>"]:
      check part in doc
    check "data-hk" notin doc
