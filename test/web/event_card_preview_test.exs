defmodule Bonfire.Gatherings.Web.EventCardPreviewTest do
  @moduledoc "Event cards, on the events page and in the upcoming events widget, open the event in a preview, which shows its creator's avatar as the event's own page does. Guests get a plain link."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Gatherings.Events

  setup do
    account = fake_account!()
    me = fake_user!(account)
    author = fake_user!()

    {:ok, event} =
      Events.create(
        current_user: author,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: "Harvest Supper"},
          time_span: %{has_beginning: hours(24), has_end: hours(26)}
        }
      )

    reset_widget_cache(me)
    on_exit(fn -> reset_widget_cache(me) end)

    {:ok, conn: conn(user: me, account: account), me: me, author: author, event: event}
  end

  # the widget's list for everyone signed in, and for guests
  defp reset_widget_cache(me) do
    for viewer <- [me, nil] do
      Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.load(nil, viewer, 6, cache: :reset)
    end
  end

  defp hours(n), do: DateTime.add(DateTime.utc_now(), n * 3600, :second)

  defp title_link(event),
    # a LiveView link, which the hook takes the click from when there's a preview, and otherwise follows as usual
    do: "[data-role=event_card] a[data-phx-link=redirect][href='/discussion/#{event.id}']"

  # a click on the card, or on its title (which the preview's hook takes over from the link), pushes this event
  defp assert_opens_preview(session, event, author) do
    session
    |> assert_has(title_link(event), text: "Harvest Supper")
    |> unwrap(fn view ->
      view
      |> with_target("[data-role=event_card] [id*='open_preview']")
      |> render_hook("open", %{})

      render(view)
    end)
    |> assert_has("#preview_content", text: "Harvest Supper")
    |> assert_has("#preview_content [data-id=subject_avatar][data-subject-id='#{author.id}']")
  end

  test "a row on the events page", %{conn: conn, event: event, author: author} do
    conn
    |> visit("/events/discover")
    |> wait_async()
    |> assert_opens_preview(event, author)
  end

  test "a tile on the events page", %{conn: conn, event: event, author: author} do
    Process.put(
      [:bonfire_gatherings, Bonfire.Gatherings.Events, :custom_preview],
      Bonfire.Gatherings.Web.Preview.EventTileLive
    )

    conn
    |> visit("/events/discover")
    |> wait_async()
    |> assert_has("[data-role=event_card] [data-layout=tile]")
    |> assert_opens_preview(event, author)
  end

  test "an event in the upcoming events widget", %{conn: conn, event: event, author: author} do
    Process.put([:bonfire, Bonfire.Web.Views.DashboardLive, :widgets], main: [:upcoming_events])

    conn
    |> visit("/dashboard")
    |> wait_async()
    |> assert_opens_preview(event, author)
  end

  test "with nothing to preview it in, a card only leads to the event's page", %{
    conn: conn,
    event: event
  } do
    Process.put(
      [:bonfire_ui_social, Bonfire.UI.Social.ObjectThreadLive, :modularity],
      :disabled
    )

    conn
    |> visit("/events/discover")
    |> wait_async()
    # what the hook navigates to on a click, finding no preview trigger in the card
    |> assert_has("[data-role=event_card][data-href='/discussion/#{event.id}#']")
    |> assert_has(title_link(event), text: "Harvest Supper")
    |> refute_has("[data-role=event_card] [id*='open_preview']")
    |> refute_has("[data-role=event_card] .open_preview_link")
  end

  # a card as a caller that previews in another component renders it
  defp render_card(me, event, modal_component) do
    assigns =
      Bonfire.UI.Common.PreviewCardLive
      |> Surface.default_props()
      |> Map.new()
      |> Map.merge(%{
        __context__: %{current_user: me},
        card_id: "card",
        object: event,
        modal_component: modal_component,
        default: []
      })

    Phoenix.LiveViewTest.render_component(&Bonfire.UI.Common.PreviewCardLive.render/1, assigns)
    |> Floki.parse_document!()
  end

  defp disable(app, module), do: Process.put([app, module, :modularity], :disabled)

  describe "a card told what to preview it in" do
    test "opens that instead of the thread", %{conn: conn, me: me, event: event} do
      # as the widget lists it
      Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.load(nil, me, 6, cache: :reset)
      {_circle, events} = Bonfire.Gatherings.Web.WidgetUpcomingEventsLive.load(nil, me, 6)
      listed = Enum.find(events, &(&1.id == event.id))

      assigns =
        Bonfire.UI.Common.PreviewCardLive.preview_assigns(
          listed,
          nil,
          "/discussion/#{listed.id}#",
          Bonfire.Gatherings.Web.Preview.EventLive,
          %{current_user: me}
        )

      assert assigns[:modal_component] == Bonfire.Gatherings.Web.Preview.EventLive

      conn
      |> visit("/events/discover")
      |> wait_async()
      |> unwrap(fn view ->
        # what the modal is handed when the card's trigger is clicked
        Phoenix.LiveView.send_update(view.pid, Bonfire.UI.Common.PreviewContentLive,
          id: "preview_content",
          show: true,
          modal_assigns: assigns
        )

        render(view)
      end)
      |> assert_has("#preview_content [data-id=event_preview]", text: "Harvest Supper")
    end

    test "has its trigger even with no thread to preview in", %{me: me, event: event} do
      disable(:bonfire_ui_social, Bonfire.UI.Social.ObjectThreadLive)

      doc = render_card(me, event, Bonfire.Gatherings.Web.Preview.EventLive)

      assert Floki.find(doc, ".open_preview_link") != []
    end

    test "only leads to the event's page when that is disabled", %{me: me, event: event} do
      disable(:bonfire_gatherings, Bonfire.Gatherings.Web.Preview.EventLive)

      doc = render_card(me, event, Bonfire.Gatherings.Web.Preview.EventLive)

      assert Floki.attribute(doc, "#card", "data-href") == ["/discussion/#{event.id}#"]
      assert Floki.find(doc, ".open_preview_link") == []
    end
  end

  test "a guest gets a plain link to the event, with nothing to open a preview", %{event: event} do
    for path <- ["/events/discover", "/embed/widget/upcoming_events"] do
      conn()
      |> visit(path)
      |> assert_has("a[href='/discussion/#{event.id}']", text: "Harvest Supper")
      |> refute_has("[id*='open_preview']")
    end
  end
end
