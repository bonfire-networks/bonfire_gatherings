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
    skeleton: :list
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

  @doc "The circle (nil for the whole instance) and up to `limit` upcoming events, as `viewer` may see them (see `Bonfire.Gatherings.Events.list_upcoming_by_circle/2`), or nil when there's nothing to show."
  def load(circle, viewer, limit) do
    case Events.list_upcoming_by_circle(circle,
           current_user: viewer,
           limit: limit,
           preload: EventLive.card_preloads()
         ) do
      {:ok, circle, events} -> {circle, events}
      _ -> nil
    end
  end

  def render(assigns) do
    viewer = current_user(assigns[:__context__])

    assigns
    |> assign(
      :loaded,
      load(
        assigns.circle ||
          Bonfire.Common.Settings.get([__MODULE__, :circle], nil, current_user: viewer),
        viewer,
        assigns.items
      )
    )
    |> assign(:layout, if(assigns.showing_within == :main, do: assigns.variant, else: :agenda))
    |> render_sface()
  end
end
