## Wanderlust — Component ViewModels
##
## Pure state machines for all travel app components.
## No CSS, no colors — only signals and data types.

import std/unicode

import isonim/core/[signals, computation]
import isonim/viewmodel

export viewmodel  # `dispose` and `isDisposed`, for the factories' callers

# ===========================================================================
# Data types
# ===========================================================================

type
  Destination* = object
    id*: int
    name*: string
    country*: string
    tagline*: string
    imageUrl*: string       # placeholder URL
    rating*: float          # 0.0 - 5.0
    reviewCount*: int
    pricePerNight*: int     # USD
    tags*: seq[string]      # e.g. "Beach", "Culture", "Adventure"
    isSaved*: bool

  TripStatus* = enum
    tsPlanning    ## Still assembling the itinerary
    tsUpcoming    ## Booked, departure approaching
    tsActive      ## Currently traveling
    tsCompleted   ## Trip is over
    tsCancelled

  Trip* = object
    id*: int
    name*: string
    destination*: string
    startDate*: string      # "2026-06-15"
    endDate*: string
    coverImageUrl*: string
    status*: TripStatus
    dayCount*: int
    totalBudget*: int
    spentBudget*: int
    travelerCount*: int

  Activity* = object
    id*: int
    name*: string
    location*: string
    time*: string           # "09:00"
    duration*: string       # "2h"
    category*: string       # "Sightseeing", "Food", "Transport", "Rest"
    notes*: string
    isBooked*: bool
    price*: int

  Review* = object
    authorName*: string
    authorAvatar*: string
    rating*: float
    text*: string
    date*: string
    helpfulCount*: int

  WeatherInfo* = object
    temp*: int              # Celsius
    condition*: string      # "Sunny", "Cloudy", "Rain"
    icon*: string

  SearchFilter* = object
    minPrice*: int
    maxPrice*: int
    minRating*: float
    tags*: seq[string]
    sortBy*: string         # "price", "rating", "popular"

# ===========================================================================
# Component ViewModels
# ===========================================================================

type
  DestinationCardVM* = ref object of ViewModel
    destination*: Signal[Destination]
    isHovered*: Signal[bool]
    priceAmount*: Memo[string]       ## "$185": the price the card shows
    reviewCountLabel*: Memo[string]  ## "(2847)": the review count it shows
    displayPrice*: Memo[string]      ## "$185/night"
    displayRating*: Memo[string]     ## "4.8 (2847)"

  TripCardVM* = ref object of ViewModel
    trip*: Signal[Trip]
    daysUntil*: Memo[string]
    budgetPercent*: Memo[int]
    statusLabel*: Memo[string]

  ItineraryDayVM* = ref object of ViewModel
    dayNumber*: Signal[int]
    date*: Signal[string]
    activities*: Signal[seq[Activity]]
    totalCost*: Memo[int]
    isExpanded*: Signal[bool]

  ActivityItemVM* = ref object of ViewModel
    activity*: Signal[Activity]
    categoryIcon*: Memo[string]

  ReviewCardVM* = ref object of ViewModel
    review*: Signal[Review]
    isExpanded*: Signal[bool]
    filledStars*: Memo[int]      ## how many of the five stars are filled
    starsDisplay*: Memo[string]  ## the stars as text: "★★★★☆"

  SearchBarVM* = ref object of ViewModel
    query*: Signal[string]
    isActive*: Signal[bool]
    suggestions*: Signal[seq[string]]
    hasQuery*: Memo[bool]        ## something is typed
    hasSuggestions*: Memo[bool]  ## the dropdown is open: active, with suggestions

  FilterChipVM* = ref object of ViewModel
    label*: Signal[string]
    isSelected*: Signal[bool]

  ProfileVM* = ref object of ViewModel
    name*: Signal[string]
    avatarUrl*: Signal[string]
    tripsCount*: Signal[int]
    countriesVisited*: Signal[int]
    savedDestinations*: Signal[seq[Destination]]
    pastTrips*: Signal[seq[Trip]]
    initial*: Memo[string]         ## the avatar's letter, without an image: "A"
    tripsLabel*: Memo[string]      ## "12 trips"
    countriesLabel*: Memo[string]  ## "9 countries visited"
    savedLabel*: Memo[string]      ## "2 saved destinations"

# ===========================================================================
# Derivations
# ===========================================================================

# The derived values, each written once. The ViewModels' memos apply them,
# and code that has plain data and no ViewModel (the trip planner document)
# calls them directly.

func statusLabelOf*(status: TripStatus): string =
  ## The label of a trip's status badge.
  case status
  of tsPlanning: "Planning"
  of tsUpcoming: "Upcoming"
  of tsActive: "In Progress"
  of tsCompleted: "Completed"
  of tsCancelled: "Cancelled"

func budgetPercentOf*(trip: Trip): int =
  ## The share of the budget spent, in whole percent (0 without a budget).
  if trip.totalBudget > 0: (trip.spentBudget * 100) div trip.totalBudget
  else: 0

func priceAmountOf*(dest: Destination): string =
  ## The nightly price, as the card shows it: "$185".
  "$" & $dest.pricePerNight

func reviewCountLabelOf*(dest: Destination): string =
  ## The review count, as the card shows it: "(2847)".
  "(" & $dest.reviewCount & ")"

func categoryIconOf*(category: string): string =
  ## The icon of an activity's category (a pin for any other category).
  case category
  of "Sightseeing": "\xF0\x9F\x8F\x9B"
  of "Food": "\xF0\x9F\x8D\xBD"
  of "Rest": "\xF0\x9F\x92\x86"
  of "Transport": "\xF0\x9F\x9A\x97"
  else: "\xF0\x9F\x93\x8D"

func filledStarsOf*(rating: float): int =
  ## How many of a review's five stars are filled: the rating's whole stars,
  ## from none to five.
  clamp(int(rating), 0, 5)

func starsDisplayOf*(filledStars: int): string =
  ## Five stars as text, the filled ones first: "★★★★☆".
  for i in 1 .. 5:
    result.add(if i <= filledStars: "\xE2\x98\x85" else: "\xE2\x98\x86")

func matchesFilter*(dest: Destination; filter: SearchFilter): bool =
  ## Whether a destination passes a search filter: it carries every one of
  ## the filter's tags, its nightly price is at least `minPrice` and, when
  ## `maxPrice` is set (not 0), at most `maxPrice`, and it is rated at least
  ## `minRating`.
  for tag in filter.tags:
    if tag notin dest.tags: return false
  dest.pricePerNight >= filter.minPrice and
    (filter.maxPrice == 0 or dest.pricePerNight <= filter.maxPrice) and
    dest.rating >= filter.minRating

func totalCostOf*(activities: openArray[Activity]): int =
  ## What a day's activities cost together, in USD.
  for activity in activities:
    result += activity.price

func initialOf*(name: string): string =
  ## A name's first letter, upper-cased, as an avatar without an image shows
  ## it: "A" for "Alex Rivera" (empty for an empty name). The letter is a
  ## whole UTF-8 character, so "Émile" gives "É".
  if name.len == 0: ""
  else: $name.runeAt(0).toUpper

func countLabelOf*(count: int; singular, plural: string): string =
  ## A count with its noun, singular for exactly one: "1 trip", "12 trips".
  $count & " " & (if count == 1: singular else: plural)

# ===========================================================================
# Factory functions
# ===========================================================================

# Each factory builds its ViewModel inside its own reactive root
# (`withViewModel`), so the memos belong to the ViewModel: `dispose` ends
# them, and a ViewModel created under an owner (a page, an editor preview)
# ends with that owner.

proc createDestinationCardVM*(dest: Destination): DestinationCardVM =
  withViewModel proc(dispose: proc()): DestinationCardVM =
    let destSig = createSignal(dest)
    let isHovered = createSignal(false)
    let priceAmount = createMemo[string](proc(): string =
      destSig.val.priceAmountOf)
    let reviewCountLabel = createMemo[string](proc(): string =
      destSig.val.reviewCountLabelOf)
    let displayPrice = createMemo[string](proc(): string =
      priceAmount.val & "/night")
    let displayRating = createMemo[string](proc(): string =
      $destSig.val.rating & " " & reviewCountLabel.val)
    DestinationCardVM(destination: destSig, isHovered: isHovered,
                       priceAmount: priceAmount,
                       reviewCountLabel: reviewCountLabel,
                       displayPrice: displayPrice, displayRating: displayRating)

proc createTripCardVM*(trip: Trip): TripCardVM =
  withViewModel proc(dispose: proc()): TripCardVM =
    let tripSig = createSignal(trip)
    let daysUntil = createMemo[string](proc(): string =
      case tripSig.val.status
      of tsPlanning: "Planning"
      of tsUpcoming: "In " & $tripSig.val.dayCount & " days"
      of tsActive: "Day " & $tripSig.val.dayCount
      of tsCompleted: "Completed"
      of tsCancelled: "Cancelled")
    let budgetPercent = createMemo[int](proc(): int =
      tripSig.val.budgetPercentOf)
    let statusLabel = createMemo[string](proc(): string =
      tripSig.val.status.statusLabelOf)
    TripCardVM(trip: tripSig, daysUntil: daysUntil,
                budgetPercent: budgetPercent, statusLabel: statusLabel)

proc createSearchBarVM*(): SearchBarVM =
  withViewModel proc(dispose: proc()): SearchBarVM =
    let query = createSignal("")
    let isActive = createSignal(false)
    let suggestions = createSignal[seq[string]](@[])
    let hasQuery = createMemo[bool](proc(): bool =
      query.val.len > 0)
    let hasSuggestions = createMemo[bool](proc(): bool =
      suggestions.val.len > 0 and isActive.val)
    SearchBarVM(query: query, isActive: isActive, suggestions: suggestions,
                 hasQuery: hasQuery, hasSuggestions: hasSuggestions)

proc createReviewCardVM*(review: Review): ReviewCardVM =
  withViewModel proc(dispose: proc()): ReviewCardVM =
    let reviewSig = createSignal(review)
    let filledStars = createMemo[int](proc(): int =
      reviewSig.val.rating.filledStarsOf)
    let starsDisplay = createMemo[string](proc(): string =
      filledStars.val.starsDisplayOf)
    ReviewCardVM(review: reviewSig, isExpanded: createSignal(false),
                 filledStars: filledStars, starsDisplay: starsDisplay)

proc createActivityItemVM*(activity: Activity): ActivityItemVM =
  withViewModel proc(dispose: proc()): ActivityItemVM =
    let activitySig = createSignal(activity)
    let categoryIcon = createMemo[string](proc(): string =
      activitySig.val.category.categoryIconOf)
    ActivityItemVM(activity: activitySig, categoryIcon: categoryIcon)

proc createItineraryDayVM*(dayNumber: int; date: string;
                           activities: seq[Activity]): ItineraryDayVM =
  withViewModel proc(dispose: proc()): ItineraryDayVM =
    let activitiesSig = createSignal(activities)
    let totalCost = createMemo[int](proc(): int =
      activitiesSig.val.totalCostOf)
    ItineraryDayVM(dayNumber: createSignal(dayNumber), date: createSignal(date),
                    activities: activitiesSig, totalCost: totalCost,
                    isExpanded: createSignal(false))

proc createProfileVM*(name, avatarUrl: string; tripsCount,
                      countriesVisited: int;
                      savedDestinations: seq[Destination];
                      pastTrips: seq[Trip]): ProfileVM =
  ## A traveler's profile: `tripsCount` counts every trip they have taken,
  ## `pastTrips` holds the ones the profile lists. An empty `avatarUrl`
  ## means no image: the profile shows the name's initial instead.
  withViewModel proc(dispose: proc()): ProfileVM =
    let nameSig = createSignal(name)
    let tripsSig = createSignal(tripsCount)
    let countriesSig = createSignal(countriesVisited)
    let savedSig = createSignal(savedDestinations)
    let initial = createMemo[string](proc(): string =
      nameSig.val.initialOf)
    let tripsLabel = createMemo[string](proc(): string =
      countLabelOf(tripsSig.val, "trip", "trips"))
    let countriesLabel = createMemo[string](proc(): string =
      countLabelOf(countriesSig.val, "country visited", "countries visited"))
    let savedLabel = createMemo[string](proc(): string =
      countLabelOf(savedSig.val.len, "saved destination",
                   "saved destinations"))
    ProfileVM(name: nameSig, avatarUrl: createSignal(avatarUrl),
              tripsCount: tripsSig, countriesVisited: countriesSig,
              savedDestinations: savedSig,
              pastTrips: createSignal(pastTrips),
              initial: initial, tripsLabel: tripsLabel,
              countriesLabel: countriesLabel, savedLabel: savedLabel)
