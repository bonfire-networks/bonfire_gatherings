defmodule Bonfire.Gatherings.Import.Spektrix do
  @moduledoc """
  A venue that sells its tickets with Spektrix as an import source: each showing (an "instance" of one of its events, as a cinema shows a film many times) comes in as an event.

  It is staged from the venue's Spektrix link (`https://system.spektrix.com/<client>`) or just its client name, with two requests to Spektrix's public API (no key): the venue's events, for what each is (name, text, place, image, how long it lasts), and its showings from some days ago on, for when. The staged events are the ones `Bonfire.Gatherings.Import.ICal` imports, with the same job, the same rules for what is left out, and the same sync, so only staging is here.

  A showing is found again by its API address, kept as its UID (not as a link: the venue's own ticket address isn't in the API). Limitations: the client name isn't always in a venue's own links (Dartington's tickets are on its own domain), so a person may have to type it; a showing links to book it only when the venue gives a web address for its event or the person gives the venue's ticket site when importing (see `materialize/3`).
  """
  @behaviour Bonfire.Common.ImportModule

  use Bonfire.Common.Localise

  alias Bonfire.Common.HTTP
  alias Bonfire.Gatherings.CalendarFeed
  alias Bonfire.Gatherings.Import.ICal

  @host "system.spektrix.com"

  @impl true
  def import_source, do: :spektrix

  @impl true
  def import_source_label, do: l("Spektrix venue")

  @doc """
  Claims a pasted link that is a Spektrix address (`https://system.spektrix.com/<client>`, score 95), or a page with one in an iframe, a link or an image (a venue's own page shows its images from `system.spektrix.com/<client>/files/`). Several clients on a page give one match each. A client name alone, or a page that only mentions Spektrix, is never guessed.

  Limitation: a venue whose page shows no image, link or embed from Spektrix isn't recognised: paste the Spektrix link or choose the type and type the client name. Images are read only from `<img src>` (not `srcset` or CSS backgrounds).
  """
  @impl true
  def detect_link(link, unfurled) do
    for url <- [
          link
          | List.wrap(unfurled[:embeds]) ++
              List.wrap(unfurled[:links]) ++ List.wrap(unfurled[:images])
        ],
        %URI{host: @host} <- [URI.parse(url)],
        {:ok, client} <- [client(url)],
        uniq: true,
        do: {95, "https://#{@host}/#{client}"}
  end

  @doc """
  Stages the venue at `link` (its Spektrix link or its client name), as one item `:events`, counting showings. A showing that is cancelled, and one that ended more than the instance's `past_days` ago, are left out and said so.

  The showing's link to book it isn't worked out here but when it is imported (see `materialize/3`), so the staged showing keeps its event's `webUrl` and its own id.

  When the link was found on a page (`opts` has `page_unfurled:`, what unfurl read from the pasted page, else `unfurled:`, as `Bonfire.Common.Import.detect_link/2` gives them), the staged map has `booking_site:`, the scheme and host of the first link on the page shaped like `/EventAvailability?EventId=…`, which is the path of Spektrix's own booking pages (eg. `https://ticket.dartington.org`). The picker shows it as the booking site's value, to keep, change or clear. Without such a link there is no `booking_site`.

  Limitations: a link that isn't on Spektrix, or a client Spektrix doesn't know, is an error; the showings from `past_days` ago on are all read in one go; the booking site is only found from a page unfurled with `collect_links: true`, and only the first such link counts (a page that sells on several hosts gets the first); it is a guess from the page, not checked against Spektrix.
  """
  @impl true
  def stage_link(link, opts \\ []) when is_binary(link) do
    with {:ok, client} <- client(link),
         {:ok, events} <- get_json(client, "events", "instanceStart_from"),
         {:ok, instances} <- get_json(client, "instances", "startFrom") do
      now = DateTime.utc_now()
      by_id = Map.new(events, &{&1["id"], &1})

      instances
      |> Enum.filter(&Map.has_key?(by_id, get_in(&1, ["event", "id"])))
      |> Enum.sort_by(& &1["startUtc"])
      |> Enum.map(&showing(client, by_id[get_in(&1, ["event", "id"])], &1, now))
      |> ICal.stage_events(source: __MODULE__)
      |> case do
        {:ok, staged} ->
          staged = Map.put(staged, :link, "https://#{@host}/#{client}")

          case page_booking_site(opts[:page_unfurled] || opts[:unfurled]) do
            nil -> {:ok, staged}
            site -> {:ok, Map.put(staged, :booking_site, site)}
          end

        other ->
          other
      end
    end
  end

  # the host of the first link on the page shaped like Spektrix's own booking pages
  defp page_booking_site(%{} = unfurled) do
    Enum.find_value(List.wrap(unfurled[:links]), fn link ->
      with %URI{scheme: scheme, host: host, path: path, query: query}
           when scheme in ["http", "https"] and is_binary(host) and is_binary(query) <-
             URI.parse(link),
           true <- String.downcase(path || "") == "/eventavailability",
           true <- Map.has_key?(URI.decode_query(query), "EventId") do
        "#{scheme}://#{host}"
      else
        _ -> nil
      end
    end)
  end

  defp page_booking_site(_), do: nil

  def stage_link(_, _opts), do: {:error, l("Give the link of the venue on Spektrix, or its name")}

  @doc """
  Checks the optional ticket site of a venue: `{:ok, nil}` when empty, `{:ok, address}` (without a closing slash) for a web address, else an error with a message for the person. Used by `materialize/3` and by the import page before it queues anything. Limitation: only the shape of the address is checked, not that it answers.
  """
  def booking_site(site) when site in [nil, ""], do: {:ok, nil}

  def booking_site(site) when is_binary(site) do
    case URI.parse(String.trim(site)) do
      %{scheme: scheme, host: host} = uri
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, uri |> URI.to_string() |> String.trim_trailing("/")}

      _ ->
        {:error, l("The booking site must be a web address, eg. https://tickets.example.com")}
    end
  end

  def booking_site(_),
    do: {:error, l("The booking site must be a web address, eg. https://tickets.example.com")}

  # a showing's link to book it: the event's own web address when the venue fills it, else the ticket site's form for that showing, else none
  defp booking_link(%{web_url: url}, _site) when is_binary(url), do: url
  defp booking_link(_booking, nil), do: nil
  defp booking_link(%{instance_id: id}, site), do: "#{site}/ChooseSeats/#{id}"

  # the staged showing with its link and the version a sync compares (moved, renamed, reworded or its link changed)
  defp with_link(%{booking: booking} = event, site) do
    link = booking_link(booking, site)
    info = event.attrs.extra_info.info |> Map.delete("external_participation_url")
    info = if link, do: Map.put(info, "external_participation_url", link), else: info

    event
    |> put_in([:attrs, :extra_info, :info], info)
    |> Map.put(
      :version,
      "#{booking.start}|#{:erlang.phash2(Tuple.append(booking.content, link))}"
    )
  end

  @doc """
  Imports the picked showings as `Bonfire.Gatherings.Import.ICal.materialize/3` does, each with its link to book it (the participation link, on which people go to the venue's site, and here say Interested or Not interested). In this order: the event's own `webUrl` when the venue fills it; else `<booking_site>/ChooseSeats/<showing id>` when `opts` has a `booking_site:` (the address of the venue's ticket site, eg. `https://ticket.dartington.org`); else none, and the showing takes full RSVPs here.

  Limitations: the `ChooseSeats` form is the one Dartington's own page uses, not something Spektrix documents, so another venue's ticket site may not take it; a booking site that isn't a web address is an error, and nothing is queued; a staged import imported again with another booking site rewrites its staged showings, so it takes the latest.
  """
  @impl true
  def materialize(staged, keys, opts) do
    with {:ok, site} <- booking_site(opts[:booking_site]),
         :ok <- ICal.update_staged_events(staged.dir, &with_link(&1, site)) do
      ICal.materialize(staged, keys, opts)
    end
  end

  defdelegate sync_gone(subscription, staged, opts), to: ICal

  # the Spektrix client, from its link, a link to one of its API addresses, or its name
  defp client(input) do
    input = String.trim(input)

    case URI.parse(input) do
      %{host: @host, path: "/" <> path} ->
        path |> String.split("/", parts: 2) |> hd() |> valid_client()

      %{host: nil, path: name} when is_binary(name) ->
        valid_client(name)

      _ ->
        {:error,
         l("This isn't a Spektrix link: give the link of the venue on Spektrix, or its name")}
    end
  end

  defp valid_client(name) do
    if name =~ ~r/^[a-z0-9][a-z0-9_-]*$/i,
      do: {:ok, String.downcase(name)},
      else:
        {:error,
         l("This isn't a Spektrix link: give the link of the venue on Spektrix, or its name")}
  end

  defp get_json(client, path, from_param) do
    from = Date.utc_today() |> Date.add(-CalendarFeed.past_days()) |> Date.to_iso8601()
    url = "https://#{@host}/#{client}/api/v3/#{path}?#{from_param}=#{from}"

    with {:ok, body} <- HTTP.get_body(url),
         {:ok, list} when is_list(list) <- Jason.decode(body) do
      {:ok, list}
    else
      _ -> {:error, l("Spektrix did not answer with this venue's events")}
    end
  end

  # one showing, as `Bonfire.Gatherings.Import.ICal.event_attrs/2` gives an event
  defp showing(_client, _event, %{"cancelled" => true}, _now), do: {:skip, :cancelled}

  defp showing(client, event, instance, now) do
    start = utc(instance["startUtc"])

    ends =
      if minutes(event["duration"]) > 0,
        do: DateTime.add(start, minutes(event["duration"]), :minute)

    ends_at = ends || start
    uid = "https://#{@host}/#{client}/api/v3/instances/#{instance["id"]}"
    past_days = CalendarFeed.past_days()

    if DateTime.compare(ends_at, DateTime.add(now, -past_days, :day)) == :lt do
      {:skip, :past}
    else
      {:ok,
       %{
         attrs:
           %{
             post_content: %{
               name: blank(event["name"]),
               html_body: blank(event["htmlDescription"])
             },
             time_span: %{has_beginning: start, has_end: ends, timezone: nil},
             extra_info: %{info: %{"ical_uid" => uid}}
           }
           |> put_unless_nil(:place, blank(event["attribute_Location"])),
         url: nil,
         uid: uid,
         image: blank(event["imageUrl"]),
         # what the link to book it is made from when imported (see `materialize/3`), and what the sync's version is made of
         booking: %{
           web_url: blank(event["webUrl"]),
           instance_id: instance["id"],
           start: instance["startUtc"],
           content: {event["name"], event["htmlDescription"], event["duration"]}
         },
         version: nil,
         ends_at: ends_at,
         recurring?: false
       }}
    end
  end

  defp utc(naive) do
    naive
    |> String.trim_trailing("Z")
    |> NaiveDateTime.from_iso8601!()
    |> DateTime.from_naive!("Etc/UTC")
  end

  defp minutes(value) when is_integer(value), do: value
  defp minutes(_), do: 0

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
