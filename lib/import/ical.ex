defmodule Bonfire.Gatherings.Import.ICal do
  @moduledoc """
  An iCalendar file (`.ics`) as an import source, and the op that imports one of its events as an event.

  A file can hold one event (as a Facebook export does) or a whole calendar with hundreds. Staging parses it with `ICal.from_binary/1`, so a broken file is an error rather than an empty import, and writes each event it will import to its own file in the staged dir (`events/<n>.term`) with an index of them (`events_index.term`), so materializing and each job read only what they need.

  Limitations: the file is read whole into memory, an event that changes one occurrence of a recurring event (a `RECURRENCE-ID`) comes in as an event of its own, and a start with no time zone (a floating time) is taken as UTC.
  """
  @behaviour Bonfire.Common.ImportModule

  use Bonfire.Common.Localise
  use Bonfire.Common.Repo
  import Bonfire.Common.Utils, only: [maybe_apply: 3, maybe_apply: 4]

  alias Bonfire.Common.Import
  alias Bonfire.Gatherings.CalendarFeed
  alias Bonfire.Gatherings.Events

  @op "ical_event_import"

  @impl true
  def import_source, do: :ical

  @impl true
  def import_source_label, do: l("Calendar (iCal)")

  @impl true
  def import_ops, do: [@op]

  @impl true
  def import_op_label(@op), do: l("Event")
  def import_op_label(_), do: nil

  @impl true
  def import_op_phrase(@op), do: l("Importing event")
  def import_op_phrase(_), do: nil

  @doc """
  Claims a Meetup group's link (`meetup.com/<group>/` or `/<group>/events/`, score 95: its feed has the end times the page's JSON-LD lacks), a pasted link that is a calendar (a `text/calendar` answer, score 100), a page that links calendar feeds (`<link rel="alternate" type="text/calendar">`, 90 each), or that is or embeds a Google Calendar, which is read through its public iCal address (80 each calendar, as one embed can show several).

  Limitations: a Meetup group's feed is assumed from its address, not read from the page (it links none), so a private group or one with no feed fails when the feed is staged; only a `text/calendar` answer counts as a calendar file (a feed served as `text/plain` isn't recognised: choose the type by hand); a Google Calendar must be public for its iCal address to answer; a Google Calendar is read from the pasted link and the page's iframes and links.
  """
  @impl true
  def detect_link(link, unfurled) do
    answer = if unfurled[:content_type] == "text/calendar", do: [{100, link}], else: []

    feeds =
      for %{type: "text/calendar", href: href} <- List.wrap(unfurled[:feeds]), do: {90, href}

    google =
      for url <- [link | List.wrap(unfurled[:embeds]) ++ List.wrap(unfurled[:links])],
          ics <- google_ics_links(url),
          do: {80, ics}

    Enum.uniq_by(answer ++ feeds ++ google ++ meetup(link), &elem(&1, 1))
  end

  # a Meetup group's page links no feed, but every group has one at `/<group>/events/ical/` (the group name in lower case)
  defp meetup(link) do
    with %URI{host: host, path: path} when is_binary(host) and is_binary(path) <- URI.parse(link),
         true <- String.downcase(host) in ["meetup.com", "www.meetup.com"],
         [group | rest] when group != "" <- String.split(path, "/", trim: true),
         true <- rest in [[], ["events"]] do
      [{95, "https://www.meetup.com/#{String.downcase(group)}/events/ical/"}]
    else
      _ -> []
    end
  end

  # the public iCal address of each calendar a Google Calendar embed (`embed?src=<id>`, with or without `/u/<n>/` and other params) or add link (`render?cid=<id or link>`) shows
  defp google_ics_links(link) when is_binary(link) do
    with %URI{host: host, path: path, query: query} when is_binary(query) and is_binary(path) <-
           URI.parse(link),
         true <- host in ["calendar.google.com", "www.google.com"],
         [_, kind] <- Regex.run(~r{^/calendar(?:/u/\d+)?/(embed|render)$}, path) do
      key = if kind == "embed", do: "src", else: "cid"

      for {^key, value} <- URI.query_decoder(query) |> Enum.to_list(),
          value != "",
          ics = google_ics(value),
          do: ics
    else
      _ -> []
    end
  end

  defp google_ics_links(_), do: []

  # a link is its own address (`render?cid=` may hold one), an id is a public calendar's
  defp google_ics(value) do
    if value =~ ~r{^[a-z][a-z0-9+.-]*://}i,
      do: value,
      else:
        "https://calendar.google.com/calendar/ical/#{URI.encode(value, &URI.char_unreserved?/1)}/public/basic.ics"
  end

  @doc """
  Parses the `.ics` file at `path` and lists the events it would import, as one item `:events`, with a summary of the events it leaves out (no start, ended before the days kept by `Bonfire.Gatherings.CalendarFeed.past_days/1`, at the instance's value) and of the recurring ones, which come in as their next date only.

  Limitations: a file that isn't a calendar is an error; the days kept are the instance's here, and the importer's own when the events are queued. Alternative for a calendar that is kept up to date: none yet, each import is a one-off.
  """
  @impl true
  def stage(path) when is_binary(path) do
    with {:ok, data} <- File.read(path),
         {:ok, calendar} <- parse(data) do
      now = DateTime.utc_now()
      past_days = CalendarFeed.past_days()

      calendar.events
      |> Enum.map(&event_attrs(&1, now: now, past_days: past_days))
      |> stage_events(
        source: __MODULE__,
        refresh_minutes: refresh_minutes(data),
        name: calendar_name(data)
      )
    end
  end

  @doc """
  The calendar's own name, from its `X-WR-CALNAME`, with `\\,`, `\\;`, `\\n` and `\\\\` unescaped, or nil. Read from the file's text, as the parser doesn't keep it.

  Limitation: only the first `X-WR-CALNAME` of the file is read (a file of several calendars has the first's), and its parameters and any folded continuation line are not.
  """
  def calendar_name(data) when is_binary(data) do
    with [_, name] <- Regex.run(~r/^X-WR-CALNAME[^:\r\n]*:([^\r\n]*)/mi, data),
         name when name != "" <- name |> unescape_text() |> String.trim() do
      name
    else
      _ -> nil
    end
  end

  defp unescape_text(text) do
    Regex.replace(~r/\\(.)/, text, fn _, char -> if char in ["n", "N"], do: "\n", else: char end)
  end

  @doc """
  Stages events that are already in the shape `event_attrs/2` gives (a list of `{:ok, event}` or `{:skip, reason}`), the way `stage/1` does after parsing a file: each event to its own file in a new staged dir, with the index, the `:events` item and the summary. For another source of events that comes in as these jobs (eg. `Bonfire.Gatherings.Import.Spektrix`), whose own `materialize/3` is this module's.

  The "Download event images" option is offered when an event has an image, ticked when one is on a host in `expiring_image_hosts` (this module's config, subdomains included; only the staged image's own host is looked at, not where it redirects), or when `Bonfire.Files.RemoteMediaPresets` keeps a copy of public images (`:local_cache` or `:fasp_cache`; a FASP can't take an imported image, so the copy is stored here). Ticked, each image is queued on the remote media queue after its event is made; unticked, it stays a link to its origin. Limitation: the presets are asked once, at staging, for a JPEG image, not per image.

  Options: `source` (the module that staged them, kept in the staged map), `refresh_minutes` and `name` (what the staged events come from, eg. the calendar's title; kept as `name` in the staged map when it isn't blank, else the map has no `name`). A skip reason other than `:no_start`, `:past` and `:cancelled` has no summary line. Limitation: an event is found again by its `url` (kept as its canonical link) or else its `uid` (kept in its `extra_info`).
  """
  def stage_events(results, opts) do
    past_days = CalendarFeed.past_days()

    with {:ok, dir} <- Import.make_staging_dir(),
         :ok <- File.mkdir_p(Path.join(dir, "events")) do
      {index, skipped, recurring} =
        results
        |> Enum.reduce({[], %{}, 0}, fn
          {:ok, event}, {index, skipped, recurring} ->
            n = length(index) + 1
            File.write!(event_path(dir, n), :erlang.term_to_binary(event))

            entry =
              event
              |> Map.take([:url, :uid, :ends_at, :version])
              |> Map.merge(%{
                n: n,
                image?: is_binary(event.image),
                expiring_image?: expiring_image?(event.image)
              })

            {[entry | index], skipped, if(event.recurring?, do: recurring + 1, else: recurring)}

          {:skip, reason}, {index, skipped, recurring} ->
            {index, Map.update(skipped, reason, 1, &(&1 + 1)), recurring}
        end)

      index = Enum.reverse(index)
      File.write!(index_path(dir), :erlang.term_to_binary(index))
      Import.enqueue_archive_cleanup(dir)

      {:ok,
       Map.merge(
         %{
           source: opts[:source] || __MODULE__,
           dir: dir,
           refresh_minutes: opts[:refresh_minutes],
           items:
             items(
               length(index),
               Enum.any?(index, & &1.image?),
               Enum.any?(index, & &1.expiring_image?)
             ),
           summary:
             already_lines(MapSet.size(already_imported(Enum.filter(index, & &1.url), nil))) ++
               skipped_lines(skipped, past_days) ++ recurring_lines(recurring)
         },
         # a source with no name for what it staged has no `name` key
         if(is_binary(opts[:name]) and String.trim(opts[:name]) != "",
           do: %{name: String.trim(opts[:name])},
           else: %{}
         )
       )}
    end
  end

  @doc """
  Rewrites every event staged in `dir` with `fun` (staged event in, staged event out), and the version kept in the index with it, for a source whose events depend on what the person asked at import (eg. `Bonfire.Gatherings.Import.Spektrix`'s booking link). `dir` must be one staging made.

  Limitations: the events are rewritten in place, so `fun` must give the same result when run again on its own output; the event's other index fields (`url`, `uid`, `ends_at`) aren't changed by it.
  """
  def update_staged_events(dir, fun) when is_function(fun, 1) do
    if Import.staged_dir?(dir) do
      index =
        for entry <- read_index(dir) do
          path = event_path(dir, entry.n)
          event = path |> File.read!() |> :erlang.binary_to_term([:safe]) |> fun.()
          File.write!(path, :erlang.term_to_binary(event))
          Map.put(entry, :version, event[:version])
        end

      File.write!(index_path(dir), :erlang.term_to_binary(index))
      :ok
    else
      {:error, :not_a_staged_dir}
    end
  end

  @doc """
  One job per staged event, for the importer: `identifiers` are the event's link or UID, and each job's `n` says which staged event it imports.

  Events that ended before the days kept by the importer's own `past_days` setting (staging used the instance's) are left out, and said so in `skipped`. Limitation: the same days apply to every event of the import.
  """
  @impl true
  def materialize(%{dir: dir} = staged, keys, opts) do
    if :events in keys do
      cutoff = DateTime.add(DateTime.utc_now(), -CalendarFeed.past_days(opts), :day)

      {kept, past} =
        dir
        |> read_index()
        |> Enum.split_with(&(DateTime.compare(&1.ends_at, cutoff) != :lt))

      # the events this person already imported aren't queued again
      creator_id = Bonfire.Common.Enums.id(opts[:current_user])
      done = already_imported(kept, creator_id)
      {already, new} = Enum.split_with(kept, &MapSet.member?(done, &1.n))

      # a sync also updates the events of this link whose version in the feed changed
      feed = staged[:link]
      keeping? = is_binary(feed) and (opts[:keep_importing] == true or opts[:sync] == true)

      existing =
        if opts[:sync] == true and keeping?, do: synced_events(feed, creator_id), else: %{}

      updates =
        Enum.flat_map(already, fn event ->
          case existing[event.url || event.uid] do
            %{id: id, version: version}
            when not is_nil(event.version) and version != event.version ->
              [{event, id}]

            _ ->
              []
          end
        end)

      args = fn event ->
        %{
          "dir" => dir,
          "n" => event.n,
          "download_images" => opts[:download_images] == true,
          "feed" => if(keeping?, do: feed)
        }
      end

      {:ok,
       %{
         jobs:
           for {event, update_id} <- Enum.map(new, &{&1, nil}) ++ updates do
             %{
               key: :events,
               op: @op,
               identifiers: [event.url || event.uid || "event #{event.n}"],
               args:
                 if(update_id,
                   do: Map.put(args.(event), "update_id", update_id),
                   else: args.(event)
                 )
             }
           end,
         skipped:
           already_lines(length(already)) ++
             skipped_lines(
               if(past == [], do: %{}, else: %{past: length(past)}),
               CalendarFeed.past_days(opts)
             )
       }}
    else
      {:ok, %{jobs: []}}
    end
  end

  @doc """
  Creates one staged event as an event of the importer (`opts[:current_user]`), with `Bonfire.Gatherings.Events.create/1` and no boundary, so the importer's default event preset applies.

  Limitation: it reads the event staged in the dir the job names, which must be one staging made.
  """
  @impl true
  def perform_import(@op, identifier, opts) do
    args = opts[:args] || %{}
    dir = args["dir"]

    with true <- Import.staged_dir?(dir) || {:error, :not_a_staged_dir},
         n when is_integer(n) <- args["n"] || {:error, :no_event},
         {:ok, binary} <- File.read(event_path(dir, n)) do
      %{attrs: attrs, url: url, image: image} = staged = :erlang.binary_to_term(binary, [:safe])
      # what a sync needs to find the event again, and to tell that the feed changed it
      bookkeeping = %{
        "ical_version" => staged[:version],
        "imported_from" => args["feed"],
        # "" for no place, so a sync can tell a place that was never given from one not looked at
        "ical_location" => attrs[:place] || ""
      }

      case args["update_id"] do
        nil ->
          # a source may have matched the event to its author (`author_id` in the staged event), else it is the importer's
          creator = author(staged[:author_id]) || opts[:current_user]

          attrs =
            attrs
            |> put_info(bookkeeping)
            |> Map.put(
              :uploaded_media,
              image_media(creator, image, args["download_images"] == true)
            )

          create_opts =
            if creator == opts[:current_user],
              do: [current_user: creator, event_attrs: attrs],
              else: [current_user: creator, event_attrs: attrs, boundary: "public"]

          case Events.create(create_opts) do
            {:ok, event} ->
              save_link(event, url)

              if args["download_images"] == true,
                do: queue_images(attrs[:uploaded_media], opts[:current_user])

              {:ok, event}

            other ->
              Import.handle_error(@op, identifier, other)
          end

        update_id ->
          case update_event(opts[:current_user], update_id, attrs, bookkeeping) do
            {:ok, event} -> {:ok, event}
            other -> Import.handle_error(@op, identifier, other)
          end
      end
    else
      {:error, _} = e -> e
      other -> error(other, "Could not import this event")
    end
  end

  defp author(nil), do: nil

  defp author(id) do
    case maybe_apply(Bonfire.Me.Users, :by_id, [id]) do
      {:ok, user} -> user
      _ -> nil
    end
  end

  # keys with a value are added to the event's `info`, which is made if it has none
  defp put_info(attrs, extra) do
    extra = Map.reject(extra, fn {_k, v} -> is_nil(v) end)

    if extra == %{},
      do: attrs,
      else:
        Map.update(
          attrs,
          :extra_info,
          %{info: extra},
          &Map.update(&1, :info, extra, fn info -> Map.merge(info, extra) end)
        )
  end

  # the feed's version of an event replaces its name, body and time, and its place only when the feed's `LOCATION` is not the one last imported (the place is then made as the create epic makes one, by `Bonfire.Geolocate.Geolocations`)
  defp update_event(user, id, attrs, bookkeeping) do
    with %Bonfire.Gatherings.Event{} = event <-
           repo().get(Bonfire.Gatherings.Event, id) || {:error, :not_found},
         event = repo().preload(event, [:primary_geolocation, :extra_info]),
         {place_attrs, place_info} <- place_update(user, event, attrs[:place]),
         {:ok, event} <-
           Events.update(
             user,
             event,
             attrs |> Map.take([:post_content, :time_span, :extra_info]) |> Map.merge(place_attrs)
           ),
         {:ok, _} <- merge_info(event.id, Map.merge(bookkeeping, place_info)) do
      {:ok, event}
    end
  end

  # what `Events.update/4` is given for the place, and what is kept in `info` about it. A place that isn't given is removed by `Events.update/4`; an event imported before its place was kept in `info` is taken as unchanged
  defp place_update(user, event, place) do
    place = place || ""
    info = (event.extra_info && event.extra_info.info) || %{}

    cond do
      not Bonfire.Common.Extend.module_enabled?(Bonfire.Geolocate.Geolocations) ->
        {kept_place(event), %{}}

      not Map.has_key?(info, "ical_location") ->
        {kept_place(event), %{"ical_location" => place}}

      info["ical_location"] == place ->
        {kept_place(event), %{}}

      place == "" ->
        {%{}, %{"ical_location" => place, "online_address" => nil}}

      url = Bonfire.Common.URIs.web_link(place) ->
        {%{}, %{"ical_location" => place, "online_address" => url}}

      true ->
        case maybe_apply(Bonfire.Geolocate.Geolocations, :create, [
               user,
               %{name: place, mappable_address: place}
             ]) do
          {:ok, %{id: geolocation_id}} ->
            {%{primary_geolocation: %{geolocation_id: geolocation_id}},
             %{"ical_location" => place, "online_address" => nil}}

          other ->
            warn(other, "Could not make the new place of an imported event, keeping the old one")
            {kept_place(event), %{}}
        end
    end
  end

  defp kept_place(%{primary_geolocation: %{geolocation_id: geolocation_id}})
       when not is_nil(geolocation_id),
       do: %{primary_geolocation: %{geolocation_id: geolocation_id}}

  defp kept_place(_), do: %{}

  # sets the keys with a value in the event's `info`, and removes those with nil
  defp merge_info(event_id, changes) do
    case repo().get(Bonfire.Data.Identity.ExtraInfo, event_id) do
      nil ->
        {:ok, nil}

      extra_info ->
        {drop, set} = Enum.split_with(changes, fn {_k, v} -> is_nil(v) end)

        info =
          (extra_info.info || %{})
          |> Map.merge(Map.new(set))
          |> Map.drop(Enum.map(drop, &elem(&1, 0)))

        extra_info
        |> Bonfire.Data.Identity.ExtraInfo.changeset(%{info: info})
        |> repo().update()
    end
  end

  @doc """
  The events of the person (`creator_id`) that came in from the feed at `link` with a sync or a kept link, as a map from the event's link (or its UID, when it has none) to `%{id:, version:, begins_at:, hidden?:}`.

  Limitations: an event imported before the link was kept isn't in it (it has no record of the feed); a lookup of a JSON field narrowed by the creator, with no index.
  """
  def synced_events(link, creator_id) when is_binary(link) and is_binary(creator_id) do
    from(e in Bonfire.Gatherings.Event,
      join: x in assoc(e, :extra_info),
      join: c in assoc(e, :created),
      left_join: t in assoc(e, :time_span),
      where: c.creator_id == ^creator_id and fragment("?->>'imported_from'", x.info) == ^link,
      select: %{id: e.id, info: x.info, begins_at: t.has_beginning}
    )
    |> repo().all()
    |> Map.new(fn %{info: info} = row ->
      {info["ical_uid"] || info["external_participation_url"],
       %{
         id: row.id,
         version: info["ical_version"],
         begins_at: row.begins_at,
         hidden?: info["ical_gone"] == true
       }}
    end)
  end

  def synced_events(_link, _creator_id), do: %{}

  @doc """
  After a kept link is fetched again: hides the events of that link (as `synced_events/2` finds them) that start later than now and that the feed no longer lists, and shows again those it lists again that were hidden. Returns `{:ok, hidden}`.

  A past event that left the feed isn't hidden (a feed often lists only what is coming), and a feed that lists no events hides nothing, as more likely broken than emptied. Limitation: an event is only found while it still has the record of its feed (`imported_from`).
  """
  @impl true
  def sync_gone(_subscription, %{dir: dir, link: link}, opts) when is_binary(link) do
    owner = opts[:current_user]
    listed = for %{url: url, uid: uid} <- read_index(dir), into: MapSet.new(), do: url || uid

    if MapSet.size(listed) == 0 do
      warn("The calendar lists no events, so no imported event is hidden")
      {:ok, 0}
    else
      synced = synced_events(link, Bonfire.Common.Enums.id(owner))
      now = DateTime.utc_now()

      for {key, %{id: id, hidden?: true}} <- synced, MapSet.member?(listed, key) do
        maybe_apply(Bonfire.Posts, :restore_imported, [id])
        merge_info(id, %{"ical_gone" => nil})
      end

      hidden =
        for {key, %{id: id, begins_at: begins_at, hidden?: false}} <- synced,
            not MapSet.member?(listed, key),
            begins_at && DateTime.compare(begins_at, now) == :gt,
            match?({:ok, _}, maybe_apply(Bonfire.Posts, :retract_imported, [id, owner])) do
          merge_info(id, %{"ical_gone" => true})
        end

      {:ok, length(hidden)}
    end
  end

  def sync_gone(_subscription, _staged, _opts), do: {:ok, 0}

  # the event's image, attached as a link to where it is (see `Bonfire.Files.ap_receive_attachments/3`, as an imported WordPress post's media are). When the person asked for the images to be downloaded, each is queued after the event is made (`queue_images/2`); when not, the row says it stays a link, so a page loads it from its origin whatever the instance's media presets say
  defp image_media(_user, nil, _download?), do: []

  defp image_media(user, url, download?) do
    attachment = %{
      "type" => "Image",
      "url" => url,
      "mediaType" => image_type(url)
    }

    attachment =
      if download?,
        do: attachment,
        else: Map.put(attachment, Bonfire.Files.RemoteMedia.stays_link_key(), true)

    user
    |> Bonfire.Files.ap_receive_attachments(attachment, [])
    |> List.wrap()
  end

  # each image row with no file is stored by the remote media queue (`Bonfire.Files.RemoteMediaWorker`: its own queue and timeouts, a failed fetch leaves the link), for the importing user so the job shows on their status page
  defp queue_images(media, importer) do
    for %Bonfire.Files.Media{} = row <- List.wrap(media),
        Bonfire.Files.RemoteMedia.needs_file?(row) do
      Bonfire.Files.RemoteMedia.queue_local(row, user_id: Bonfire.Common.Enums.id(importer))
    end
  end

  # the type the link's extension gives; a link with no known extension (eg. an image resizing service's) is taken as `image/jpeg`, since what is staged is always an image and `Bonfire.Files` takes only exact types, not `image/*`
  defp image_type(url) do
    case MIME.from_path(URI.parse(url).path || "") do
      "image/" <> _ = type -> type
      _ -> "image/jpeg"
    end
  end

  # the link the event came from is kept as its canonical URI, which is how importing it again finds it
  defp save_link(_event, nil), do: :ok

  defp save_link(event, url) do
    case maybe_apply(Bonfire.Federate.ActivityPub.Peered, :save_canonical_uri, [event, url]) do
      {:ok, _} ->
        :ok

      other ->
        error(
          other,
          "Could not save where an imported event came from, so importing it again may duplicate it"
        )
    end
  end

  @doc """
  Which of the staged events (the index of `staged`, a list of maps with `n`, `url` and `uid`) are already here, as a `MapSet` of their `n`: one query for the links (`Bonfire.Federate.ActivityPub.Peered.list_by_canonical_uris/1`), and one for the UIDs of the events with no link.

  With `creator_id`, only that person's events count for the UIDs, since a UID is only known to be unique within one calendar's owner; with nil, anyone's do, so only call it that way with events that have a link (staging does, as it doesn't know who imports, and a UID count would tell the importer about other people's events). Limitation: there is no index on the UID, so the lookup is narrowed by creator, and a link is found whoever imported it.
  """
  def already_imported(index, creator_id) do
    linked = for %{url: url} <- index, is_binary(url), do: url
    unlinked = for %{url: nil, uid: uid} <- index, is_binary(uid), do: uid

    links =
      case maybe_apply(
             Bonfire.Federate.ActivityPub.Peered,
             :list_by_canonical_uris,
             [linked],
             fallback_return: []
           ) do
        peereds when is_list(peereds) -> MapSet.new(peereds, & &1.canonical_uri)
        _ -> MapSet.new()
      end

    uids = imported_uids(unlinked, creator_id)

    for %{n: n, url: url, uid: uid} <- index,
        (url && MapSet.member?(links, url)) || (is_nil(url) && MapSet.member?(uids, uid)),
        into: MapSet.new(),
        do: n
  end

  defp imported_uids([], _creator_id), do: MapSet.new()

  defp imported_uids(uids, creator_id) do
    from(e in Bonfire.Gatherings.Event,
      join: x in assoc(e, :extra_info),
      join: c in assoc(e, :created),
      where: fragment("?->>'ical_uid'", x.info) in type(^uids, {:array, :string}),
      select: fragment("?->>'ical_uid'", x.info)
    )
    |> then(fn query ->
      if creator_id, do: where(query, [_e, _x, c], c.creator_id == ^creator_id), else: query
    end)
    |> repo().all()
    |> MapSet.new()
  end

  defp already_lines(0), do: []

  defp already_lines(count),
    do: [
      %{
        key: l("Events"),
        reason: lp("%{count} already imported", "%{count} already imported", count, count: count)
      }
    ]

  defp read_index(dir) do
    case File.read(index_path(dir)) do
      {:ok, binary} -> :erlang.binary_to_term(binary, [:safe])
      _ -> []
    end
  end

  @doc """
  How often the calendar says it changes, in whole minutes (rounded up), from its `REFRESH-INTERVAL` (RFC 7986) or else `X-PUBLISHED-TTL`, or nil. Read from the file's text, as the parser doesn't keep either.

  Limitation: only a duration of weeks, days, hours, minutes and seconds (eg. `PT1H`) is read.
  """
  def refresh_minutes(data) when is_binary(data) do
    with [_, duration] <-
           Regex.run(
             ~r/^(?:REFRESH-INTERVAL|X-PUBLISHED-TTL)[^:\r\n]*:\s*(P[^\r\n]+?)\s*$/mi,
             data
           ),
         [_ | parts] <-
           Regex.run(
             ~r/^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/i,
             duration
           ) do
      [weeks, days, hours, minutes, seconds] =
        parts |> Enum.concat(List.duplicate("", 5)) |> Enum.take(5) |> Enum.map(&to_int/1)

      case weeks * 604_800 + days * 86_400 + hours * 3600 + minutes * 60 + seconds do
        0 -> nil
        total -> ceil(total / 60)
      end
    else
      _ -> nil
    end
  end

  defp to_int(""), do: 0
  defp to_int(digits), do: String.to_integer(digits)

  defp parse(data) do
    case ICal.from_binary(data) do
      {:ok, calendar} -> {:ok, calendar}
      {:error, reason} -> error(reason, l("This file isn't a calendar"))
    end
  end

  defp items(0, _images?, _expiring?),
    do: [
      %{
        key: :events,
        label: l("Events"),
        count: 0,
        importable?: false,
        reason: l("Nothing to import in it")
      }
    ]

  defp items(count, images?, expiring?),
    do: [
      %{
        key: :events,
        label: l("Events"),
        count: count,
        importable?: true,
        reason: nil,
        options: if(images?, do: [download_images_option(expiring?)], else: [])
      }
    ]

  # each image is a request to the calendar's site and a file stored here, so it starts ticked only when an image is on a host whose links expire (a link to it would break later), or when the instance's media presets keep a copy of public images. The box decides: ticked, the images are stored through the remote media queue; unticked, they stay links. A provider of media (`:fasp_cache`) can't take an imported image (it needs the post's ActivityPub id, which an import has), so a ticked box always stores it here
  defp download_images_option(expiring?),
    do: %{
      key: :download_images,
      label: l("Download event images"),
      default: expiring? or presets_keep_public_images?()
    }

  defp presets_keep_public_images? do
    Bonfire.Files.RemoteMediaPresets.decision(:public, %{media_type: "image/jpeg"}) in [
      :local_cache,
      :fasp_cache
    ]
  end

  # whether the image is on one of the `expiring_image_hosts` or a subdomain of one (Facebook's image links expire)
  defp expiring_image?(image) when is_binary(image) do
    host = image |> URI.parse() |> Map.get(:host) |> to_string() |> String.downcase()

    [__MODULE__, :expiring_image_hosts]
    |> Bonfire.Common.Config.get([])
    |> List.wrap()
    |> Enum.any?(&(host == &1 or String.ends_with?(host, "." <> &1)))
  end

  defp expiring_image?(_), do: false

  defp skipped_lines(skipped, past_days) do
    for {reason, count} <- Enum.sort(skipped) do
      %{key: l("Events"), reason: skipped_reason(reason, count, past_days)}
    end
  end

  defp skipped_reason(:cancelled, count),
    do: lp("%{count} skipped, cancelled", "%{count} skipped, cancelled", count, count: count)

  defp skipped_reason(:no_start, count),
    do:
      lp("%{count} skipped, no start date", "%{count} skipped, no start date", count,
        count: count
      )

  defp skipped_reason(:past, count, days),
    do:
      lp(
        "%{count} skipped, ended more than %{days} days ago",
        "%{count} skipped, ended more than %{days} days ago",
        count,
        count: count,
        days: days
      )

  defp skipped_reason(reason, count, _days), do: skipped_reason(reason, count)

  defp recurring_lines(0), do: []

  defp recurring_lines(count),
    do: [
      %{
        key: l("Events"),
        reason:
          lp(
            "%{count} recurring event is imported as its next date only",
            "%{count} recurring events are imported as their next date only",
            count,
            count: count
          )
      }
    ]

  defp index_path(dir), do: Path.join(dir, "events_index.term")
  defp event_path(dir, n) when is_integer(n), do: Path.join([dir, "events", "#{n}.term"])

  @doc """
  The attrs for `Bonfire.Gatherings.Events.create/1` from one `ICal.Event`, with where it came from: `{:ok, %{attrs:, url:, uid:, image:, ends_at:, recurring?:}}`, or `{:skip, :no_start}` (an event needs a start) or `{:skip, :past}` (it ended more than `past_days` days before `now`).

  Options: `now` (a `DateTime`, default the current time) and `past_days` (default 15).

  A recurring event (`RRULE`) is its first occurrence that hasn't ended, with the same length, and `recurring?: true`; none left is `{:skip, :past}`. A `DTEND` equal to the start is no end. `LOCATION` is the place (`Events.create/1` makes a link there the online address), `URL` the event's link and, only when there is none, `UID` is kept to find the event again. An all-day event starts at midnight UTC. `image` is the first `ATTACH` that is an image link.

  Limitations: only the first occurrence is imported, not the series, and times with no time zone are taken as UTC. Alternative for a whole series: none yet.
  """
  def event_attrs(%ICal.Event{} = event, opts \\ []) do
    now = opts[:now] || DateTime.utc_now()
    past_days = opts[:past_days] || 15

    case start_and_end(event, now) do
      nil ->
        {:skip, :no_start}

      {:past, _} ->
        {:skip, :past}

      {start, end_, zone, recurring?} ->
        ends_at = end_ || start

        if DateTime.compare(ends_at, DateTime.add(now, -past_days, :day)) == :lt do
          {:skip, :past}
        else
          {:ok,
           %{
             attrs: attrs(event, start, end_, zone),
             url: blank_to_nil(event.url),
             uid: blank_to_nil(event.uid),
             image: image(event),
             version: version(event),
             ends_at: ends_at,
             recurring?: recurring?
           }}
        end
    end
  end

  # the start, the end (nil when it's the start or there is none), the start's time zone, and whether it's an occurrence of a recurring event
  defp start_and_end(%{dtstart: nil}, _now), do: nil

  defp start_and_end(%{rrule: nil} = event, _now) do
    start = to_utc(event.dtstart)
    {start, end_of(event, start), zone_of(event.dtstart), false}
  end

  defp start_and_end(event, now) do
    start = to_utc(event.dtstart)
    end_ = end_of(event, start)
    length = if end_, do: DateTime.diff(end_, start, :microsecond), else: 0

    event
    |> ICal.Recurrence.stream()
    |> Enum.find(fn occurrence ->
      DateTime.compare(DateTime.add(to_utc(occurrence), length, :microsecond), now) != :lt
    end)
    |> case do
      nil ->
        {:past, nil}

      occurrence ->
        start = to_utc(occurrence)

        {start, if(end_, do: DateTime.add(start, length, :microsecond)), zone_of(event.dtstart),
         true}
    end
  end

  defp end_of(event, start) do
    end_ =
      cond do
        event.dtend -> to_utc(event.dtend)
        event.duration -> DateTime.add(start, duration_seconds(event.duration), :second)
        true -> nil
      end

    if end_ && DateTime.compare(end_, start) == :gt, do: end_
  end

  defp duration_seconds(%ICal.Duration{positive: positive, time: {h, m, s}, days: d, weeks: w}),
    do: if(positive, do: 1, else: -1) * (w * 604_800 + d * 86_400 + h * 3600 + m * 60 + s)

  defp to_utc(%DateTime{} = datetime),
    do: datetime |> DateTime.to_unix(:microsecond) |> DateTime.from_unix!(:microsecond)

  defp to_utc(%NaiveDateTime{} = naive), do: DateTime.from_naive!(naive, "Etc/UTC")
  defp to_utc(%Date{} = date), do: DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

  defp zone_of(%DateTime{time_zone: zone}), do: Events.known_timezone(zone)
  defp zone_of(_), do: nil

  defp attrs(event, start, end_, zone) do
    %{
      post_content: %{
        name: blank_to_nil(event.summary),
        html_body: event |> description() |> blank_to_nil()
      },
      time_span: %{has_beginning: start, has_end: end_, timezone: zone}
    }
    |> put_unless_nil(:place, blank_to_nil(event.location))
    |> put_unless_nil(:extra_info, link_info(event))
  end

  # the description without a last line that is only the event's own link, which is kept as the participation link
  defp description(%{description: description, url: url})
       when is_binary(description) and is_binary(url) do
    lines = description |> String.trim_trailing() |> String.split("\n")

    case List.last(lines) do
      last when is_binary(last) ->
        if String.trim(last) == String.trim(url),
          do: lines |> Enum.drop(-1) |> Enum.join("\n") |> String.trim_trailing(),
          else: description
    end
  end

  defp description(%{description: description}), do: description

  # what says the feed's event changed: its `LAST-MODIFIED` and `SEQUENCE`, or nil when it has neither
  defp version(%{modified: nil, sequence: nil}), do: nil

  defp version(event) do
    modified =
      case event.modified do
        nil -> ""
        date -> date |> to_utc() |> DateTime.to_iso8601()
      end

    "#{modified}|#{event.sequence}"
  end

  # the event's link, or its UID when it has none
  defp link_info(event) do
    cond do
      url = blank_to_nil(event.url) -> %{info: %{"external_participation_url" => url}}
      uid = blank_to_nil(event.uid) -> %{info: %{"ical_uid" => uid}}
      true -> nil
    end
  end

  defp image(%{attachments: attachments}) do
    Enum.find_value(attachments, fn
      %ICal.Attachment{data_type: :uri, data: url, mimetype: "image/" <> _} -> url
      _ -> nil
    end)
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp blank_to_nil(_), do: nil
end
