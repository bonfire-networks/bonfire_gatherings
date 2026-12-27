defmodule Bonfire.Gatherings.Web.EventsLayoutSwitchLive do
  @moduledoc """
  The layout switch of `/events`: list, tiles or the map, as links, so that they also work for guests, who have no LiveView socket, and can be opened in a new tab. A signed-in viewer's click also sends `set_layout`, which saves the choice. With `filters`, the Filters button of the tile and map views sits before it.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  @doc "Where each layout's link goes, by layout (`Bonfire.Gatherings.Web.EventsLive.layout_links/6`)."
  prop links, :map, required: true

  @doc "The current layout: \"list\", \"tile\" or \"map\"."
  prop value, :string, default: "list"

  @doc "Whether the map is offered."
  prop maps, :boolean, default: false

  @doc "Whether the Filters button shows (tile and map views)."
  prop filters, :boolean, default: false

  @doc "Whether the filters are open, for the button's `aria-expanded`."
  prop filters_open, :boolean, default: false

  @doc "The layouts offered, with their names."
  def layouts(maps?),
    do:
      [{"list", l("List")}, {"tile", l("Tiles")}] ++ if(maps?, do: [{"map", l("Map")}], else: [])
end
