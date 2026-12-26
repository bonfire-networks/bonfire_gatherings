defmodule Bonfire.Gatherings.Web.WidgetEventsSubscribeLive do
  @moduledoc """
  The "Subscribe in calendar" menu of `/events`: an icon button in the header of the sidebar's month calendar (`Bonfire.Gatherings.Web.WidgetEventsCalendarLive`), and a button under the filters in the Filters panel of the tile and map views, which have no sidebar nor calendar. Its menu is that of `Bonfire.Gatherings.Web.SubscribeInCalendarLive`, for the calendar feed of what the page lists (`Bonfire.Gatherings.Web.EventsLive.subscribe_feed/3`), and for a signed-in user a "Reset link".

  It is stateful so that, after a reset, it signs its link again itself, as `Bonfire.UI.Social.SubscribeFeedLinksLive` does: the reset event comes here (`target`), and neither the page nor the calendar re-renders it.

  Cost: one HMAC signature per render for a signed-in viewer, no query.
  """
  use Bonfire.UI.Common.Web, :stateful_component

  @doc "The feed's name (`:events`, or `:my_events` for My events), as `EventsLive.subscribe_feed/3` gives it."
  prop feed_name, :any, required: true

  @doc "The feed's params (`category`, `tag`), as `EventsLive.subscribe_feed/3` gives them."
  prop params, :map, default: %{}

  @doc "`:header` in the calendar's header, `:panel` in the Filters panel of the tile and map views."
  prop placement, :atom, default: :header, values: [:header, :panel]

  @doc "Set by the reset event (`Bonfire.Me.Auth.URIAuthToken.LiveHandler`): a new value signs the link again."
  data subscription_links_reset, :any, default: nil
end
