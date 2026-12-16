defmodule Bonfire.Gatherings.Calendar do
  @moduledoc """
  An event for calendars: whether it lasts whole days, the "Add to calendar" links of the web calendars, and its iCalendar (ICS) file.
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo

  alias Bonfire.Common.DatesTimes
  alias Bonfire.Common.Enums
  alias Bonfire.Common.Settings.OrderedSubset
  alias Bonfire.Common.Text
  alias Bonfire.Common.URIs

  @doc """
  Reads the event with this id as the viewer may see it (`current_user` in `opts`, none for a guest), with what `links/1` and `to_ics/1` read loaded: `{:ok, event}`, or `{:error, :not_found}` for an id that is no event or one the viewer may not read (the two are not told apart).
  """
  def read(id, opts \\ []) when is_binary(id) do
    opts = Keyword.put(opts, :preload, [:with_post_content, :with_object_peered])

    with {:ok, %Bonfire.Gatherings.Event{} = event} <- Bonfire.Gatherings.Events.read(id, opts) do
      {:ok,
       repo().maybe_preload(
         event,
         ics_preloads(),
         Keyword.take(opts, [:current_user])
       )}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "What `to_ics/2` reads of an event, for the callers to preload: the card's data (`Bonfire.Gatherings.Web.Preview.EventLive.preloads/0`) and the creator (`created.creator` with their `profile`, `shared_user`, which tells a person from an organisation in their URL, and `character.peered`) for the organizer. Cost: the preload is batched, so it adds the same 6 queries (`created`, `creator`, `profile`, `shared_user`, `character`, `peered`) for one event or for a whole page of them, and one row of each for every different creator."
  def ics_preloads,
    do:
      Bonfire.Gatherings.Web.Preview.EventLive.preloads() ++
        [created: [creator: [:profile, :shared_user, character: [:peered]]]]

  @doc """
  Whether the event lasts whole days, in its own time zone (`time_span.timezone`, else UTC): it starts at midnight and ends at midnight, or the last minute of a day, or has no end (`DatesTimes.all_day?/2`). Reads the event's `time_span` as loaded; it loads nothing, so an event with none loaded is not all day. An event with no start is not all day.
  """
  def all_day?(object) do
    DatesTimes.all_day?(own_wall(object, :has_beginning), own_wall(object, :has_end))
  end

  @doc """
  The links of the "Add to calendar" menu (`providers/0`), as a map by provider id, or `nil` for an event with no start. An `:ics` item links to the event's ICS file (for Apple Calendar, Thunderbird, the Outlook desktop app and the like). Each web calendar's opens the calendar's own form for a new event, filled in with the event's name, its description in plain text (cut at a word to `[Bonfire.Gatherings.Calendar, :link_description_length]` characters, 1000 by default, as a URL has a length limit; the ICS file keeps it whole) followed by its URL, its place (name and address, else its online address), and when it happens (Proton's has no time parameters, so none).

  The times are in UTC (Google, Outlook), so each calendar shows them in the viewer's zone. Yahoo and AOL read the times as the clock of whoever opens the link, so they get the event's own clock, or the viewer's when `opts` has `client_timezone` (a zone name, known for a signed-in viewer). An all-day event gives days instead, with the day after the last as its end (Yahoo: one day as a duration, several as a start and an end, which it shows as a timed event). Those calendars need an end: for an event with no end, it is the start plus `default_duration` (`[Bonfire.Gatherings.Calendar, :default_duration]`, an hour by default), where its ICS file (`to_ics/1`) has none.

  Reads the event's `post_content`, `time_span`, `primary_geolocation` (with its `geolocation`) and `extra_info` as loaded (what `Bonfire.Gatherings.Web.Preview.EventLive.preloads/0` loads) and the event's page URL (a remote event's own, so `:peered` too); it loads nothing.
  """
  def links(event, opts \\ []) do
    with %{} = data <- link_data(event, opts) do
      Map.new(providers(), &{&1.id, build(&1, data)})
    end
  end

  @doc """
  The items of the "Add to calendar" menu, from the config (`[Bonfire.Gatherings.Calendar, :providers]`, in the order shown): maps with `id`, `name`, `format`, a web calendar's `url`, and an optional `group` (items with the same one share a submenu of that name), as described there. An instance or an extension adds a calendar, takes one out, or regroups them by setting that list, with no code (for a calendar that takes a format of its own, `{Module, :function}`).
  """
  def providers, do: Config.get([__MODULE__, :providers], [])

  @doc """
  The providers the viewer's "Add to calendar" menu shows, in the order they chose: the setting `[Bonfire.Gatherings.Calendar, :menu]` (the ids of the shown providers, in order; a member's own, else the instance's), or every provider in the configured order when none is saved. A provider with `fixed: true` is always shown at its place in the configured list. An id saved that is no longer a provider is skipped, and a provider added to the config after a list was saved is hidden for whoever saved it, until they show it in their settings. A guest has the instance's.

  `context` is as for `Settings.get/3` (a `current_user`, or the assigns' `__context__`). Reads the settings already loaded: no query, and a call per render.
  """
  def menu_providers(context \\ nil) do
    all = providers()

    case Settings.declare_and_get(
           [
             name: l("Calendar menus"),
             description:
               l(
                 "For \"Add to calendar\" on an event and \"Subscribe in calendar\". Choosing an item in a menu moves it to the top of your own list."
               ),
             scopes: [:user, :instance],
             type: {:ordered_subset, {Bonfire.Gatherings.Calendar, :menu_options}}
           ],
           [Bonfire.Gatherings.Calendar, :menu],
           nil,
           context
         ) do
      saved ->
        by_id = Map.new(all, &{to_string(&1.id), &1})

        saved
        |> OrderedSubset.arrange(Enum.map(all, & &1.id), fixed_ids(all))
        |> Enum.map(&Map.fetch!(by_id, &1))
    end
  end

  # an item with `fixed: true` is always shown, at its place in the configured list
  defp fixed_ids(providers), do: for(%{fixed: true, id: id} <- providers, do: id)

  @doc "The options of the menu setting, as `{id, name}` for each of `providers/0` in the configured order (the settings page lists them as the shown and hidden items), `{id, name, :fixed}` for one with `fixed: true`. `context` is unused."
  def menu_options(_context),
    do:
      Enum.map(providers(), fn
        %{fixed: true} = provider -> {to_string(provider.id), provider_name(provider), :fixed}
        provider -> {to_string(provider.id), provider_name(provider)}
      end)

  @doc """
  Moves the provider with this id (text or atom) to the top of the signed-in viewer's own saved menu order (`menu_providers/1`), as a click on its item does. It changes nothing for a guest (no settings), for an id the viewer's menu doesn't show, for a `fixed` provider, or for the one that is already first of those that can move, so those cost nothing. The saved list holds only the providers that can move. Otherwise one settings write at user scope (the instance's list stays as it was): an upsert of the member's settings row, and the cached settings of the member are updated. Returns `:ok`, or `{:error, reason}` when the write is refused.
  """
  def move_to_top(provider_id, context) do
    id = to_string(provider_id)
    fixed = providers() |> fixed_ids() |> Enum.map(&to_string/1)
    ids = context |> menu_providers() |> Enum.map(&to_string(&1.id)) |> Kernel.--(fixed)
    user = current_user(context)

    if is_nil(user) or id not in ids or hd(ids) == id do
      :ok
    else
      case Settings.put_raw(
             [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :menu],
             [id | ids -- [id]],
             scope: :user,
             current_user: user
           ) do
        {:error, _} = error -> error
        _ -> :ok
      end
    end
  end

  @doc """
  The items of the "Subscribe in calendar" menu for a calendar feed, as `[{provider, href}]` in the viewer's order (`menu_providers/1`, so the same setting and order as "Add to calendar"): each provider that has a `subscribe` format (see `providers/0`), then "Copy link" (`%{id: :copy}`, not a provider: it is always last, and its href is `url` itself).

  `url` is the feed's absolute `https://` ICS URL (a signed-in user's carries their token: see `Bonfire.UI.Social.FeedController.feed_path/4`), `name` is what the calendar is called, and `context` is as for `menu_providers/1`. A provider's `subscribe` format gives: `:webcal` the URL with the `webcal://` scheme (Apple Calendar, Thunderbird and most other apps), `:google` Google's page with that `webcal://` URL as its `cid`, `:outlook` Outlook's "add from web" page on the host of the provider's `url`, with the feed's URL and name.

  Limitations: Google's and Outlook's subscribe links are not documented by them, so they can change; a calendar that takes neither a `webcal://` URL nor a link of its own (Nextcloud, Proton, Fastmail and others) is reached by "Copy link". The first item (`:ics`) is labelled "External app" here. Cost: no query, a settings read as `menu_providers/1`; a link per item.
  """
  def subscribe_links(url, name, context \\ nil) do
    webcal = webcal_url(url)

    items =
      for provider <- menu_providers(context),
          href = subscribe_href(provider[:subscribe], provider, url, webcal, name),
          do: {subscribe_label(provider), href}

    items ++ [{%{id: :copy, label: l("Copy link")}, url}]
  end

  defp subscribe_href(:webcal, _provider, _url, webcal, _name), do: webcal

  defp subscribe_href(:google, provider, _url, webcal, _name),
    do: provider_url(provider, "/calendar/render", cid: webcal)

  defp subscribe_href(:outlook, provider, url, _webcal, name),
    do: provider_url(provider, "/calendar/0/addfromweb", url: url, name: name)

  defp subscribe_href(_none, _provider, _url, _webcal, _name), do: nil

  # the provider's own host, with the path and query of the subscribe link
  defp provider_url(%{url: url}, path, params),
    do:
      url
      |> URI.parse()
      |> Map.merge(%{path: path, query: nil, fragment: nil})
      |> URIs.append_params_uri(params)
      |> to_string()

  defp webcal_url(url),
    do: url |> URI.parse() |> Map.merge(%{scheme: "webcal", port: nil}) |> to_string()

  # the first item is for apps in general, rather than a download as on an event
  defp subscribe_label(%{id: :ics} = provider), do: Map.put(provider, :label, l("External app"))
  defp subscribe_label(provider), do: provider

  @doc "The name of a provider to show: its `label` when it has one (the items made by `subscribe_links/3`), else the one it is configured with, since brand names are not translated. A name that is a phrase is localised by its id: \"Work or school\" (`:outlook_work`), \"Desktop app\" (`:outlook_desktop`) and \"Download iCal\" (`:ics`)."
  def provider_name(%{label: label}), do: label
  def provider_name(%{id: :outlook_work}), do: l("Work or school")
  def provider_name(%{id: :outlook_desktop}), do: l("Desktop app")
  def provider_name(%{id: :ics}), do: l("Download iCal")
  def provider_name(%{name: name}), do: name
  def provider_name(%{id: id}), do: to_string(id)

  # what each format needs of the event, read once
  defp link_data(event, opts) do
    with %DateTime{} = starts <- starts_at(event) do
      description = description(event)

      %{
        title: title(event),
        description: description,
        # cut, so the six links of a page stay short enough for browsers and calendars to take
        details:
          [Text.sentence_truncate(description, link_description_length(), "…"), event_url(event)]
          |> Enum.reject(&Text.blank?/1)
          |> Enum.join("\n\n"),
        location: location(event),
        starts: starts,
        ends: ends_at(event, starts),
        all_day: if(all_day?(event), do: all_day_dates(event)),
        # the zone Yahoo's clock times are read in: the viewer's, else the event's
        zone: Keyword.get(opts, :client_timezone) || e(event, :time_span, :timezone, nil),
        # `Bonfire.Gatherings.Web.CalendarController.download/2`
        ics_path: "/events/#{id(event)}/calendar.ics"
      }
    else
      _ -> nil
    end
  end

  defp build(%{format: {module, function}} = provider, data),
    do: apply(module, function, [provider, data])

  defp build(%{format: :ics}, data), do: data.ics_path

  defp build(%{format: :google} = provider, data) do
    dates =
      case data.all_day do
        {first, last_exclusive} ->
          "#{Date.to_iso8601(first, :basic)}/#{Date.to_iso8601(last_exclusive, :basic)}"

        nil ->
          "#{DateTime.to_iso8601(data.starts, :basic)}/#{DateTime.to_iso8601(data.ends, :basic)}"
      end

    provider.url
    |> URIs.append_params_uri(
      action: "TEMPLATE",
      text: data.title,
      dates: dates,
      details: data.details,
      location: data.location
    )
    |> to_string()
  end

  defp build(%{format: :outlook} = provider, data) do
    times =
      case data.all_day do
        {first, last_exclusive} ->
          [
            allday: "true",
            startdt: Date.to_iso8601(first),
            enddt: Date.to_iso8601(last_exclusive)
          ]

        nil ->
          [startdt: DatesTimes.to_iso8601(data.starts), enddt: DatesTimes.to_iso8601(data.ends)]
      end

    provider.url
    |> URIs.append_params_uri(
      [subject: data.title, body: data.details, location: data.location] ++ times
    )
    |> to_string()
  end

  # Yahoo (and AOL, which takes the same) reads the times as the clock of whoever opens the link and ignores a `Z`, so they are written as the viewer's or the event's clock; it ignores `DUR` once there is an `ET`
  defp build(%{format: :yahoo} = provider, data) do
    times =
      case data.all_day do
        {first, last_exclusive} ->
          if Date.add(first, 1) == last_exclusive,
            do: [ST: Date.to_iso8601(first, :basic), DUR: "allday"],
            else: [
              ST: Date.to_iso8601(first, :basic),
              ET: Date.to_iso8601(last_exclusive, :basic)
            ]

        nil ->
          [ST: wall(data.starts, data.zone), ET: wall(data.ends, data.zone)]
      end

    provider.url
    |> URIs.append_params_uri(
      [TITLE: data.title, DESC: data.details, in_loc: data.location] ++ times
    )
    |> to_string()
  end

  # Proton has no time parameters
  defp build(%{format: :proton} = provider, data) do
    provider.url
    |> URIs.append_params_uri(
      title: data.title,
      location: data.location,
      description: data.details
    )
    |> to_string()
  end

  defp build(_provider, _data), do: nil

  defp wall(%DateTime{} = utc, zone),
    do:
      DatesTimes.wall_time(utc, zone).local
      |> DateTime.to_naive()
      |> NaiveDateTime.to_iso8601(:basic)

  @doc """
  An event, or a list of events, as an iCalendar file (RFC 5545): a `VCALENDAR` (`METHOD:PUBLISH`) with a `VEVENT` for each event that has a start, so the same function serves the file of one event and a calendar to subscribe to. Returns the file as a binary.

  Each `VEVENT` has a `UID` that stays the same: the event's canonical URI (`URIs.canonical_url/1`: the origin's URL for a remote event, ours for a local one), so the same federated event has the same UID from every instance. It has an `ORGANIZER` as iTIP requires of a published event (RFC 5546 section 3.2.1) and no `ATTENDEE`: the creator's profile URL (their own for a remote creator) with their name as `CN`, the URL alone for a creator with no name, and none for an event whose creator is not loaded (`ics_preloads/0`, which costs 6 batched queries). It also has a `DTSTAMP` (when the event was made, so the file only changes when the event does), `DTSTART` and `DTEND` in UTC, `SUMMARY`, `DESCRIPTION` as plain text, `LOCATION` (as in `links/1`), `GEO` when the place has coordinates, and `URL`. An all-day event has dates instead, with the day after the last as `DTEND`. An event with no end has no `DTEND` (RFC 5545 reads it as an instant, or for dates as one day), where `links/1` adds a default length.

  Limitations: the UID changed from the earlier `<id>@<host>`, so calendars already subscribed replace each event once, and importing an older download again duplicates it. The organizer is a profile URL rather than a mailto address, so an app that wants an email to reply to has none. Times are always UTC (no `VTIMEZONE`), which is right for one-off events but would show recurring events at the wrong hour across a daylight saving change. The `ical` library ends lines with CRLF and folds them at 75 octets, without splitting a UTF-8 character (always on, with no option to turn it off). It also escapes `,` and `;` in `URL`. Reads the same loaded data as `links/1`.

  Options, for a calendar to subscribe to: `name` is the calendar's name (`NAME` from RFC 7986, and `X-WR-CALNAME`, which most apps show for the subscription; text only, `,` `;` and `\\\\` are escaped), and `refresh` (`true`) adds how often to fetch it again (`REFRESH-INTERVAL` and `X-PUBLISHED-TTL`), from `[Bonfire.Gatherings.Calendar, :refresh_interval]` (6 hours by default). This is only a hint: apps decide for themselves (Google fetches about daily whatever it says, Thunderbird every 30 minutes). Without options the file has neither, as for one event.
  """
  def to_ics(events, opts \\ []) do
    %ICal{
      method: "PUBLISH",
      events: events |> List.wrap() |> Enum.flat_map(&ics_event/1),
      custom_properties: ics_headers(opts)
    }
    |> ICal.set_vendor("Bonfire")
    |> ICal.to_ics()
    |> IO.iodata_to_binary()
  end

  # the name as the standard `NAME` (RFC 7986) and as `X-WR-CALNAME`, which older apps read
  defp ics_headers(opts) do
    name = ics_text(opts[:name])

    %{}
    |> Enums.maybe_put("NAME", name)
    |> Enums.maybe_put("X-WR-CALNAME", name)
    |> Map.merge(if opts[:refresh], do: refresh_headers(), else: %{})
  end

  defp ics_text(nil), do: nil

  defp ics_text(name),
    do: %{
      params: %{},
      value:
        name
        |> to_string()
        |> String.replace(~r{([\\,;])}, "\\\\\\g{1}")
        |> String.replace(~r{\r?\n}, " ")
    }

  # as the duration `PT6H` (RFC 5545) and, for the apps that read the older header, the same as `X-PUBLISHED-TTL`
  defp refresh_headers do
    duration =
      "PT#{max(div(Config.get([__MODULE__, :refresh_interval], to_timeout(hour: 6)), 60_000), 1)}M"

    %{
      "REFRESH-INTERVAL" => %{params: %{"VALUE" => "DURATION"}, value: duration},
      "X-PUBLISHED-TTL" => %{params: %{}, value: duration}
    }
  end

  defp ics_event(event) do
    with %DateTime{} = starts <- starts_at(event) do
      {dtstart, dtend} =
        if all_day?(event) do
          {first, last_exclusive} = all_day_dates(event)
          {first, if(given_end?(event), do: last_exclusive)}
        else
          {starts, if(given_end?(event), do: ends_at(event, starts))}
        end

      [
        %ICal.Event{
          uid: URIs.canonical_url(event),
          dtstamp: DatesTimes.date_from_pointer(event) || DateTime.utc_now(),
          dtstart: dtstart,
          dtend: dtend,
          summary: title(event),
          description: description(event),
          location: location(event),
          geo: coordinates(event),
          url: event_url(event),
          custom_properties: organizer(event)
        }
      ]
    else
      _ -> []
    end
  end

  # the creator's profile URL as the calendar address (RFC 5545 section 3.3.3 takes any URI, so no email), named by `CN` when they have a name; none for an event whose creator is not loaded
  defp organizer(event) do
    with %{} = creator <- e(event, :created, :creator, nil),
         url when is_binary(url) <- URIs.canonical_url(creator) do
      params =
        case e(creator, :profile, :name, nil) do
          name when is_binary(name) and name != "" -> %{"CN" => name}
          _ -> %{}
        end

      %{"ORGANIZER" => %{params: params, value: url}}
    else
      _ -> %{}
    end
  end

  defp given_end?(event), do: match?(%DateTime{}, e(event, :time_span, :has_end, nil))

  defp coordinates(event) do
    geo = e(event, :primary_geolocation, :geolocation, nil)

    with %{} <- geo,
         geo = Bonfire.Geolocate.Geolocations.populate_coordinates(geo),
         lat when is_number(lat) <- e(geo, :lat, nil),
         long when is_number(long) <- e(geo, :long, nil) do
      {lat / 1, long / 1}
    else
      _ -> nil
    end
  end

  # in UTC and to the second, as every format writes them
  defp starts_at(event) do
    case e(event, :time_span, :has_beginning, nil) do
      %DateTime{} = starts ->
        starts |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second)

      _ ->
        nil
    end
  end

  defp ends_at(event, starts) do
    case e(event, :time_span, :has_end, nil) do
      %DateTime{} = ends -> DateTime.shift_zone!(ends, "Etc/UTC")
      _ -> DateTime.add(starts, default_duration(), :millisecond)
    end
    |> DateTime.truncate(:second)
  end

  defp default_duration,
    do: Config.get([__MODULE__, :default_duration], to_timeout(hour: 1))

  defp link_description_length,
    do: Config.get([__MODULE__, :link_description_length], 1000)

  # the first day, and the day after the last (a span ending at midnight already ends the day before)
  defp all_day_dates(event) do
    first = own_wall(event, :has_beginning).local |> DateTime.to_date()

    last_exclusive =
      case own_wall(event, :has_end) do
        %{local: ends} ->
          date = DateTime.to_date(ends)
          if {ends.hour, ends.minute, ends.second} == {0, 0, 0}, do: date, else: Date.add(date, 1)

        _ ->
          Date.add(first, 1)
      end

    if Date.compare(last_exclusive, first) == :gt,
      do: {first, last_exclusive},
      else: {first, Date.add(first, 1)}
  end

  defp own_wall(object, key),
    do:
      DatesTimes.wall_time(e(object, :time_span, key, nil), e(object, :time_span, :timezone, nil))

  # the name is stored as HTML (`Bonfire.Social.PostContents`), so an apostrophe is `&#39;`
  defp title(event),
    do:
      e(event, :post_content, :name, nil)
      |> Text.markdown_to_text()
      |> Enums.filter_empty(l("Untitled event"))

  # the body, else the summary: as the event's page shows it, in plain text with its paragraphs
  defp description(event) do
    case e(event, :post_content, :html_body, nil) do
      body when body in [nil, ""] -> e(event, :post_content, :summary, nil)
      body -> body
    end
    |> Text.markdown_to_text()
    |> Enums.filter_empty(nil)
  end

  # a remote event's own page, else its page here
  defp event_url(event),
    do: URIs.permalink(event) || URIs.url_path(event)

  # the place's name and address, else the online address
  defp location(event) do
    geo = e(event, :primary_geolocation, :geolocation, nil)

    case [e(geo, :name, nil), e(geo, :mappable_address, nil)]
         |> Enum.reject(&Text.blank?/1)
         |> Enum.uniq()
         |> Enum.join(", ") do
      "" ->
        event
        |> e(:extra_info, :info, nil)
        |> Bonfire.Gatherings.Event.web_urls()
        |> Map.get("online_address")

      place ->
        place
    end
  end
end
