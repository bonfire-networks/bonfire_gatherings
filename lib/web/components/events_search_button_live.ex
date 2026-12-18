defmodule Bonfire.Gatherings.Web.EventsSearchButtonLive do
  @moduledoc "The search icon in the header of `/events`: shows or hides the page's search form (`#events_search`) in the browser, with no round trip, and puts the cursor in it. The header has page buttons for signed-in users only, so a guest's form stays open instead."
  use Bonfire.UI.Common.Web, :stateless_component

  @doc "Whether the form starts open (a search in the URL), for `aria-expanded`."
  prop open, :boolean, default: false
end
