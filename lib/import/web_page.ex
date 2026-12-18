defmodule Bonfire.Gatherings.Import.WebPage do
  @moduledoc """
  A web page that describes its events with schema.org JSON-LD (`Event`, `MusicEvent`, `TheaterEvent`…) as an import source: each event on the page comes in as an event.

  It is staged from the page's link, which is unfurled as any link in a post is (`Bonfire.Files.Media.unfurl/2`), and the `Event` items of its `json_ld` are the events. The staged events are the ones `Bonfire.Gatherings.Import.ICal` imports, with the same job, the same rules for what is left out, and the same sync, so only staging is here.

  Limitations: only what the page's JSON-LD says is read (a page that lists events only in its text has none), and a page that builds its JSON-LD with JavaScript isn't read. Alternative for a calendar that has an iCal feed: `Bonfire.Gatherings.Import.ICal`.
  """
  @behaviour Bonfire.Common.ImportModule

  use Bonfire.Common.Localise
  use Bonfire.Common.Repo
  import Bonfire.Common.Utils, only: [maybe_apply: 3, maybe_apply: 4]

  alias Bonfire.Gatherings.CalendarFeed
  alias Bonfire.Gatherings.Import.ICal

  # schema.org's `Event` and its subtypes that are something one goes to (not a series of them, a delivery, a publication or a sale)
  @event_types ~w(Event BusinessEvent ChildrensEvent ComedyEvent CourseInstance DanceEvent EducationEvent ExhibitionEvent Festival FoodEvent Hackathon LiteraryEvent MusicEvent ScreeningEvent SocialEvent SportsEvent TheaterEvent VisualArtsEvent)

  @impl true
  def import_source, do: :web_page

  @impl true
  def import_source_label, do: l("Web page with events")

  @doc """
  Claims a pasted link whose page holds at least one schema.org `Event` in its JSON-LD (score 50, below a calendar feed, which has an end, a place and recurrence the JSON-LD may lack).

  Limitation: only the pasted page is read, not the pages it links to.
  """
  @impl true
  def detect_link(link, unfurled) do
    if events_in(unfurled) != [], do: {50, link}
  end

  @doc """
  Stages the events in the JSON-LD of the page at `link`, as one item `:events`. An event that has no start, is cancelled, or ended more than the instance's `past_days` ago is left out and said so.

  Option `unfurled:` (what `Bonfire.Common.Import.detect_link/2` unfurled for the link) is used instead of fetching and unfurling the page again.

  The staged `name` is the page's title (its `<title>`, else its `og:title`), when it has one.

  Limitations: a page with no event is an error, not an empty import; the link is fetched as a link in a post is, so a page that refuses it, or an ActivityPub object, has no events here.
  """
  @impl true
  def stage_link(link, opts \\ [])

  def stage_link(link, opts) when is_binary(link) do
    link = String.trim(link)
    {unfurled, opts} = Keyword.pop(opts, :unfurled)

    with {:ok, meta} <- if(is_map(unfurled), do: {:ok, unfurled}, else: unfurl(link)),
         [_ | _] = events <- events_in(meta) do
      now = DateTime.utc_now()
      past_days = CalendarFeed.past_days()

      events
      |> Enum.map(fn event ->
        with {:ok, staged} <-
               event_attrs(event, Keyword.merge([now: now, past_days: past_days], opts)) do
          # the author is who the page matches (see `author_for/2`), kept so the import job creates the event as them
          {:ok, Map.put(staged, :author_id, with(%{id: id} <- author_for(link, event), do: id))}
        end
      end)
      |> ICal.stage_events(source: __MODULE__, name: page_title(meta))
      |> case do
        {:ok, staged} -> {:ok, Map.put(staged, :link, link)}
        other -> other
      end
    else
      [] -> {:error, l("This page has no events to import")}
      {:error, _} = error -> error
      _ -> {:error, l("Could not read this page")}
    end
  end

  def stage_link(_, _opts), do: {:error, l("Give the link of the page")}

  # the page's own title, as unfurl read it (its `<title>`, else its `og:title`)
  defp page_title(meta) do
    [[:other, "title"], [:facebook, "title"], ["other", "title"], ["facebook", "title"]]
    |> Enum.find_value(fn path ->
      case get_in(meta, path) do
        title when is_binary(title) -> if String.trim(title) != "", do: String.trim(title)
        _ -> nil
      end
    end)
  end

  @doc """
  The event for a link to an event page shared in a post, from the metadata unfurl got for the page (`meta`): `{:ok, event}` when its JSON-LD holds exactly one event with a start that isn't cancelled or long past, else `nil` (the link stays a link preview).

  The event is found by its link (kept as its canonical link) so a second post of the link reuses it, else made as the instance's service actor, not the poster (`current_user` is not the author), public as the page is, with no RSVP box (it is marked `made_from_link` in its `info`). Its ticket link stays as its participation link.

  Limitations: the page's image isn't attached; an event made here is published to the service actor's own feed as well as the public ones; a page with several events is not one (import it instead).
  """
  def event_from_link(_current_user, link, meta) when is_binary(link) do
    with [event] <- events_in(meta),
         {:ok, %{attrs: attrs, url: url}} <- event_attrs(event),
         canonical = url || link,
         nil <- find_by_link(canonical),
         %{} = author <-
           author_for(link, event) ||
             maybe_apply(
               Bonfire.Federate.ActivityPub.AdapterUtils,
               :get_or_create_service_character,
               [],
               fallback_return: nil
             ) do
      create_from_link(author, attrs, canonical)
    else
      {:ok, %{} = existing} -> {:ok, existing}
      _ -> nil
    end
  end

  def event_from_link(_, _, _), do: nil

  @doc """
  The user a page's event belongs to, when the page can be matched to one, else `nil` (the caller's fallback applies: the importer, or the service actor for a link in a post).

  In this order: an actor already known here by the event's `organizer` link (its `url`, or one of its `sameAs`), found by lookup only (`Bonfire.Me.Users.by_canonical_uri/1`), so a page can't make this instance fetch an address; else a user with a verified link on the page's host (`Bonfire.Social.Graph.Aliases.users_with_verified_link_on_host/1`). Only verified matches count: a link a user only wrote on their profile doesn't.

  Limitations: an organizer that is a local profile address isn't matched by its link; when several users have a verified link on the host, the first found is the author; the host's links are read with no index.
  """
  def author_for(link, %{} = event) when is_binary(link) do
    organizer_actor(event["organizer"]) || verified_owner(link)
  end

  def author_for(_, _), do: nil

  defp organizer_actor(organizer) do
    organizer
    |> List.wrap()
    |> Enum.flat_map(fn
      %{} = org -> List.wrap(org["url"]) ++ List.wrap(org["sameAs"])
      url when is_binary(url) -> [url]
      _ -> []
    end)
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
    |> Enum.find_value(fn url ->
      case maybe_apply(Bonfire.Me.Users, :by_canonical_uri, [url], fallback_return: nil) do
        {:ok, %{} = user} -> user
        _ -> nil
      end
    end)
  end

  defp verified_owner(link) do
    with %URI{host: host} when is_binary(host) <- URI.parse(link),
         [user | _] <-
           maybe_apply(Bonfire.Social.Graph.Aliases, :users_with_verified_link_on_host, [host],
             fallback_return: []
           ) do
      user
    else
      _ -> nil
    end
  end

  defp find_by_link(link) do
    with %{id: id} <-
           maybe_apply(Bonfire.Federate.ActivityPub.Peered, :get_by_uri, [link],
             fallback_return: nil
           )
           |> ok_value(),
         %Bonfire.Gatherings.Event{} = event <- repo().get(Bonfire.Gatherings.Event, id) do
      {:ok, repo().preload(event, [:post_content, :time_span, :extra_info])}
    else
      _ -> nil
    end
  end

  defp ok_value({:ok, value}), do: value
  defp ok_value(other), do: other

  # TODO: keep it out of the service actor's own feed, which needs an option on the fan-out of feeds (`Bonfire.Social.Feeds.fan_out_feeds/6` always adds the creator's outbox)
  defp create_from_link(author, attrs, link) do
    attrs =
      Map.update(
        attrs,
        :extra_info,
        %{info: %{"made_from_link" => true}},
        &put_in(&1, [:info, "made_from_link"], true)
      )

    case Bonfire.Gatherings.Events.create(
           current_user: author,
           event_attrs: attrs,
           boundary: "public",
           membership: "open"
         ) do
      {:ok, event} ->
        case maybe_apply(Bonfire.Federate.ActivityPub.Peered, :save_canonical_uri, [event, link]) do
          {:ok, _} ->
            :ok

          other ->
            warn(
              other,
              "Could not save where an event made from a link came from, so linking it again may duplicate it"
            )
        end

        {:ok, event}

      other ->
        warn(other, "Could not make an event from a link")
        nil
    end
  end

  defdelegate materialize(staged, keys, opts), to: ICal

  defdelegate sync_gone(subscription, staged, opts), to: ICal

  defp unfurl(link) do
    case Bonfire.Files.Media.unfurl(link) do
      {:ok, %{} = meta} when not is_struct(meta) -> {:ok, meta}
      {:ok, _object} -> {:ok, %{}}
      other -> {:error, other}
    end
  end

  @doc """
  The `Event` items (and the schema.org subtypes of it that are something one goes to, eg. `MusicEvent`) in the JSON-LD of a page, as unfurl keeps it in the page's metadata (`json_ld`, or the metadata of a saved link, with string keys): a list of items, or one, with items that may be inside a `@graph`, or in the `itemListElement` of an `ItemList` (a `ListItem`'s `item`, or an element that is itself an event).

  Limitations: an `ItemList` often holds only the featured events of a page, not all of them; an item that a `ListItem` gives only as a link isn't followed;an `EventSeries`, which holds no date of its own, is not an event here; a type given as a link (`https://schema.org/Event`) isn't matched. Alternative for any structured data: none.
  """
  def events_in(%{} = item) when is_map_key(item, "@type") or is_map_key(item, "@graph"),
    do: items(item)

  def events_in(%{} = meta) when not is_struct(meta),
    do: meta |> Map.get(:json_ld, Map.get(meta, "json_ld")) |> items()

  def events_in(json_ld), do: items(json_ld)

  defp items(list) when is_list(list), do: Enum.flat_map(list, &items/1)

  defp items(%{"@graph" => graph} = item),
    do: items(graph) ++ if(event?(item), do: [item], else: [])

  defp items(%{"itemListElement" => elements} = item) when not is_struct(item),
    do:
      items(Enum.map(List.wrap(elements), &list_item/1)) ++ if(event?(item), do: [item], else: [])

  defp items(%{} = item) when not is_struct(item), do: if(event?(item), do: [item], else: [])
  defp items(_), do: []

  # a `ListItem` holds its thing as `item`; any other element is the thing itself
  defp list_item(%{"@type" => "ListItem", "item" => item}), do: item
  defp list_item(element), do: element

  defp event?(%{"@type" => type}), do: type |> List.wrap() |> Enum.any?(&(&1 in @event_types))
  defp event?(_), do: false

  @doc """
  The attrs for `Bonfire.Gatherings.Events.create/1` from one JSON-LD event, with where it came from: `{:ok, %{attrs:, url:, uid:, image:, version:, ends_at:, recurring?:}}`, as `Bonfire.Gatherings.Import.ICal.event_attrs/2` gives for a `VEVENT`, or `{:skip, reason}` with `:no_start` (an event needs a start), `:cancelled` (its `eventStatus`) or `:past` (it ended more than `past_days` days before `now`).

  Options: `now` (a `DateTime`, default the current time) and `past_days` (default 15).

  `name` is the name, `description` the body, `startDate` and `endDate` the time (an end that isn't after the start is no end), `location` the place (its name, then its address, as text), `url` the event's link, kept as its canonical link, and `offers`' first `url` (else `url`) its participation link. `image` is the first image link. Limitations: times are taken in the offset they give, or as UTC when they give none, and no time zone is kept; an event with no `url` has no link to be found again by, so importing it twice duplicates it; the description is used as given, not converted from HTML or Markdown. Alternative for a calendar with a feed: `Bonfire.Gatherings.Import.ICal`.
  """
  def event_attrs(%{} = event, opts \\ []) do
    now = opts[:now] || DateTime.utc_now()
    past_days = opts[:past_days] || 15
    start = datetime(event["startDate"])
    end_ = datetime(event["endDate"])
    end_ = if start && end_ && DateTime.compare(end_, start) == :gt, do: end_
    ends_at = end_ || start

    cond do
      is_nil(start) ->
        {:skip, :no_start}

      cancelled?(event) ->
        {:skip, :cancelled}

      DateTime.compare(ends_at, DateTime.add(now, -past_days, :day)) == :lt ->
        {:skip, :past}

      true ->
        url = blank(event["url"])
        link = participation_link(event) || url
        place = place(event["location"])
        body = blank(event["description"])

        {:ok,
         %{
           attrs:
             %{
               post_content: %{name: blank(event["name"]), html_body: body},
               time_span: %{has_beginning: start, has_end: end_, timezone: nil}
             }
             |> put_unless_nil(:place, place)
             |> put_unless_nil(
               :extra_info,
               link && %{info: %{"external_participation_url" => link}}
             ),
           url: url,
           uid: nil,
           image: image(event["image"]),
           version: "#{:erlang.phash2({event["name"], body, start, end_, place, link})}",
           ends_at: ends_at,
           recurring?: false
         }}
    end
  end

  defp cancelled?(%{"eventStatus" => status}) when is_binary(status),
    do: String.ends_with?(status, "EventCancelled")

  defp cancelled?(_), do: false

  # the first offer's link (the ticket page), when it has one
  defp participation_link(%{"offers" => offers}) do
    offers
    |> List.wrap()
    |> Enum.find_value(fn
      %{"url" => url} -> blank(url)
      _ -> nil
    end)
  end

  defp participation_link(_), do: nil

  # the place's name, then its address, as the text `Events.create/1` makes a place from (a link there becomes the online address)
  defp place(location) when is_list(location), do: location |> List.first() |> place()
  defp place(location) when is_binary(location), do: blank(location)

  defp place(%{"@type" => "VirtualLocation", "url" => url}), do: blank(url)

  defp place(%{} = location) do
    address =
      case location["address"] do
        %{} = postal ->
          for key <- ~w(streetAddress addressLocality addressRegion postalCode addressCountry),
              is_binary(postal[key]),
              do: postal[key]

        text ->
          [text]
      end

    [location["name"] | address]
    |> Enum.map(&blank/1)
    |> Enum.reject(&is_nil/1)
    # a part already said by one before it (a street address that ends with the town) isn't said twice
    |> Enum.reduce([], fn part, parts ->
      if Enum.any?(parts, &String.contains?(String.downcase(&1), String.downcase(part))),
        do: parts,
        else: parts ++ [part]
    end)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, ", ")
    end
  end

  defp place(_), do: nil

  # a link, a list of them, or an `ImageObject`
  defp image(image) when is_list(image), do: image |> List.first() |> image()
  defp image(%{"url" => url}), do: image(url)

  defp image(image) when is_binary(image) do
    case blank(image) do
      "http" <> _ = url -> url
      _ -> nil
    end
  end

  defp image(_), do: nil

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  # a date with a time and an offset, or with no offset (taken as UTC), or only a date (midnight UTC)
  defp datetime(value) when is_binary(value) do
    value = String.trim(value)

    with {:error, _} <- DateTime.from_iso8601(value),
         {:error, _} <- NaiveDateTime.from_iso8601(value) |> to_utc(),
         {:error, _} <- Date.from_iso8601(value) |> date_to_utc() do
      nil
    else
      {:ok, datetime, _offset} -> datetime
      {:ok, %DateTime{} = datetime} -> datetime
    end
  end

  defp datetime(_), do: nil

  defp to_utc({:ok, naive}), do: {:ok, DateTime.from_naive!(naive, "Etc/UTC")}
  defp to_utc(error), do: error

  defp date_to_utc({:ok, date}), do: {:ok, DateTime.new!(date, ~T[00:00:00], "Etc/UTC")}
  defp date_to_utc(error), do: error

  defp blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp blank(_), do: nil
end
