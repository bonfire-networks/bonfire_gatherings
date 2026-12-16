defmodule Bonfire.Gatherings.Web.AddToCalendarLive do
  @moduledoc """
  The "Add to calendar" menu of an event's page: the standard `Dropdown` (which a guest, with no LiveView socket, also gets, through `bonfire_basic.js`), with a link per web calendar of `Bonfire.Gatherings.Calendar.providers/0` and the event's ICS file.

  The links are built when it renders, from the event the page has loaded (`Bonfire.Gatherings.Calendar.links/2`, no query), with the viewer's time zone when the context has it (`client_timezone`; a guest's first render has none, so Yahoo and AOL get the event's own clock). Only the main event's page renders it, as each link carries the event's text: six links make the page longer by about six times the (cut) description.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  alias Bonfire.Gatherings.Calendar
  alias Bonfire.Gatherings.Web.CalendarMenuItemsLive

  prop object, :any, required: true

  @doc "The menu's DOM id, which the `Dropdown` derives its trigger's and panel's ids from."
  prop id, :string, required: true

  @doc "The classes of the button that opens the menu, which differ between the RSVP box's counts row and the row of buttons."
  prop trigger_class, :css_class, default: "btn btn-sm btn-outline"

  @doc "The event's calendar links for the viewer (`Calendar.links/2`), `nil` for an event with no start, which gets no menu."
  def links(object, context),
    do: Calendar.links(object, client_timezone: e(context, :client_timezone, nil))

  @doc "The menu's entries, for the viewer's providers in their order (`Calendar.menu_providers/1`; every one of `Calendar.providers/0` in the configured order when `providers` is not given), each `{nil, [{provider, href}]}` for an item of its own or `{group, items}` for a submenu, which sits where its first shown item is; a provider with no link is left out."
  def entries(links, providers \\ Calendar.providers()) do
    items =
      Enum.flat_map(providers, fn provider ->
        case Map.get(links, provider.id) do
          href when is_binary(href) -> [{provider, href}]
          _ -> []
        end
      end)

    CalendarMenuItemsLive.group(items)
  end
end
