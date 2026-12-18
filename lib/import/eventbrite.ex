defmodule Bonfire.Gatherings.Import.Eventbrite do
  @moduledoc """
  An Eventbrite organiser as an import source: each of its upcoming events comes in as an event.

  It is staged from the organiser's link (`https://www.eventbrite.co.uk/o/<slug>-<id>` or `/o/<id>`, on any Eventbrite country domain) or just its id, with requests to the API Eventbrite's own website uses (no key), one for each page of 50 events. The staged events are the ones `Bonfire.Gatherings.Import.ICal` imports, with the same job, the same rules for what is left out, and the same sync, so only staging is here.

  An event is found again by its Eventbrite link, kept as its participation link. Limitations: the API is undocumented, so Eventbrite can change or block it without notice (the import then stops with an error saying so), and Eventbrite's terms of use are not checked here; the official API needs an OAuth token, so it isn't used; a single event's link isn't staged here, but by the web page source.
  """
  @behaviour Bonfire.Common.ImportModule

  use Bonfire.Common.Localise
  use Bonfire.Common.Config

  alias Bonfire.Common.HTTP
  alias Bonfire.Gatherings.CalendarFeed
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.Import.ICal

  @host "www.eventbrite.com"
  @impl true
  def import_source, do: :eventbrite

  @impl true
  def import_source_label, do: l("Eventbrite organiser")

  @doc """
  Claims a pasted link that is an Eventbrite organiser's (`/o/<slug>-<id>` or `/o/<id>` on an Eventbrite domain, score 95), by its address alone: nothing is fetched here.

  Limitations: an organiser id alone, an event's link, and a page that only links to or mentions Eventbrite are never guessed (choose the type and give the id, or paste the organiser's link); a venue's own page that embeds Eventbrite tickets isn't recognised.
  """
  @impl true
  def detect_link(link, _unfurled) when is_binary(link) do
    with %URI{host: host} when is_binary(host) <- URI.parse(String.trim(link)),
         {:ok, _id} <- organiser_id(link) do
      {95, link}
    else
      _ -> nil
    end
  end

  def detect_link(_link, _unfurled), do: nil

  @doc """
  Stages the organiser at `link` (its Eventbrite link or its id), as one item `:events`, counting events, with every page of its live events read. An event that ended more than the instance's `past_days` ago is left out and said so. An event with a venue has the venue's address as its place, an online one has none.

  The staged `name` is the organiser's, from one more request to its own endpoint (`/api/v3/organizers/<id>/`); when that fails or has no name, there is no `name` and the events are staged as they are.

  Limitations: a link that isn't an Eventbrite organiser's is an error, and so is an answer that isn't the expected JSON (eg. when Eventbrite blocks the request); the pages are read one after the other, up to the `max_pages` of this module's config (default 100, so 5000 events; events past it are left out without a warning); only the website's API is used, so it can stop working without notice. Alternative for one event: paste its link, the web page source reads it.
  """
  @impl true
  def stage_link(link, _opts \\ []) when is_binary(link) do
    with {:ok, id} <- organiser_id(link),
         {:ok, events} <- get_events(id) do
      now = DateTime.utc_now()

      events
      |> Enum.map(&event(&1, now))
      |> ICal.stage_events(source: __MODULE__, name: organiser_name(id))
      |> case do
        {:ok, staged} -> {:ok, Map.put(staged, :link, "https://#{@host}/o/#{id}")}
        other -> other
      end
    end
  end

  def stage_link(_, _opts), do: {:error, bad_input()}

  defdelegate materialize(staged, keys, opts), to: ICal

  defdelegate sync_gone(subscription, staged, opts), to: ICal

  defp bad_input,
    do:
      l(
        "This isn't an Eventbrite organiser: give the link of the organiser on Eventbrite, or its id"
      )

  # the organiser's id, from its link (`/o/<slug>-<id>` or `/o/<id>`, on any Eventbrite domain) or as it is
  defp organiser_id(input) do
    input = String.trim(input)

    case URI.parse(input) do
      %{host: nil, path: id} when is_binary(id) ->
        digits(id)

      %{host: host, path: "/o/" <> rest} when is_binary(host) ->
        if host =~ ~r/^(www\.)?eventbrite\.[a-z.]+$/i,
          do:
            rest
            |> String.split(["/", "?"])
            |> hd()
            |> String.split("-")
            |> List.last()
            |> digits(),
          else: {:error, bad_input()}

      _ ->
        {:error, bad_input()}
    end
  end

  defp digits(text) do
    if text =~ ~r/^\d+$/, do: {:ok, text}, else: {:error, bad_input()}
  end

  # the most pages read (50 events each), a stop for an answer that never ends
  defp max_pages, do: Config.get([__MODULE__, :max_pages], 100)

  # the organiser's name, or nil when its endpoint doesn't answer with one (no name is not an error)
  defp organiser_name(id) do
    with {:ok, body} <- HTTP.get_body("https://#{@host}/api/v3/organizers/#{id}/"),
         {:ok, %{"name" => name}} when is_binary(name) <- Jason.decode(body) do
      name
    else
      _ -> nil
    end
  end

  defp get_events(id), do: get_events(id, 1, [])

  defp get_events(id, page, acc) do
    url =
      "https://#{@host}/api/v3/organizers/#{id}/events/?status=live&expand=venue,ticket_availability&page=#{page}"

    with {:ok, body} <- HTTP.get_body(url),
         {:ok, %{"events" => events} = answer} when is_list(events) <- Jason.decode(body) do
      acc = acc ++ events

      if get_in(answer, ["pagination", "has_more_items"]) == true and page < max_pages(),
        do: get_events(id, page + 1, acc),
        else: {:ok, acc}
    else
      _ ->
        {:error,
         l("Eventbrite didn't answer as expected: it may have changed or blocked this import")}
    end
  end

  # one Eventbrite event, as `Bonfire.Gatherings.Import.ICal.event_attrs/2` gives an event
  defp event(%{"start" => %{"utc" => start}} = event, now) when is_binary(start) do
    start = utc(start)
    ends = event |> get_in(["end", "utc"]) |> utc() |> after_start(start)
    ends_at = ends || start
    link = blank(event["url"])

    if DateTime.compare(ends_at, DateTime.add(now, -CalendarFeed.past_days(), :day)) == :lt do
      {:skip, :past}
    else
      {:ok,
       %{
         attrs:
           %{
             post_content: %{
               name: blank(get_in(event, ["name", "text"])),
               html_body: blank(get_in(event, ["description", "html"]))
             },
             time_span: %{
               has_beginning: start,
               has_end: ends,
               timezone: Events.known_timezone(get_in(event, ["start", "timezone"]))
             }
           }
           |> put_unless_nil(:place, place(event))
           |> put_unless_nil(
             :extra_info,
             if(link, do: %{info: %{"external_participation_url" => link}})
           ),
         url: link,
         uid: blank(event["id"]),
         image: blank(get_in(event, ["logo", "original", "url"])),
         # what the sync compares: Eventbrite's own time of the last change
         version: blank(event["changed"]),
         ends_at: ends_at,
         recurring?: false
       }}
    end
  end

  defp event(_, _now), do: {:skip, :no_start}

  # an online event has no place
  defp place(%{"online_event" => true}), do: nil
  defp place(event), do: blank(get_in(event, ["venue", "address", "localized_address_display"]))

  defp utc(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp utc(_), do: nil

  # an end equal to or before the start is no end
  defp after_start(nil, _start), do: nil
  defp after_start(ends, start), do: if(DateTime.compare(ends, start) == :gt, do: ends)

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp blank(_), do: nil
end
