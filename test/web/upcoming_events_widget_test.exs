defmodule Bonfire.Gatherings.Web.UpcomingEventsWidgetTest do
  @moduledoc """
  The upcoming events widget embedded on other sites (`/embed/widget/upcoming_events`): with `?circle=`, the events created by the members of a circle a guest may see, else every upcoming event; as an agenda unless `?variant=` asks for rows or tiles.
  """
  use Bonfire.Gatherings.ConnCase, async: false

  alias Bonfire.Boundaries.Circles
  alias Bonfire.Gatherings.Events
  alias Bonfire.Social.Objects

  import PhoenixTest
  # `Settings.get/3` is a macro
  require Bonfire.Common.Settings

  doctest Bonfire.Gatherings.Web.WidgetUpcomingEventsLive, import: true

  defp hours(n), do: DateTime.add(DateTime.utc_now(), n * 3600, :second)

  defp event!(user, name) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{has_beginning: hours(24), has_end: hours(26)}
        }
      )

    event
  end

  # the widget as a place renders it, with its props' defaults (calling `render/1` directly skips them; `render_stateless/3` doesn't hand `__context__` to a Surface component)
  defp widget(props) do
    render_component(
      &Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.render/1,
      Bonfire.Gatherings.Web.WidgetUpcomingEventsLive
      |> Surface.default_props()
      |> Map.new()
      |> Map.put(:__context__, %{})
      |> Map.merge(Map.new(props))
    )
  end

  defp embed(query),
    do: get(conn(), "/embed/widget/upcoming_events?#{query}") |> html_response(200)

  setup do
    owner = fake_user!()
    member = fake_user!("garden member")
    hidden = fake_user!("hidden member", %{}, undiscoverable: true)
    outsider = fake_user!("outsider")

    {:ok, circle} = Circles.create(owner, %{named: %{name: "Garden friends"}})
    # shared with everyone, as a public list: what the circle manager's visibility picker does
    {:ok, _} = Objects.reset_preset_boundary(owner, circle, nil, to_boundaries: "public")

    for user <- [member, hidden] do
      {:ok, _} = Circles.add_to_circles(user, circle, skip_boundary_check: true)
    end

    event!(member, "Seed swap")
    event!(hidden, "Secret picnic")
    event!(outsider, "Unrelated meetup")

    # the list of every event is cached once for guests and once for everyone signed in, so one test's list would be served to the next
    for viewer <- [nil, member], limit <- 1..24 do
      Bonfire.Common.Cache.remove(
        Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.cache_key(nil, viewer, limit),
        async: false
      )
    end

    {:ok, owner: owner, member: member, circle: circle}
  end

  test "?circle= shows a guest the upcoming events of the circle's members, and nobody else's", %{
    circle: circle
  } do
    html = embed("circle=#{circle.id}")

    assert html =~ "Seed swap"
    refute html =~ "Unrelated meetup"
  end

  test "the events of a member who chose to be undiscoverable are left out", %{circle: circle} do
    html = embed("circle=#{circle.id}")

    assert html =~ "Seed swap"
    refute html =~ "Secret picnic"
  end

  test "a circle guests can't see, or one that doesn't exist, shows nothing rather than every event" do
    owner = fake_user!()
    {:ok, private} = Circles.create(owner, %{named: %{name: "Private garden"}})
    secret_friend = fake_user!()
    {:ok, _} = Circles.add_to_circles(secret_friend, private, skip_boundary_check: true)
    event!(secret_friend, "Private harvest")

    for query <- ["circle=#{private.id}", "circle=#{Needle.UID.generate()}"] do
      html = embed(query)

      refute html =~ "data-variant=", query
      refute html =~ "Private harvest", query
      refute html =~ "Seed swap", query
      refute html =~ "Private garden", query
    end
  end

  test "with no circle, or an empty ?circle=, it shows every upcoming event a guest may see, but not those of someone undiscoverable" do
    for query <- ["", "circle="] do
      html = embed(query)

      assert html =~ "Seed swap", query
      assert html =~ "Unrelated meetup", query
      refute html =~ "Secret picnic", query
    end
  end

  # the feeds' default window (`time_limit`) is about when something was published, so an event announced long ago that starts soon must still be listed
  test "an event published long ago that starts soon is listed", %{member: member} do
    published_40_days_ago =
      Bonfire.Common.DatesTimes.past(40, :day) |> Bonfire.Common.DatesTimes.generate_ulid()

    {:ok, _} =
      Events.create(
        current_user: member,
        boundary: "public",
        event_attrs: %{
          id: published_40_days_ago,
          post_content: %{name: "Announced early"},
          time_span: %{has_beginning: hours(48), has_end: hours(50)}
        }
      )

    assert embed("") =~ "Announced early"
  end

  test "in a sidebar it is always the agenda; in a main area (and embedded) it follows the variant",
       %{circle: circle} do
    assert widget(circle: circle.id, variant: :tiles) =~ ~s(data-variant="agenda")

    assert widget(circle: circle.id, variant: :tiles, showing_within: :main) =~
             ~s(data-variant="tiles")
  end

  test "without a circle prop it shows the circle chosen in the widget settings", %{
    owner: owner,
    circle: circle
  } do
    {:ok, _} =
      Bonfire.Common.Settings.put(
        [Bonfire.Gatherings.Web.WidgetUpcomingEventsLive, :circle],
        circle.id,
        scope: :user,
        current_user: owner
      )

    # settings are read from the user as loaded, so as on their next page load
    html = widget(__context__: %{current_user: Bonfire.Me.Users.get_current(owner.id)})

    assert html =~ "Garden friends"
    assert html =~ "Seed swap"
    refute html =~ "Unrelated meetup"
  end

  test "?variant= picks rows or tiles, and anything else shows the agenda", %{circle: circle} do
    for {variant, shown} <- [
          {nil, "agenda"},
          {"rows", "rows"},
          {"tiles", "tiles"},
          {"grid", "agenda"}
        ] do
      html = embed("circle=#{circle.id}" <> if(variant, do: "&variant=#{variant}", else: ""))

      assert html =~ ~s(data-variant="#{shown}"), inspect(variant)
      assert html =~ "Seed swap", inspect(variant)
    end
  end

  # a copy of the embed saved on disk, as the static cache saves one per query string; every query's copies are under the widget's one tag
  defp save_embed_copy do
    file =
      Path.join([
        Bonfire.UI.Common.StaticGenerator.dest_path(),
        Bonfire.UI.Common.Widgets.embed_tag(:upcoming_events),
        "_qs_saved",
        "index.html"
      ])

    File.mkdir_p!(Path.dirname(file))
    File.write!(file, "a saved copy")
    on_exit(fn -> File.rm_rf!(Path.dirname(Path.dirname(file))) end)
    file
  end

  test "creating or editing an event, a change to the circle's members or boundary, or someone turning undiscoverable, purges the embed's saved copies",
       %{owner: owner, member: member, circle: circle} do
    event = event!(member, "Compost workshop")
    newcomer = fake_user!()

    for change <- [
          fn -> event!(member, "Pruning class") end,
          fn ->
            Events.update(member, event, %{post_content: %{name: "Compost workshop, moved"}})
          end,
          fn -> Circles.add_to_circles(newcomer, circle, skip_boundary_check: true) end,
          fn ->
            Objects.reset_preset_boundary(owner, circle, "public", to_boundaries: "local")
          end,
          fn ->
            Bonfire.Common.Settings.put([Bonfire.Me.Users, :undiscoverable], true,
              current_user: member
            )
          end
        ] do
      copy = save_embed_copy()
      change.()
      refute File.exists?(copy), inspect(change)
    end
  end

  describe "on the dashboard" do
    setup %{member: member} do
      # the dashboard lists only this widget, so it's on unless someone turns it off
      Process.put([:bonfire, Bonfire.Web.Views.DashboardLive, :widgets], main: [:upcoming_events])

      account = fake_account!()
      me = fake_user!(account)
      {:ok, mine} = Circles.create(me, %{named: %{name: "Seed circle"}})
      {:ok, _} = Circles.add_to_circles(member, mine, skip_boundary_check: true)

      {:ok, conn: conn(user: me, account: account), me: me}
    end

    test "a member picks one of their circles for this widget, then All events, in the dashboard settings; the circle members widget's choice stays its own",
         %{conn: conn, me: me} do
      session =
        conn
        |> visit("/settings/user/dashboard")
        |> click_button("[data-role=widget_row][data-widget-id=upcoming_events] [data-role=open_modal]", "")
        |> assert_has("[data-role=widget_options] option", text: "Seed circle")
        # the built-in circles each account gets (followers, followed, ghosting…) are not offered, as on /circles
        |> refute_has("[data-role=widget_options] option", text: "Untitled circle")
        |> refute_has("[data-role=widget_options] option", text: "People who follow me")
        # by its selector, not within the sheet: `within` hides the form the select belongs to
        |> PhoenixTest.select(
          "[data-role=widget_options] select",
          "Circle shown on the dashboard",
          option: "Seed circle"
        )
        |> visit("/dashboard")
        |> assert_has("[data-widget-id=upcoming_events]", text: "Seed swap")
        |> refute_has("[data-widget-id=upcoming_events]", text: "Unrelated meetup")

      assert Bonfire.Common.Settings.get(
               [Bonfire.UI.Boundaries.WidgetCircleMembersLive, :circle],
               nil,
               current_user: Bonfire.Me.Users.get_current(me.id)
             ) == nil

      session
      |> visit("/settings/user/dashboard")
      |> click_button("[data-role=widget_row][data-widget-id=upcoming_events] [data-role=open_modal]", "")
      |> PhoenixTest.select(
        "[data-role=widget_options] select",
        "Circle shown on the dashboard",
        option: "All events"
      )
      |> visit("/dashboard")
      |> assert_has("[data-widget-id=upcoming_events]", text: "Seed swap")
      |> assert_has("[data-widget-id=upcoming_events]", text: "Unrelated meetup")
    end
  end

  test "the daily job purges the embed's saved copies, so ended events leave it" do
    copy = save_embed_copy()

    assert :ok = Bonfire.Gatherings.Workers.BustUpcomingEmbed.perform(%Oban.Job{})

    refute File.exists?(copy)
  end
end
