defmodule Bonfire.Gatherings.Web.SubscribeInCalendarLive do
  @moduledoc """
  The items of a "Subscribe in calendar" menu for a calendar feed (`Bonfire.Gatherings.Calendar.subscribe_links/3`), as `<li>` elements for the caller's `<ul>` or `Dropdown`: the providers the viewer's menu setting shows that can subscribe, then "Copy link". Used by the "Subscribe to this feed" modal (`Bonfire.UI.Social.SubscribeFeedLive`) and the events page's button.

  Cost: no query; a settings read and a link per item, on each render of the caller.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.CalendarFeed
  alias Bonfire.Gatherings.Web.CalendarMenuItemsLive

  @doc "The feed's absolute ICS URL (with the viewer's token when they are signed in: see `Bonfire.UI.Social.FeedController.feed_path/4`)."
  prop url, :string, required: true

  @doc "The name of the feed (a preset's name, as `feed_name` in the feed's URL), which names the calendar in the viewer's app."
  prop feed_name, :any, required: true

  @doc "A DOM id unique on the page, which the ids of the items that need one start with."
  prop id, :string, required: true

  @doc "How the items show, as in `Bonfire.Gatherings.Web.CalendarMenuItemsLive`. With `:buttons` there is no \"Copy link\" item, as the caller has its own beside the heading, and the `webcal:` item is called \"This device\"."
  prop as, :atom, default: :menu, values: [:menu, :buttons]

  @doc "The items as `Bonfire.Gatherings.Web.CalendarMenuItemsLive` takes them."
  def entries(url, feed_name, context, as \\ :menu),
    do:
      url
      |> Calendar.subscribe_links(CalendarFeed.name(feed_name), context)
      |> items_as(as)
      |> CalendarMenuItemsLive.group()

  defp items_as(items, :buttons) do
    for {%{id: id} = provider, href} <- items, id != :copy do
      if id == :ics,
        do: {Map.put(provider, :label, l("This device")), href},
        else: {provider, href}
    end
  end

  defp items_as(items, _menu), do: items
end
