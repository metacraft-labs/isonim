## Wanderlust — the stories as the documents the web preview shows.
##
## The editor's web preview shows a story as a self-contained HTML document in
## its iframe (`ProjectPreview.documentHtml`); a story without one is shown as
## its title and summary line. This module renders each page and component
## story with the example's own views, from the mock data and through the
## ViewModels the views take, so the preview shows the screen or the component
## state a user would see.
##
## Every document is rendered inside a reactive root that is disposed before
## the document is returned: the ViewModels a view or a page creates are
## children of that root (`withViewModel`), so nothing it rendered outlives the
## document. The document carries no script and loads nothing.

import isonim/core/[owner, signals, computation]
import isonim/dsl/ui
import isonim/ssr/escape
import isonim/editor/types
import examples/wanderlust/document_renderer
import examples/wanderlust/foundations/tokens
import examples/wanderlust/components/viewmodels
import examples/wanderlust/components/views
import examples/wanderlust/pages/views as page_views
import examples/wanderlust/pages/trip_planner_document
import examples/wanderlust/mock_data

export document_renderer

type
  DocumentLayout* = enum
    ## How the rendered view sits in its document.
    dlPage       ## A whole screen: the view fills the frame, no margin.
    dlComponent  ## One component, padded, on the app's background.

  DocumentBuild* = proc(r: DocumentRenderer): DocumentNode {.closure.}
    ## Renders one view with the document renderer and returns its root.

const documentStyles = "\n" &
  "html, body { margin: 0; }\n" &
  "body { background: " & colorBgSecondary & "; color: " & colorTextPrimary &
    "; font-family: " & fontFamilyBody & "; }\n" &
  "body.component { padding: 24px; }\n"
  ## The document's stylesheet, inserted as it is (`raw`): a constant built
  ## from the design tokens, not data. The views style their own elements.

proc renderStoryDocument*(pageTitle: string; layout: DocumentLayout;
                          build: DocumentBuild): string =
  ## The document showing what `build` renders, titled `pageTitle`.
  ##
  ## `build` runs inside a new reactive root (a child of the caller's owner,
  ## if there is one), and the root is disposed before this returns, also
  ## when `build` raises: the ViewModels and render effects it created end
  ## with it. The exception then reaches the caller.
  var content: DocumentNode
  createRoot(proc(dispose: proc()) =
    try:
      content = build(DocumentRenderer())
    finally:
      dispose())
  let markup = content.toHtml
  let bodyClass = case layout
    of dlPage: "page"
    of dlComponent: "component"
  let page = ui:
    html(lang = "en"):
      head:
        meta(charset = "utf-8")
        title: text pageTitle
        style: raw documentStyles
      body(class = bodyClass):
        raw markup
  "<!doctype html>" & page & "\n"

proc activityNamed(name: string): Activity =
  ## The Day 3 activity called `name`.
  for activity in moroccoDay3Activities():
    if activity.name == name:
      return activity
  raise newException(KeyError, "no Day 3 activity named " & name)

proc santoriniForecast(condition: string): WeatherInfo =
  ## The first day of Santorini's forecast with `condition`.
  for weather in santoriniWeather():
    if weather.condition == condition:
      return weather
  raise newException(KeyError, "no " & condition & " day in the forecast")

proc pageDocument(title: string; build: DocumentBuild): string =
  renderStoryDocument(title, dlPage, build)

proc componentDocument(title: string; build: DocumentBuild): string =
  renderStoryDocument(title, dlComponent, build)

proc destinationCardDocument(title: string; dest: Destination): string =
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    renderDestinationCard[DocumentRenderer, DocumentNode](r,
      createDestinationCardVM(dest)))

proc tripCardDocument(title: string; trip: Trip): string =
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    renderTripCard[DocumentRenderer, DocumentNode](r, createTripCardVM(trip)))

proc activityItemDocument(title: string; activity: Activity): string =
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    renderActivityItem[DocumentRenderer, DocumentNode](r,
      createActivityItemVM(activity)))

proc searchBarDocument(title: string; active: bool): string =
  ## The search bar, empty, or focused and showing the trending searches.
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    let vm = createSearchBarVM()
    if active:
      vm.suggestions.val = trendingSearches()
      vm.isActive.val = true
    renderSearchBar[DocumentRenderer, DocumentNode](r, vm))

proc filterChipDocument(title: string; selected: bool): string =
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    renderFilterChip[DocumentRenderer, DocumentNode](r, "Beach", selected))

proc weatherBadgeDocument(title: string; weather: WeatherInfo): string =
  componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
    renderWeatherBadge[DocumentRenderer, DocumentNode](r, weather))

proc pageStoryDocument(title, name: string): string =
  case name
  of "Home / Discover":
    pageDocument(title, proc(r: DocumentRenderer): DocumentNode =
      page_views.renderHomePage[DocumentRenderer, DocumentNode](r))
  of "Search Results":
    pageDocument(title, proc(r: DocumentRenderer): DocumentNode =
      page_views.renderSearchResultsPage[DocumentRenderer, DocumentNode](r))
  of "Destination Detail":
    pageDocument(title, proc(r: DocumentRenderer): DocumentNode =
      page_views.renderDestinationDetailPage[DocumentRenderer, DocumentNode](r))
  of "Trip Planner":
    # Written by its own module, with the same mock data.
    tripPlannerDocument()
  of "Day View":
    pageDocument(title, proc(r: DocumentRenderer): DocumentNode =
      page_views.renderTripDayPage[DocumentRenderer, DocumentNode](r))
  of "Profile":
    pageDocument(title, proc(r: DocumentRenderer): DocumentNode =
      page_views.renderProfilePage[DocumentRenderer, DocumentNode](r))
  else:
    ""

proc componentStoryDocument(title, group, name: string): string =
  case group
  of "DestinationCard":
    case name
    of "Default": destinationCardDocument(title, santoriniDest())
    of "Unsaved": destinationCardDocument(title, kyotoDest())
    of "Budget": destinationCardDocument(title, marrakechDest())
    of "Premium": destinationCardDocument(title, reykjavikDest())
    else: ""  # "Hover": the card has no hover state of its own.
  of "TripCard":
    case name
    of "Planning": tripCardDocument(title, planningTrip())
    of "Upcoming": tripCardDocument(title, upcomingTrip())
    of "Active": tripCardDocument(title, activeTrip())
    of "Completed": tripCardDocument(title, completedTrip())
    else: ""
  of "ActivityItem":
    case name
    of "Sightseeing": activityItemDocument(title, activityNamed("Jardin Majorelle"))
    of "Food": activityItemDocument(title, activityNamed("Lunch at Nomad"))
    of "Rest": activityItemDocument(title, activityNamed("Hammam Spa"))
    else: ""
  of "ReviewCard":
    case name
    of "5-star":
      componentDocument(title, proc(r: DocumentRenderer): DocumentNode =
        renderReviewCard[DocumentRenderer, DocumentNode](r,
          createReviewCardVM(santoriniReviews()[0])))
    else: ""  # "Collapsed": the card has no collapsed state.
  of "SearchBar":
    case name
    of "Empty": searchBarDocument(title, active = false)
    of "Active": searchBarDocument(title, active = true)
    else: ""
  of "FilterChip":
    case name
    of "Unselected": filterChipDocument(title, selected = false)
    of "Selected": filterChipDocument(title, selected = true)
    else: ""
  of "WeatherBadge":
    case name
    of "Sunny": weatherBadgeDocument(title, santoriniForecast("Sunny"))
    of "Cloudy": weatherBadgeDocument(title, santoriniForecast("Cloudy"))
    else: ""
  else:
    ""

proc storyDocument*(story: StoryRef): string =
  ## The document of a page or component story, rendered with its view; the
  ## empty string for a story the example has no view for (patterns,
  ## foundations, guidelines, and the component states a view cannot show).
  ## A flow step is shown as the screen it names, which its caller resolves.
  let title = story.group & " / " & story.name
  case story.kind
  of skPage:
    pageStoryDocument(title, story.name)
  of skComponent:
    componentStoryDocument(title, story.group, story.name)
  of skFlow, skPattern, skFoundation, skGuideline, skVectorSymbol:
    ""
