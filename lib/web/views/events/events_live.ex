defmodule Bonfire.Gatherings.Web.EventsLive do
  @moduledoc """
  The `/events` page: upcoming events (not yet ended, earliest start first, `Bonfire.Gatherings.Events.list_upcoming/1`), shown with their cards (`Bonfire.Gatherings.Web.Preview.EventLive`), a page at a time. It has three tabs, each with its own past list, map, and pages by category and label: My events (`/events/my`), Following (`/events/following`) and Discover (`/events/discover`), the only one guests have.

  `/events` itself shows the first of them that has upcoming events, in that order, without redirecting: the list it loads is also the check, so a viewer with events of their own costs one list query, and one with none costs one or two more. The tabs never switch when empty. The addresses with no tab in them (`/events/past`, `/events/category/:category_ref`, …) are Discover's.

  The address can also hold `layout` (`list` or `tile`) and the `month` (`2027-01`) or `day` (`2027-01-14`) whose events are listed, past ones included. The layout switch and the calendar are links with these. Guests have no LiveView socket, so \"Load more\" is a link for them too (with `after`), and their search is a GET form. A guest's Map button goes to login, then to the map.

  Signed-in viewers can browse the outboxes they follow at `/events/following`. The `/events/my` list is limited to events they organise or have marked Going or Interested. New My events calendar subscriptions use that same list. Existing social feed subscriptions keep their original scope.
  """
  use Bonfire.UI.Common.Web, :surface_live_view

  import Bonfire.Common.Config, only: [repo: 0]
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.Settings.NearbyDefaultSettingLive, as: NearbyDefault
  alias Bonfire.Gatherings.Web.Preview.EventLive
  alias Bonfire.Gatherings.Web.WidgetEventsCalendarLive

  declare_extension(
    "Gatherings",
    icon: "bi:app",
    description: l("Organisation of events"),
    # default_nav: [
    #   Bonfire.Gatherings.Web.HomeLive,
    #   Bonfire.Gatherings.Web.AboutLive
    # ]
    # the events page in the main nav (where `:bonfire_gatherings` is in `:ui, :default_nav_extensions`)
    default_nav: [
      Bonfire.Gatherings.Web.EventsLive
    ]
  )

  declare_nav_link(l("Events"),
    icon: "ph:calendar-blank-fill",
    page: "events",
    href: "/events"
  )

  on_mount {LivePlugs,
            [
              Bonfire.UI.Me.LivePlugs.LoadCurrentUser,
              Bonfire.UI.Me.LivePlugs.LoadCurrentUserCircles
            ]}

  def mount(_params, _session, socket) do
    preview = event_preview(socket)
    [feed_name | _] = event_feeds(socket.assigns.live_action, current_user(socket))

    {:ok,
     assign(socket,
       page: "events",
       # page_title: l("Upcoming events"),
       # as on the old `/events` page, with its sidebar widget
       page_title: l("Events"),
       sidebar_widgets: sidebar_widgets(:upcoming, :explore, %{}),
       page_header_icon: "ph:calendar-blank-fill",
       page_header_aside: [{Bonfire.Gatherings.Web.NewEventButtonLive, []}],
       no_index: true,
       back: true,
       tags: nil,
       # the category chips (FEP-8a8e), from the old `/events` page
       # categories: Bonfire.Gatherings.EventCategories.all(),
       # the chips are the categories of the listed events (`load_chips/1`), not a fixed list
       category_chips: Phoenix.LiveView.AsyncResult.ok([]),
       selected_category: nil,
       selected_category_id: nil,
       category_ref: nil,
       selected_label_id: nil,
       label_ref: nil,
       event_preview: preview,
       maps_enabled: maps_enabled?(),
       # the search box, only with a search index (`Events.search/2`), on upcoming lists
       search_available: Events.search_available?(),
       search: nil,
       # tiles take the width of the right sidebar
       without_secondary_widgets: tiles?(preview),
       time: :upcoming,
       event_feed: feed_name,
       # what the viewer applied in the feed filter editor (Happening, Posted, sort order, Nearby), on top of the list's own defaults (`editor_filters/2`)
       filters: default_filters(socket, feed_name),
       filters_open: false,
       # what the address holds (`assign_address/2`)
       address_query: %{},
       address_dates: false,
       address_cursor: nil,
       base_path: filter_path(nil, nil, :upcoming, feed_name),
       events: [],
       # true in a signed-in viewer's first HTML, whose events load once connected (`show/3`)
       loading: false,
       page_info: nil,
       # the map: the box the user has moved it to (nil until they do), and the view it opens on (around the viewer's saved location, if there is one)
       map_bounds: nil,
       map_fit: nil
     )}
  end

  # the controls not offered for a list of events: replies and the types of object, activity and media cannot change it, group activities are not offered, and boosts are always included so their switch is hidden
  @hidden_filters [
    :replies,
    :boosts,
    :group_activity,
    :object_types,
    :activity_types,
    :media_types
  ]

  # the filters that a month or day in the address sets
  @date_filters [:happening_from, :happening_until, :time_span]

  @doc "The props of the customize-feed widget (`Bonfire.UI.Social.WidgetCustomizeFeedLive`), as the sidebar and the inline panel of the tile and map views both render it: the list's own order and what the viewer applied, with no `event_target`, so the page itself receives what it sends. `calendar?` when the calendar is above it (the sidebar), which takes the Happening row's place."
  def customize_props(time, feed_name, filters, map? \\ false, calendar? \\ false) do
    feed_name = event_feed(feed_name)

    [
      id: "events_feed_preferences",
      feed_name: if(feed_name == :explore, do: :events, else: feed_name),
      feed_filters: editor_filters(time, filters, map?),
      # what "Filters" counts changes from: the list's own filters with nothing applied (Nearby, the only default the page adds, is above it)
      default_filters: editor_filters(time, %{}, map?),
      # a saved feed would not keep the page's own query
      can_save: false,
      # the markers of a map have no order, so no sort row there
      hide_filters: if(map?, do: [:sort_by | @hidden_filters], else: @hidden_filters),
      # when and where are what people narrow events by: shown above "Filters"
      # Happening moves into "Filters" where the sidebar's calendar (`WidgetEventsCalendarLive`) picks days; the tile and map views have no calendar, so they keep the row
      top_sections: if(calendar?, do: [:nearby], else: [:happening, :nearby])
    ]
  end

  @doc "The sidebar's widgets: the month calendar, the customize-feed widget, and the topics. `tags` are the category or label groups the list is narrowed to, for the calendar's dots; `{category_ref, label_ref}` those of the page, for the calendar's \"Subscribe\" link (`subscribe_feed/3`) and, with `query` (what the address holds), a guest's links in it. Guests don't get the customize-feed widget, as its controls need a socket."
  def sidebar_widgets(
        time,
        feed_name,
        filters,
        tags \\ nil,
        {category_ref, label_ref} \\ {nil, nil},
        query \\ %{}
      ) do
    calendar =
      {WidgetEventsCalendarLive,
       [
         id: "events_calendar",
         filters: filters,
         tags: tags,
         feed_name: event_feed(feed_name),
         subscribe_feed: subscribe_feed(feed_name, category_ref, label_ref),
         page_path: filter_path(category_ref, label_ref, time, feed_name),
         page_query: query
       ]}

    customize =
      {Bonfire.UI.Social.WidgetCustomizeFeedLive,
       customize_props(time, feed_name, filters, false, true)}

    topics = {Bonfire.Tag.Web.WidgetTagsLive, []}

    # TODO: the customize-feed widget for guests too, once its sort and filters can be links
    [
      users: [secondary: [calendar, customize, topics]],
      guests: [secondary: [calendar, topics]]
    ]
  end

  @doc "Whether the page is the map view."
  def map_view?(live_action), do: live_action in [:map, :following_map, :my_map]

  @doc "Whether the page shows events the viewer organises or has marked Going or Interested."
  def my_view?(live_action), do: live_action in [:my, :my_past, :my_map]

  defp event_feed(action) when action in [:following, :following_past, :following_map],
    do: :following

  # The public filter and widget helpers previously took a boolean for My events.
  defp event_feed(action),
    do: if(action in [:my_events, true] or my_view?(action), do: :my_events, else: :explore)

  # The lists a page may show, the first one with events being shown: on `/events` those of the tabs, in their order, elsewhere only its own.
  defp event_feeds(:start, user), do: for({feed_name, _label} <- tabs(user), do: feed_name)
  defp event_feeds(action, _user), do: [event_feed(action)]

  @doc "The tabs available to the viewer, in order. Guests only have Discover."
  def tabs(nil), do: [{:explore, l("Discover")}]

  def tabs(_user_id),
    do: [{:my_events, l("My events")}, {:following, l("Following")}] ++ tabs(nil)

  @doc "Whether a tab is the one shown: none is while `/events` is still loading, as its events decide which."
  def active_tab?(_feed_name, _event_feed, :start, true), do: false
  def active_tab?(feed_name, event_feed, _live_action, _loading), do: feed_name == event_feed

  @doc "Whether the filters show on the page itself, as there is no sidebar to hold them: the tile and map views."
  def inline_filters?(live_action, preview), do: map_view?(live_action) or tiles?(preview)

  @doc "Whether the search box shows: on the upcoming list where there is a search index, not on the past list or the map."
  def search_box?(search_available, time, live_action),
    do: search_available == true and time == :upcoming and not map_view?(live_action)

  @doc "The list a live action shows: `:past` on `/…/past`, else `:upcoming`."
  def time_of(live_action) when live_action in [:past, :following_past, :my_past], do: :past
  def time_of(_live_action), do: :upcoming

  @doc "The page's buttons in the header: the search icon where the search form is (`search_box?/3`), open when there is a `search`, then New event."
  def header_aside(search_available, live_action, search \\ nil) do
    if(search_box?(search_available, time_of(live_action), live_action),
      do: [{Bonfire.Gatherings.Web.EventsSearchButtonLive, [open: not is_nil(search)]}],
      else: []
    ) ++ [{Bonfire.Gatherings.Web.NewEventButtonLive, []}]
  end

  # a topic's own path, `/events/category/<username or id>`: found with the visitor's read boundary, so one they may not read is "not found" like one that does not exist (as on the page this replaces). The param is not called `category`, which is the FEP-8a8e key.
  # def handle_params(%{"category_ref" => ref}, _uri, socket) do
  #   case maybe_apply(
  #          Bonfire.Classify.Categories,
  #          :get,
  #          [ref, [[:default], current_user: current_user(socket)]],
  #          fallback_return: {:error, :not_found}
  #        ) do
  #     {:ok, category} ->
  #       {:noreply,
  #        socket
  #        |> assign(selected_category: category_of_username(ref), selected_category_id: category.id)
  #        # |> show([category.id], "/events/category/#{ref}")}
  #        # with the events of its subtopics, as a group's feed has its topics' (`Bonfire.Classify.LiveHandler`, `group_feed_ids/2`)
  #        |> show([category.id | subtopic_ids(category, socket)], "/events/category/#{ref}")}
  #     _ -> raise Bonfire.Fail, :not_found
  #   end
  # end
  #
  # def handle_params(_params, _uri, socket), do: {:noreply, show(socket, nil, "/events")}

  # by a category (with its subtopics' events, as a group's feed has its topics'), a label, or both (events in both)
  def handle_params(params, _uri, socket) do
    action = socket.assigns.live_action
    [feed_name | _] = feed_names = event_feeds(action, current_user(socket))

    if feed_name != :explore and is_nil(current_user(socket)), do: raise(Bonfire.Fail, :not_found)

    %{category: category, tag: label, tags: tag_groups} =
      case Events.tag_groups(params["category_ref"], params["label_ref"],
             current_user: current_user(socket)
           ) do
        {:ok, found} -> found
        _ -> raise Bonfire.Fail, :not_found
      end

    # searched only on the upcoming list, with an index
    search =
      if(search_box?(socket.assigns.search_available, time_of(action), action),
        do: blank_to_nil(params["search"])
      )

    socket = assign_address(socket, params, search)

    {:noreply,
     socket
     |> assign(
       selected_category: params["category_ref"] && category_of_username(params["category_ref"]),
       selected_category_id: id(category),
       category_ref: params["category_ref"],
       selected_label_id: id(label),
       label_ref: params["label_ref"],
       # the map, as tiles, takes the width of the right sidebar
       without_secondary_widgets:
         map_view?(socket.assigns.live_action) or tiles?(socket.assigns.event_preview),
       search: search,
       page_header_aside:
         header_aside(socket.assigns.search_available, socket.assigns.live_action, search)
     )
     |> show(feed_names, if(tag_groups != [], do: tag_groups))}
  end

  # The layout and dates in the address, which the page's links keep (`address_query`). Anything that isn't a layout, month or day is ignored.
  defp assign_address(socket, params, search) do
    layout = if params["layout"] in ["list", "tile"], do: params["layout"]
    day = address_date(params["day"])
    month = if is_nil(day), do: address_date(params["month"], "-01")

    filters =
      cond do
        from = day || month ->
          WidgetEventsCalendarLive.dates_filters(
            socket.assigns.filters,
            from,
            day || Date.end_of_month(month),
            WidgetEventsCalendarLive.time_zone(socket)
          )

        # the dates were the last address's, eg. going back from a month
        socket.assigns.address_dates ->
          Map.drop(socket.assigns.filters, @date_filters)

        true ->
          socket.assigns.filters
      end

    assign(socket,
      event_preview: if(layout, do: to_preview(layout), else: socket.assigns.event_preview),
      filters: filters,
      address_dates: not is_nil(day || month),
      # only guests go to the next events by address, a signed-in viewer's are added to the list
      address_cursor: if(is_nil(current_user(socket)), do: blank_to_nil(params["after"])),
      address_query: %{
        "layout" => layout,
        "month" => month && WidgetEventsCalendarLive.month_param(month),
        "day" => day && Date.to_iso8601(day),
        "search" => search
      }
    )
  end

  defp address_date(param, suffix \\ "")

  defp address_date(param, suffix) when is_binary(param) do
    case Date.from_iso8601(param <> suffix) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp address_date(_param, _suffix), do: nil

  @doc """
  What the time menu shows: the day or month in the address (`address_query`), else Upcoming or Past.

      iex> Bonfire.Gatherings.Web.EventsLive.time_label(:upcoming, %{"day" => "2027-01-14"})
      "14 January"

      iex> Bonfire.Gatherings.Web.EventsLive.time_label(:past, %{"month" => "2027-01"})
      "January 2027"

      iex> Bonfire.Gatherings.Web.EventsLive.time_label(:past, %{})
      "Past"
  """
  def time_label(time, query) do
    day = address_date(query["day"])
    month = address_date(query["month"], "-01")

    cond do
      day -> Bonfire.Common.DatesTimes.format(day, format: "d MMMM")
      month -> Bonfire.Common.DatesTimes.format(month, format: "LLLL y")
      time == :past -> l("Past")
      true -> l("Upcoming")
    end
  end

  @doc """
  A path with what the address holds in its query, and `changes` to it (`nil` leaves one out).

      iex> Bonfire.Gatherings.Web.EventsLive.with_query("/events/discover", %{"layout" => "tile", "day" => nil}, %{"month" => "2027-01"})
      "/events/discover?layout=tile&month=2027-01"

      iex> Bonfire.Gatherings.Web.EventsLive.with_query("/events/discover", %{})
      "/events/discover"
  """
  def with_query(path, query, changes \\ %{}) do
    case query |> Map.merge(changes) |> Map.reject(fn {_key, value} -> is_nil(value) end) do
      query when query == %{} -> path
      query -> path <> "?" <> URI.encode_query(query)
    end
  end

  @doc "Where the layout buttons go: this list as a list or tiles, or the map, which is for signed-in viewers only, so a guest goes to login first."
  def layout_links(category_ref, label_ref, time, feed_name, query, guest?) do
    list_path = filter_path(category_ref, label_ref, time, feed_name)
    map_path = filter_path(category_ref, label_ref, :upcoming, feed_name, true)

    %{
      "list" => with_query(list_path, query, %{"layout" => "list"}),
      "tile" => with_query(list_path, query, %{"layout" => "tile"}),
      "map" => if(guest?, do: path(:login) <> go_query(map_path), else: map_path)
    }
  end

  @doc """
  The events' places as map markers (`Bonfire.Geolocate.MapLive` takes them), one per event with a place that has coordinates; each popup is its name, place and a link to it, as `{:safe, html}`: the event's name is HTML, sanitised when it was stored, and the place's name is text, escaped here (names come from anyone).
  """
  def map_markers(events, exclude_category_id \\ nil) do
    for event <- events,
        geo when not is_nil(geo) <- [e(event, :primary_geolocation, :geolocation, nil)],
        %{lat: lat, long: long} when is_number(lat) and is_number(long) <- [
          maybe_apply(Bonfire.Geolocate.Geolocations, :populate_coordinates, [geo],
            fallback_return: geo
          )
        ] do
      esc = &(&1 |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string())

      %{
        lat: lat,
        long: long,
        name:
          {:safe,
           "<a href=\"#{esc.(path(event))}\"><strong>#{EventLive.name(event) || esc.(l("Untitled event"))}</strong></a>" <>
             if(place = EventLive.place(event), do: "<br>#{esc.(place)}", else: "")}
      }
      |> Map.merge(topic_pin(event, exclude_category_id))
    end
  end

  # the colour (as the swatch's CSS class) and icon of the event's main topic, as the card has them (`EventCoverLive.main_topic/2`); only the keys it has, so a marker with none is the default one
  defp topic_pin(event, exclude_category_id) do
    case Bonfire.Gatherings.Web.Preview.EventCoverLive.main_topic(event, exclude_category_id) do
      nil ->
        %{}

      topic ->
        %{
          class: Bonfire.Common.Swatches.class(topic.colour),
          icon: topic.icon
        }
        |> Enum.reject(fn {_key, value} -> is_nil(value) end)
        |> Map.new()
    end
  end

  @doc "What a chip's link names its category or label by: its username, else its id."
  def chip_ref(category), do: e(category, :character, :username, nil) || id(category)

  @doc "The topic's own icon (`Bonfire.Classify.Appearance`), nil when it has none."
  def chip_icon(category),
    do: maybe_apply(Bonfire.Classify.Appearance, :icon, [category], fallback_return: nil)

  @doc "The swatch name of the topic (its own, its parent's, else the one hashed from its id)."
  def chip_colour(category),
    do: maybe_apply(Bonfire.Classify.Appearance, :colour, [category], fallback_return: nil)

  @doc "The CSS class of the topic's swatch, nil without one."
  def chip_swatch_class(category), do: Bonfire.Common.Swatches.class(chip_colour(category))

  @doc "Subscribe to Discover or My events, narrowed by category and label. Following has no calendar feed of its own."
  def subscribe_feed(:following, _, _), do: nil

  def subscribe_feed(feed_name, category_ref, label_ref) do
    {if(event_feed(feed_name) == :my_events, do: :my_events, else: :events),
     Enums.maybe_put(%{}, "category", category_ref) |> Enums.maybe_put("tag", label_ref)}
  end

  @doc "The absolute URL of a feed's ICS file (`subscribe_feed/3`), with the viewer's token when signed in (`Bonfire.UI.Social.FeedController.feed_path/4`: one HMAC signature, no query), `nil` when `bonfire_ui_social` is missing. `signed_at` is not used: `Bonfire.Gatherings.Web.WidgetEventsSubscribeLive` passes a value that changes after a reset (`Bonfire.Me.Auth.URIAuthToken.LiveHandler`), so its template signs again."
  def subscribe_url(feed_name, params, context, _signed_at \\ nil) do
    with path when is_binary(path) <-
           maybe_apply(
             Bonfire.UI.Social.FeedController,
             :feed_path,
             ["ics", feed_name, params, [current_user: current_user(context)]],
             fallback_return: nil
           ),
         do: Bonfire.Common.URIs.based_url(path)
  end

  @doc "The path of a tab, keeping the category, label and time or map view."
  def filter_path(category_ref, label_ref, time, feed_name \\ :explore, map? \\ false) do
    path =
      case event_feed(feed_name) do
        :explore -> "/events/discover"
        :following -> "/events/following"
        :my_events -> "/events/my"
      end

    # the map shows the upcoming events only
    path <>
      if(category_ref, do: "/category/#{category_ref}", else: "") <>
      if(label_ref, do: "/label/#{label_ref}", else: "") <>
      if(map? and time != :past, do: "/map", else: time_suffix(time))
  end

  @doc "The chips that are categories (what kind of event: topics and groups), in the chip bar."
  def topic_chips(chips), do: Enum.reject(List.wrap(chips), &(e(&1, :type, nil) == :label))

  @doc """
  The category chips as the bar shows them: `{category, subtopics}` for each top-level one (whose parent is not among the chips), with its subtopics among the chips (shown in its dropdown). The parent of all the event categories (`categories_parent`, eg. `events`) is not a chip ("All" is), so its children are top-level.
  """
  def nested_topic_chips(chips) do
    require Bonfire.Common.Config

    root = Bonfire.Common.Config.get([Bonfire.Gatherings.Events, :categories_parent], nil)

    chips =
      topic_chips(chips)
      |> Enum.reject(&(root not in [nil, ""] and e(&1, :character, :username, nil) == root))

    ids = MapSet.new(chips, & &1.id)
    parent_id = &e(&1, :tree, :parent_id, nil)

    for chip <- chips, parent_id.(chip) not in ids do
      {chip, Enum.filter(chips, &(parent_id.(&1) == chip.id))}
    end
  end

  @doc "The chips that are labels (what an event is about), apart from the categories."
  # def label_chips(chips), do: Enum.filter(List.wrap(chips), &(e(&1, :type, nil) == :label))
  # without the labels' parents (the "Events" label, the top "Labels"), which the facets count every labelled event towards, as "All" stands for them
  def label_chips(chips) do
    roots = [
      Bonfire.Gatherings.EventCategories.events_label_id(),
      maybe_apply(Bonfire.Label.Labels, :top_label_id, [], fallback_return: nil)
    ]

    Enum.filter(List.wrap(chips), &(e(&1, :type, nil) == :label and id(&1) not in roots))
  end

  # (was a `layout` assign, `:list` or `:tile`; `:layout` is reserved by Phoenix, and the choice is now the preview component itself, as a feed's `custom_preview` is)
  # @list_preview Bonfire.Gatherings.Web.Preview.EventLive
  # a row: a square cover with its text beside it (`EventLive` stays the card in feeds)
  @list_preview Bonfire.Gatherings.Web.Preview.EventRowLive
  @tile_preview Bonfire.Gatherings.Web.Preview.EventTileLive

  # the component each event is shown with: the user's choice, else the flavour's (`config :bonfire_gatherings, Bonfire.Gatherings.Events, custom_preview: Bonfire.Gatherings.Web.Preview.EventTileLive`), else the card in a list
  defp event_preview(socket) do
    require Bonfire.Common.Config

    to_preview(
      Bonfire.Common.Settings.get([Bonfire.Gatherings.Events, :custom_preview], nil,
        current_user: current_user(socket)
      ) ||
        Bonfire.Common.Config.get([Bonfire.Gatherings.Events, :custom_preview], @list_preview)
    )
  end

  # the dropdown's values, or a module (only the two known ones, as a setting is user input)
  defp to_preview(preview)
       when preview in [
              @tile_preview,
              "tile",
              "Elixir.Bonfire.Gatherings.Web.Preview.EventTileLive"
            ],
       do: @tile_preview

  defp to_preview(_), do: @list_preview

  @doc "Whether events are shown as tiles (in a grid)."
  def tiles?(preview), do: preview == @tile_preview

  # @doc "The layout dropdown's menu, as `Bonfire.UI.Groups.GroupFilterMenusLive` takes it."
  # def layout_menus(preview) do
  #   [
  #     # an icon already used elsewhere, so in the compiled set (`GroupFilterMenusLive` renders it from a string)
  #     {:layout, "events_layout_menu", "ph:list-bullets", [{"list", l("List")}, {"tile", l("Tiles")}],
  #      if(tiles?(preview), do: "tile", else: "list"), "list", l("Layout")}
  #   ]
  # end
  #
  # def layout_form(preview),
  #   do: Phoenix.Component.to_form(%{"layout" => if(tiles?(preview), do: "tile", else: "list")})
  # with the map too (a page of its own, not saved), checked on the map page
  # the map only where maps can be drawn (`maps_enabled?/0`)

  @doc "Whether the instance can draw maps (`Bonfire.Geolocate.MapLive.maps_enabled?/0`), false without geolocate."
  def maps_enabled?,
    do: maybe_apply(Bonfire.Geolocate.MapLive, :maps_enabled?, [], fallback_return: false) == true

  def layout_form(preview, live_action \\ nil),
    do: Phoenix.Component.to_form(%{"layout" => layout_value(preview, live_action)})

  defp layout_value(preview, action) do
    cond do
      map_view?(action) -> "map"
      tiles?(preview) -> "tile"
      true -> "list"
    end
  end

  @doc "The filters the editor starts from: the list's own order (by start date, earliest first for upcoming, latest first for past) and that it is of events, then what the viewer applied."
  def editor_filters(time, filters, map? \\ false) do
    Map.merge(
      %{
        object_types: ["Event"],
        sort_by: :starts_at,
        sort_order: if(time == :past, do: :desc, else: :asc)
      },
      Map.new(filters)
    )
    |> Map.merge(if(map?, do: map_order(), else: %{}))
  end

  # the map's markers are kept in start order (earliest first), whatever sort was chosen in the list view
  defp map_order, do: %{sort_by: :starts_at, sort_order: :asc}

  @doc "Whether the list is in the order of the start dates, which is when its day headings make sense."
  def sorted_by_start?(time, filters), do: editor_filters(time, filters)[:sort_by] == :starts_at

  @doc "The events grouped by the day they start on (where they happen), in their order: `[{\"Friday, September 20, 2030\", events}, …]`. With `by_start?` false (another order) all of them are one group with no day."
  def by_day(events, by_start? \\ true)

  def by_day([], _by_start?), do: []
  def by_day(events, false), do: [{nil, events}]

  def by_day(events, true) do
    events
    |> Enum.chunk_by(&day_of/1)
    |> Enum.map(fn [first | _] = day_events -> {day_of(first), day_events} end)
  end

  defp day_of(event),
    do: Bonfire.Common.DatesTimes.format_day(EventLive.starts(event)) || l("Date unknown")

  @doc "An event's start day (where it happens, as its day heading) as `YYYY-MM-DD`, else nil. The list's day groups carry it so the calendar can scroll to one; the calendar's days are in the viewer's zone, so near midnight an event elsewhere may not match."
  def day_date(event) do
    with %{local: local} <- EventLive.starts(event),
         do: local |> DateTime.to_date() |> Date.to_iso8601()
  end

  @doc "The id of a day's group in the list, which the calendar's links to the day end with, so the browser scrolls to it: a day can also list events still going on from an earlier one."
  def day_anchor(date), do: "events_day_#{date}"

  @doc "The id of the group of `day_events` among the list's `groups` (`by_day/2`), nil without a date, or when an earlier group has the same one (events in several zones can alternate between two days)."
  def group_anchor([event | _], groups) do
    date = day_date(event)
    {_day, [first | _]} = Enum.find(groups, fn {_day, [other | _]} -> day_date(other) == date end)
    if date && id(first) == id(event), do: day_anchor(date)
  end

  @doc "Today, Tomorrow or Yesterday for an event's start day, else nil."
  def day_word(event), do: Bonfire.Common.DatesTimes.relative_day(EventLive.starts(event))

  @doc "An event's start day as a heading in two parts, `{lead, date}` (`Bonfire.Common.DatesTimes.day_heading/2`), or Date unknown."
  def day_heading(event),
    do:
      Bonfire.Common.DatesTimes.day_heading(EventLive.starts(event)) ||
        {l("Date unknown"), nil}

  @doc "The end of a path that keeps to the list being viewed: `/past` on the past one."
  def time_suffix(:past), do: "/past"
  def time_suffix(_upcoming), do: ""

  @doc "The username of the local topic of an FEP-8a8e category value: `MUSIC` → `music_events`."
  def category_username(category), do: String.downcase(category) <> "_events"

  # the chip a topic's username stands for, if it is one of them
  def category_of_username(nil), do: nil

  def category_of_username(ref) do
    key = ref |> String.replace_suffix("_events", "") |> String.upcase()

    if String.ends_with?(ref, "_events") and key in Bonfire.Gatherings.EventCategories.all(),
      do: key
  end

  # a choice in the layout switch, saved as the user's setting; its link does the rest (`layout_links/6`)
  def handle_event("set_layout", %{"layout" => layout}, socket) do
    preview = to_preview(layout)

    if user = current_user(socket),
      do:
        Bonfire.Common.Settings.put([Bonfire.Gatherings.Events, :custom_preview], preview,
          current_user: user
        )

    {:noreply, assign(socket, event_preview: preview, without_secondary_widgets: tiles?(preview))}
  end

  # the search goes in the URL, so it can be shared and reloaded; an empty one clears it
  def handle_event("search", %{"search" => term}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         with_query(socket.assigns.base_path, socket.assigns.address_query, %{
           "search" => blank_to_nil(term)
         })
     )}
  end

  def handle_event("toggle_filters", _params, socket) do
    {:noreply, assign(socket, filters_open: !socket.assigns.filters_open)}
  end

  def handle_event("load_more", _params, socket) do
    {:noreply, load(socket, socket.assigns.tags, e(socket.assigns, :page_info, :end_cursor, nil))}
  end

  # the sort row of the customize-feed widget (the widget's `order_options/1`)
  def handle_event("set_feed_order", %{"feed_order" => order}, socket) do
    widget = maybe_module(Bonfire.UI.Social.WidgetCustomizeFeedLive)

    case widget &&
           widget.order_filters(
             order,
             Map.put_new(
               editor_filters(socket.assigns.time, socket.assigns.filters),
               :time_span,
               socket.assigns.time
             )
           ) do
      nil ->
        {:noreply, socket}

      order_filters ->
        {:noreply, apply_filters(socket, Map.merge(socket.assigns.filters, order_filters))}
    end
  end

  # the content switches of the customize-feed widget, none of which this page shows at present (`@hidden_filters`)
  def handle_event("set_filter_overrides", %{"key" => key, "on" => on}, socket)
      when on in ["true", "false"] do
    feeds_handler = maybe_module(Bonfire.Social.Feeds.LiveHandler)

    case (feeds_handler &&
            feeds_handler.override_filters(
              key,
              on == "true",
              editor_filters(socket.assigns.time, socket.assigns.filters)
            )) || %{} do
      attrs when attrs == %{} -> {:noreply, socket}
      attrs -> {:noreply, apply_filters(socket, Map.merge(socket.assigns.filters, attrs))}
    end
  end

  # a search term with its spaces trimmed, nil when there's none
  defp blank_to_nil(term) when is_binary(term), do: Enums.filter_empty(String.trim(term), nil)
  defp blank_to_nil(_), do: nil

  # the customize-feed widget's editor sends its Apply here (the page is its parent), and its reset button a message: the list is loaded again with them
  def handle_info({Bonfire.UI.Social.FeedFiltersModalContentLive, :apply, filters}, socket) do
    filters = Map.new(filters)
    {:noreply, socket |> remember_nearby(filters) |> apply_filters(filters)}
  end

  def handle_info({Bonfire.UI.Social.WidgetCustomizeFeedLive, :reset}, socket) do
    {:noreply, apply_filters(socket, default_filters(socket, socket.assigns.event_feed))}
  end

  # the map tells its page the box in view after the user moves it (`MapLive`'s `bounds_to_parent`): the events are loaded again for it
  def handle_info({Bonfire.Geolocate.MapLive, :bounds, %{} = bounds}, socket) do
    if map_view?(socket.assigns.live_action),
      do: {:noreply, socket |> assign(map_bounds: bounds) |> load(socket.assigns.tags)},
      else: {:noreply, socket}
  end

  # Only Discover starts with the Nearby filter from the "Events near me" setting.
  defp default_filters(socket, feed_name) do
    with :explore <- feed_name,
         user when not is_nil(user) <- current_user(socket),
         %{} = nearby <- NearbyDefault.filter(socket) do
      %{nearby: nearby}
    else
      _ -> %{}
    end
  end

  # Remember only the radius picked on Discover. A typed place is for this search only.
  defp remember_nearby(socket, filters) do
    user = current_user(socket)
    new_km = e(filters, :nearby, :km, nil)

    if not is_nil(user) and socket.assigns.event_feed == :explore and
         new_km != e(socket.assigns.filters, :nearby, :km, nil),
       do: NearbyDefault.remember(user, e(filters, :nearby, nil))

    socket
  end

  # the one place the filters change: the list is loaded again, and the widget shows them
  defp apply_filters(socket, filters) do
    # dates picked in the widget, or its reset, replace those of the address, so the next link doesn't bring them back
    socket =
      if Map.take(filters, @date_filters) == Map.take(socket.assigns.filters, @date_filters),
        do: socket,
        else:
          assign(socket,
            address_dates: false,
            address_query: Map.drop(socket.assigns.address_query, ["month", "day"])
          )

    socket
    |> assign(filters: filters)
    |> assign(
      sidebar_widgets:
        sidebar_widgets(
          socket.assigns.time,
          socket.assigns.event_feed,
          filters,
          socket.assigns.tags,
          {socket.assigns.category_ref, socket.assigns.label_ref},
          socket.assigns.address_query
        )
    )
    |> load(socket.assigns.tags)
  end

  # Shows the first of these lists that has events, else the last one. The category chips load after that, for the list shown.
  # A page is rendered twice, for the browser's first load and once connected: a signed-in viewer's events load only when connected, so they are queried once (the first HTML says it is loading). Guests have no socket, so theirs are in the first HTML.
  defp show(socket, [feed_name | other_feeds], tags) do
    %{live_action: action, category_ref: category_ref, label_ref: label_ref} = socket.assigns
    time = time_of(action)
    base_path = filter_path(category_ref, label_ref, :upcoming, feed_name, map_view?(action))

    # Swap the starting filters between tabs only when the viewer left them untouched.
    filters =
      if feed_name != socket.assigns.event_feed and
           socket.assigns.filters == default_filters(socket, socket.assigns.event_feed),
         do: default_filters(socket, feed_name),
         else: socket.assigns.filters

    loading? = not is_nil(current_user(socket)) and not socket_connected?(socket)

    socket =
      assign(socket,
        loading: loading?,
        filters: filters,
        time: time,
        event_feed: feed_name,
        base_path: base_path,
        sidebar_widgets:
          sidebar_widgets(
            time,
            feed_name,
            filters,
            tags,
            {category_ref, label_ref},
            socket.assigns.address_query
          )
      )

    if loading?,
      do: socket,
      else: socket |> load(tags, socket.assigns.address_cursor) |> show_loaded(other_feeds, tags)
  end

  defp show_loaded(%{assigns: %{events: []}} = socket, [_ | _] = other_feeds, tags),
    do: show(socket, other_feeds, tags)

  defp show_loaded(socket, _other_feeds, _tags), do: socket |> load_chips() |> maybe_show_past()

  defp maybe_show_past(socket) do
    %{time: time, event_feed: feed_name, base_path: base_path} = socket.assigns

    # (the map shows what it has, and an empty map, rather than going to past events; a search with no match, or dates with no events, say so, rather than going to past events)
    if time == :upcoming and feed_name == :explore and socket.assigns.events == [] and
         not map_view?(socket.assigns.live_action) and
         not socket.assigns.address_dates and
         is_nil(socket.assigns.address_cursor) and
         is_nil(socket.assigns.search),
       do:
         socket
         |> assign_flash(:info, l("There are no upcoming events, so past events are shown."))
         |> push_patch(to: with_query(base_path <> "/past", socket.assigns.address_query)),
       else: socket
  end

  # the categories of the upcoming events, as chips: counted and cached for the instance (`Events.category_facets/2`), then kept to those the viewer may see, in the background so the events show first
  # TODO: chips for the past list too, from all past events, in a cache of their own (it changes slowly, so it can be kept longer)
  # defp load_chips(%{assigns: %{time: :past}} = socket),
  #   do: assign(socket, category_chips: Phoenix.LiveView.AsyncResult.ok([]))
  # the past list's chips are those of the past events, in a cache of their own (`Events.category_facets/2`)

  defp load_chips(socket) do
    current_user = current_user(socket)
    time = socket.assigns.time
    feed_name = socket.assigns.event_feed

    # a guest has no socket to load them later (`assign_async` only runs once connected), so theirs are in the first HTML
    if is_nil(current_user),
      do:
        assign(socket,
          category_chips:
            Phoenix.LiveView.AsyncResult.ok(list_chips(current_user, time, feed_name))
        ),
      else:
        assign_async(socket, :category_chips, fn ->
          {:ok, %{category_chips: list_chips(current_user, time, feed_name)}}
        end)
  end

  defp list_chips(current_user, time, feed_name) do
    facets =
      if feed_name == :explore,
        do: Events.category_facets(time),
        else: Events.category_facets_my(current_user, time, feed_name: feed_name)

    case facets do
      [] ->
        []

      ids ->
        visible =
          ids
          |> Bonfire.Boundaries.load_pointers(current_user: current_user, verbs: [:see])
          |> Enums.ids()

        # in the order counted (most used first), with what a chip shows
        ids = Enum.filter(ids, &(&1 in visible))

        # Bonfire.Common.Needles.list!(ids, skip_boundary_check: true)
        # |> repo().maybe_preload([:profile, :character])
        # as categories, not bare pointers, so each has its type (a label's chip goes in its own set)
        maybe_apply(
          Bonfire.Classify.Categories,
          :list_tree,
          [
            [id: ids, preload: :profile, preload: :character, preload: :tree],
            [skip_boundary_check: true, limit: length(ids)]
          ],
          fallback_return: %{edges: []}
        )
        |> e(:edges, [])
        # with their own settings (the colour and icon of a chip), one batched query
        |> repo().maybe_preload(:settings)
        |> Enum.sort_by(fn category -> Enum.find_index(ids, &(&1 == category.id)) end)
    end
  end

  defp load(socket, tags, after_cursor \\ nil) do
    opts = [
      current_user: current_user(socket),
      tags: tags,
      after: after_cursor,
      # a search narrows the list to the index's hits (nil without an index: the whole list)
      ids:
        socket.assigns.search &&
          Events.search(socket.assigns.search, current_user: current_user(socket))
    ]

    # the list and the map both go through the feed loader, so the filters of the widget apply to both
    # (was `if time == :past, do: Events.list_past(opts), else: Events.list_upcoming(opts)`)
    filters =
      if tags in [nil, []],
        do: socket.assigns.filters,
        else: Map.put(socket.assigns.filters, :tags, tags)

    # the map keeps to start order, whatever sort the viewer chose in the list view, and loads the events of the area in view (not a page of the list)
    map? = map_view?(socket.assigns.live_action)

    {filters, opts} =
      if map?,
        do: map_query(filters, opts, socket.assigns.map_bounds),
        else: {filters, opts}

    %{edges: events, page_info: page_info} =
      Events.list_by_feed(
        socket.assigns.time,
        filters,
        opts
        |> Keyword.delete(:tags)
        |> Keyword.put(:feed_name, socket.assigns.event_feed)
      )

    # what the cards show, loaded once for the page
    # events = repo().maybe_preload(events, EventLive.preloads())
    # with the names of their categories and labels, for the cards' badges (here only, not in feeds' preloads)
    events =
      repo().maybe_preload(
        events,
        # the tags' colours and icons are their own settings: a parent's colour is not loaded here, so a topic with none of its own shows its hashed one
        EventLive.card_preloads() ++
          [peered: []]
      )

    # A post and a boost can fall on different pages of Following.
    events =
      if after_cursor,
        do: Enum.uniq_by(socket.assigns.events ++ events, & &1.id),
        else: events

    socket =
      assign(socket,
        tags: tags,
        events: events,
        page_info: page_info
      )

    # the map opens on the area around the viewer's saved location, when the filters have one; once the user has moved the map, its view is theirs
    if map? and is_nil(socket.assigns.map_bounds),
      do: assign(socket, map_fit: nearby_view(e(filters, :nearby, nil))),
      else: socket
  end

  @doc "The most events the map takes (`[Bonfire.Gatherings.Events, :map_limit]`)."
  def map_limit do
    require Bonfire.Common.Config
    Bonfire.Common.Config.get([Bonfire.Gatherings.Events, :map_limit], 200)
  end

  @doc "How wide the map's view can be, in degrees of longitude, before it is not taken as a box (`[Bonfire.Gatherings.Events, :map_wide_longitude]`)."
  def map_wide_longitude do
    require Bonfire.Common.Config
    Bonfire.Common.Config.get([Bonfire.Gatherings.Events, :map_wide_longitude], 180)
  end

  # The filters and options the map loads with, in start order and capped (`map_limit/0`), one query:
  # - once the user has moved the map: the events in its box (which replaces the Nearby radius, as the box is the area now); for a view wider than `map_wide_longitude/0` no box, but the soonest events that have a place
  # - before that: those around the viewer's saved location, if the filters have a Nearby with one (events with no place are left out), else the soonest that have a place
  defp map_query(filters, opts, bounds) do
    filters = Map.merge(Map.new(filters), map_order())
    nearby = e(filters, :nearby, nil)

    filters =
      cond do
        is_map(bounds) and wide?(bounds) ->
          filters |> Map.delete(:nearby) |> Map.put(:within_bounds, %{has_place: true})

        is_map(bounds) ->
          filters |> Map.delete(:nearby) |> Map.put(:within_bounds, bounds)

        nearby_view(nearby) ->
          Map.put(filters, :nearby, Map.put(Map.new(nearby), :include_no_place, false))

        true ->
          filters |> Map.delete(:nearby) |> Map.put(:within_bounds, %{has_place: true})
      end

    {filters, opts |> Keyword.put(:limit, map_limit()) |> Keyword.put(:after, nil)}
  end

  defp wide?(%{west: west, east: east}), do: east - west >= map_wide_longitude()

  # the view that holds a Nearby filter's circle, as `MapLive` takes it, nil without a usable one
  defp nearby_view(%{} = nearby) do
    maybe_apply(
      Bonfire.Geolocate.Geolocations,
      :bounds_around,
      [e(nearby, :lat, nil), e(nearby, :long, nil), e(nearby, :km, nil)],
      fallback_return: nil
    )
  end

  defp nearby_view(_), do: nil
end
