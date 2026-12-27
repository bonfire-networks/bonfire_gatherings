defmodule Bonfire.Gatherings.Web.Preview.EventLive do
  @moduledoc """
  The card of a native `Bonfire.Gatherings.Event` in feeds and on its page, from its mixins: its name and summary (`post_content`), when (`time_span`, shown in the event's own time zone when it has one) and where (`primary_geolocation`). It replaces `Bonfire.UI.Social.Activity.EventActivityStreamsLive`, which stays for events stored as APActivities.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  alias Bonfire.Common.DatesTimes

  prop object, :any, default: nil
  prop activity, :any, default: nil

  # what the viewer may do with the event, loaded with the page (`Bonfire.Boundaries.boundaries_on_objects/2`)
  prop object_boundary, :any, default: nil
  prop showing_within, :any, default: nil
  prop viewing_main_object, :boolean, default: false
  prop permalink, :string, default: nil
  prop parent_id, :any, default: nil
  prop activity_inception, :boolean, default: false

  # the media flagged as its primary image (split from the others by `Bonfire.UI.Social.ActivityLive`, which lists the rest through `MediaLive`)
  prop primary_image, :any, default: nil

  # `:list` (the card in a column) or `:tile` (in a grid: the cover or placeholder on top, when and where, no summary)
  # prop layout, :atom, default: :list
  # listed under a heading that gives its day (the events page): the times only, no date chip
  prop date_in_heading, :boolean, default: false
  # the category the page is filtered by, left out of its badge
  prop exclude_category_id, :any, default: nil

  # (a tile is its own component, `EventTileLive`, sharing this card's parts, `EventCoverLive` and `EventWhenWhereLive`)

  @doc "Its primary image is shown as its cover, in place of the calendar placeholder."
  def primary_image_as_cover?, do: true

  @doc "Splits its media into the cover and the media to list. In a feed or a list: the primary image, else the first image (a remote event's banner arrives as an attachment, not flagged), and nothing listed beside the card. On the event's own page (`viewing_main_object`): no cover, all its media listed, so the full image can be opened."
  def split_media(files, viewing_main_object \\ false)

  def split_media(files, true), do: {nil, files}

  def split_media(files, _viewing_main_object) do
    {cover, _rest} = Bonfire.Files.split_cover_image(files)
    {cover, []}
  end

  @doc "What a feed loads for this card (read by the feed's preloads of `[:ui, :object_preview]` components)."
  # def preloads, do: [:post_content, :time_span, primary_geolocation: [:geolocation]]
  # with its media, which `Bonfire.UI.Social.ActivityLive` splits into the cover and the rest
  def preloads,
    do: [
      :post_content,
      :time_span,
      # its links (the online address), which also decide whether it's shown in the viewer's time zone
      :extra_info,
      primary_geolocation: [:geolocation],
      files: [:media]
    ]

  @doc "What a list of event cards loads besides `preloads/0` (the events page, the upcoming events widget): the tags with their names, usernames and settings for the badges' categories, colours and icons, and the creator for the host line. Feeds don't load these."
  def card_preloads,
    do:
      preloads() ++
        [
          tags: [:profile, :character, :settings],
          created: [creator: [:profile, :character]]
        ]

  # the name as stored: HTML, as for any post's title (`PostContents` escapes `'` to `&#39;`)
  def name(object), do: e(object, :post_content, :name, nil)

  @doc "The name to show in a template: rendered as a post's title is, since it is stored as HTML, so an apostrophe reads as one."
  def title(object) do
    case name(object) do
      nil -> l("Untitled event")
      name -> rich(name)
    end
  end

  # the description is the body; the `summary` is shown only for an event with no body, as a remote event's `summary` is often a machine-made when-and-where text for Mastodon (Gancio, Mobilizon, WordPress Event Bridge), not its description
  # TODO: show a real summary too, as a lead above the description on the event's page, hiding one that repeats the description's opening (as those machine-made ones do), or only for local events
  def summary(object) do
    case e(object, :post_content, :html_body, nil) do
      body when body in [nil, ""] -> e(object, :post_content, :summary, nil)
      body -> body
    end
  end

  @doc "When the event starts, as `DatesTimes.wall_time/2`: in the event's own zone, or, for an online event (`Bonfire.Gatherings.Event.maybe_virtual_event?/1`) when the viewer's browser zone is known (`client_timezone` in the context, passed as `context`), in that."
  def starts(object, context \\ nil), do: wall(object, context, :has_beginning)

  @doc "When the event ends, in the same zone as `starts/2`."
  def ends(object, context \\ nil), do: wall(object, context, :has_end)

  # in the event's own zone (kept as `:own`, which decides all day, midnight and the end of a later day), or the zone shown for the clock times; a whole-day event is never converted
  defp wall(object, context, key) do
    case own_wall(object, key) do
      nil ->
        nil

      own ->
        if Bonfire.Gatherings.Calendar.all_day?(object) do
          own
        else
          e(object, :time_span, key, nil)
          |> DatesTimes.wall_time(display_timezone(object, context))
          |> Map.put(:own, own)
        end
    end
  end

  defp own_wall(object, key),
    do: DatesTimes.wall_time(e(object, :time_span, key, nil), timezone(object))

  @doc "Whether the clock times of the event are to be rewritten by the browser in its own zone: an online event, for a viewer whose browser zone the server doesn't know (no `timezone` cookie yet, or a guest page saved for everyone, see `Bonfire.UI.Common.Plugs.ClientTimezonePlug`). Not for a whole-day event."
  def browser_zone?(object, context),
    do:
      is_nil(e(context, :client_timezone, nil)) and
        Bonfire.Gatherings.Event.maybe_virtual_event?(object) and
        not Bonfire.Gatherings.Calendar.all_day?(object)

  @doc "Whether the event starts today, where its times are shown (`display_timezone/2`)."
  def starts_today?(object, context \\ nil) do
    zone = display_timezone(object, context)

    case {starts(object, context), DatesTimes.wall_time(DateTime.utc_now(), zone)} do
      {%{local: start}, %{local: now}} -> DateTime.to_date(start) == DateTime.to_date(now)
      _ -> false
    end
  end

  @doc "The zone the event's times are shown in."
  def display_timezone(object, context \\ nil) do
    viewer_zone = e(context, :client_timezone, nil)

    if viewer_zone && Bonfire.Gatherings.Event.maybe_virtual_event?(object),
      do: viewer_zone,
      else: timezone(object)
  end

  @doc "Whether the event was made from a link to its page in a post (see `Bonfire.Gatherings.Import.WebPage.event_from_link/3`), so its card has no RSVP box: people answer on the page's own site. Read from `extra_info`, loaded by `preloads/0`."
  def made_from_link?(object),
    do: object |> e(:extra_info, :info, nil) |> e("made_from_link", nil) == true

  @doc "Where the event is booked or joined, if its organiser gave one (from `extra_info`, loaded by `preloads/0`)."
  def participation_url(object), do: link_url(object, "external_participation_url")

  @doc """
  The label of the participation link: "See more event details" when the link is on one of the hosts in `event_page_hosts` (an event's own page, as Facebook's), else "Register on their site".

  Limitation: it goes by the link's host only, so a booking link on such a host also says "See more event details". Set `event_page_hosts` to `[]` to turn it off.
  """
  def participation_label(url) do
    if event_page_link?(url),
      do: l("See more event details"),
      else: l("Register on their site")
  end

  @doc "Whether the link is on one of the `event_page_hosts` or a subdomain of one."
  def event_page_link?(url) do
    host = url |> URI.parse() |> Map.get(:host) |> to_string() |> String.downcase()

    [__MODULE__, :event_page_hosts]
    |> Bonfire.Common.Config.get([])
    |> List.wrap()
    |> Enum.any?(&(host == &1 or String.ends_with?(host, "." <> &1)))
  end

  @doc "The event's online link, if it has one (from `extra_info`, loaded by `preloads/0`)."
  def online_address(object), do: link_url(object, "online_address")

  @doc "The link to open for a place that is named by a web address (eg. `https://meet.jit.si/abc`), `nil` for any other place."
  def place_link(place), do: Bonfire.Common.URIs.web_link(place)

  @doc "A web link as a post prints it, `{text, rel}`: without its scheme and shortened, with the posts' `rel` (the raw link and a plain `rel` if the formatter isn't there)."
  def link_parts(url) do
    case Bonfire.Common.Utils.maybe_apply(
           Bonfire.Tag.TextContent.Formatter,
           :url_link_parts,
           [url],
           fallback_return: nil
         ) do
      {text, attrs} when is_binary(text) -> {text, Map.new(attrs)[:rel] || "noopener nofollow"}
      _ -> {url, "noopener nofollow"}
    end
  end

  # checked again as shown, though it was when stored
  defp link_url(object, key),
    do:
      object |> e(:extra_info, :info, nil) |> Bonfire.Gatherings.Event.web_urls() |> Map.get(key)

  @doc "The event's own zone, if it has one."
  def timezone(object), do: e(object, :time_span, :timezone, nil)

  # @doc "The host's name: the activity subject, else the creator if loaded."
  # def host_name(object, activity \\ nil) do
  #   host = e(activity, :subject, nil) || e(object, :created, :creator, nil)
  #   e(host, :profile, :name, nil) || e(host, :character, :username, nil)
  # end

  @doc "The host's name, for a preview that shows no author (eg. a tile): the activity's subject, else the creator, whichever is loaded (no preload)."
  def host_or_creator_name(object, activity \\ nil) do
    host = e(activity, :subject, nil) || e(object, :created, :creator, nil)
    e(host, :profile, :name, nil) || e(host, :character, :username, nil)
  end

  @doc "The creator's name, if loaded, where they are not the activity's subject (shown already as its author). Compares ids only, so needs no preload."
  def host_name(object, activity \\ nil) do
    creator = e(object, :created, :creator, nil)
    creator_id = e(object, :created, :creator_id, nil) || id(creator)

    activity_live = maybe_module(Bonfire.UI.Social.ActivityLive)

    if creator_id &&
         not (activity_live && activity_live.creator_is_subject?(creator_id, activity)),
       do: e(creator, :profile, :name, nil) || e(creator, :character, :username, nil)
  end

  def place(object) do
    geo = e(object, :primary_geolocation, :geolocation, nil)

    case Enum.reject([e(geo, :name, nil), e(geo, :mappable_address, nil)], &(&1 in [nil, ""])) do
      [] -> nil
      parts -> parts |> Enum.uniq() |> Enum.join(" - ")
    end
  end
end
