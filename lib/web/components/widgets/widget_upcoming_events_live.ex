defmodule Bonfire.Gatherings.Web.WidgetUpcomingEventsLive do
  @moduledoc """
  The upcoming events a viewer may see, mainly for embedding on other sites (`widget_embed.js` with `data-widget="upcoming_events"`): those created by the members of one circle (`circle`, `?circle=` when embedded), else the circle chosen in the widget settings (`[__MODULE__, :circle]`, see `Bonfire.UI.Boundaries.WidgetCircleSelectLive`), else every upcoming event on the instance. Shown as an agenda (date, name, when and where), as rows (`Bonfire.Gatherings.Web.Preview.EventRowLive`) or as tiles (`Bonfire.Gatherings.Web.Preview.EventTileLive`); in a sidebar always as the agenda.

  A circle counts only when the viewer may read it, and its members only those the viewer may `:see`, as `Bonfire.UI.Boundaries.WidgetCircleMembersLive` shows them, so a guest sees neither a private circle's members nor the events of someone who chose to be undiscoverable. Without a circle, events are likewise listed only when the viewer may `:see` who posted them. A circle that can't be read renders nothing rather than every event, so a private circle can't be told from one that doesn't exist. With nothing to show it renders nothing, so places hide it.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.Web.Preview.EventLive

  declare_widget(l("Upcoming events"),
    id: :upcoming_events,
    # which circle's events it shows, chosen in edit mode and in the dashboard settings
    settings: Bonfire.UI.Boundaries.WidgetCircleSelectLive,
    skeleton: :list,
    description: l("What's coming up"),
    empty_note: l("Shows once there is an event")
  )

  @doc "A circle or its id, for the events of its members; the one chosen in the widget settings when not given, and with none, every upcoming event."
  prop circle, :any, default: nil
  prop items, :integer, default: 6
  prop variant, :atom, default: :agenda, values: [:agenda, :rows, :tiles]
  @doc "In a sidebar it is always the agenda, as rows and tiles need a main area's width."
  prop showing_within, :atom, default: :sidebar

  @doc "Its props when embedded on another site (see `Bonfire.UI.Common.EmbedWidgetLive`): `?circle=`, `?items=` (see `items/1`) and `?variant=` (`rows` or `tiles`, else the agenda). An empty `?circle=` counts as none, as `widget_embed.js` leaves empty attributes out but the frame's address can be opened without it."
  def embed_props(params),
    do: [
      circle: if(params["circle"] not in [nil, ""], do: params["circle"]),
      items: items(params["items"]),
      variant:
        case params["variant"] do
          "rows" -> :rows
          "tiles" -> :tiles
          _ -> :agenda
        end,
      showing_within: :main
    ]

  @doc "The widget settings' option for no circle (see `Bonfire.UI.Boundaries.WidgetCircleSelectLive`), which here shows every event."
  def no_circle_label, do: l("All events")

  @doc """
  How many events to show: 6 unless asked, at most 24, since each value is its own saved copy of the embed and anyone can ask for any.

      iex> Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.items("3")
      3

      iex> Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.items("999")
      24

      iex> Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.items(nil)
      6
  """
  def items(items), do: (Bonfire.Common.Types.maybe_to_pos_integer(items) || 6) |> min(24)

  @doc """
  The circle (nil for the whole instance) and up to `limit` upcoming events, as the viewer's circle may see them (see `Bonfire.Gatherings.Events.list_upcoming_by_circle/2`), or nil when there's nothing to show.

  Cached for 15 minutes. Every event (no circle) is cached once for guests and once for everyone signed in, each loaded as that circle (`Bonfire.Boundaries.Circles.query_as_circle/1`) rather than as one user, so nobody's restricted events reach anyone else, and an event only this viewer may see is left out. With a circle, which may be one only the viewer can read, it is loaded as the viewer and cached for them alone. Pass the standard `:cache` opt (`cache: :reset` forgets it, as the refresh button does). A list that failed to load, or is empty, is kept for only a few minutes (see `Bonfire.Common.Cache`).
  """
  def load(circle, viewer, limit, opts \\ []) do
    case Cache.maybe_apply_cached(
           &Events.list_upcoming_by_circle/2,
           [
             circle,
             load_as(circle, viewer) ++ [limit: limit, preload: EventLive.card_preloads()]
           ],
           opts
           |> Keyword.put(:cache_key, cache_key(circle, viewer, limit))
           |> Keyword.put_new(:expire, :timer.minutes(15))
           # TODO: clear this cache when an event is created, edited or deleted
           # a failed load shows nothing, instead of taking the page down
           |> Keyword.put(:guard, true)
           |> Keyword.put(:fallback, nil)
         ) do
      {:ok, circle, events} -> {circle, events}
      _ -> nil
    end
  end

  @doc "Cache key for `load/4`: the circle shown, the viewer's circle (guests, or everyone signed in) and the limit. Used by both the load and any reset, so they can't drift."
  def cache_key(circle, viewer, limit),
    do:
      "widget_upcoming_events:#{Bonfire.Common.Types.uid(circle)}:#{cached_for(circle, viewer)}:#{limit}"

  # every event is loaded as the viewer's circle and shared by it; a picked circle may be one only the viewer can read, so it's loaded as them and kept for them alone
  defp load_as(nil, viewer), do: viewer |> Bonfire.Boundaries.Circles.query_as_circle() |> elem(1)
  defp load_as(_circle, viewer), do: [current_user: viewer]

  defp cached_for(nil, viewer),
    do: viewer |> Bonfire.Boundaries.Circles.query_as_circle() |> elem(0)

  defp cached_for(_circle, viewer), do: Bonfire.Common.Types.uid(viewer) || :guest

  @doc "Forgets the cached list of the circle and limit the refresh button echoes, for the viewer's circle."
  def handle_event("reset_upcoming_events", params, socket) do
    load(reset_circle(params), current_user(socket), items(params["items"]), cache: :reset)

    {:noreply,
     assign_flash(
       socket,
       :info,
       l("Upcoming events have been reset.") <>
         " " <> l("You need to reload to see updates, if any.")
     )}
  end

  defp reset_circle(%{"circle" => circle}) when circle not in [nil, ""], do: circle
  defp reset_circle(_), do: nil

  def render(assigns) do
    viewer = current_user(assigns[:__context__])

    circle =
      assigns.circle ||
        Bonfire.Common.Settings.get([__MODULE__, :circle], nil, current_user: viewer)

    assigns
    |> assign(:loaded, load(circle, viewer, assigns.items))
    # what the refresh button echoes, to forget the list it was loaded as
    |> assign(:reset_values, %{circle: Bonfire.Common.Types.uid(circle), items: assigns.items})
    |> assign(:layout, if(assigns.showing_within == :main, do: assigns.variant, else: :agenda))
    |> render_sface()
  end
end
