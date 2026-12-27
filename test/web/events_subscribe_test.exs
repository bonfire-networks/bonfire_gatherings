defmodule Bonfire.Gatherings.Web.EventsSubscribeTest do
  @moduledoc "The `/events` pages have a \"Subscribe in calendar\" dropdown: the same items as \"Add to calendar\" (same setting), for a calendar feed of what the page lists, with the signed-in viewer's token on its link."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest
  import Bonfire.Classify.Simulate

  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVPs

  @menu "[data-role=subscribe_in_calendar]"

  setup do
    account = fake_account!()
    me = fake_user!(account)
    # `/events` goes to the past events when there is no upcoming one
    event!(me, "Harvest Supper")
    {:ok, account: account, me: me}
  end

  defp hours(n), do: DateTime.add(DateTime.utc_now(), n * 3600, :second)

  defp event!(user, name, extra \\ %{}) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
        event_attrs:
          Map.merge(
            %{
              post_content: %{name: name},
              time_span: %{has_beginning: hours(48), has_end: hours(50)}
            },
            extra
          )
      )

    event
  end

  defp summaries(body),
    do: body |> ICal.from_ics() |> Map.fetch!(:events) |> Enum.map(& &1.summary)

  # the "Copy link" item's URL, as the page's HTML has it
  defp copy_href(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find("#{@menu} [data-role=subscribe_copy]")
    |> Floki.attribute("href")
    |> List.first()
  end

  defp guest_html(path), do: Phoenix.ConnTest.build_conn() |> get(path) |> html_response(200)

  defp user_html(path, user, account),
    do: conn(user: user, account: account) |> get(path) |> html_response(200)

  test "a guest's menu has the subscribe items, and its link is the events feed with no token" do
    doc = guest_html("/events") |> Floki.parse_document!()

    # the positive first
    assert Floki.find(doc, "#{@menu} [data-role=add_google]") != []
    assert Floki.find(doc, "#{@menu} [data-role=add_ics]") |> Floki.text() =~ "External app"

    assert copy_href(guest_html("/events")) =~ ~r{/feed/events/feed\.ics$}
  end

  test "a signed-in viewer gets distinct signed links for Discover and My events",
       %{account: account, me: me} do
    assert copy_href(user_html("/events/discover", me, account)) =~
             ~r{/feed/events/feed\.ics\?token=}

    assert copy_href(user_html("/events/my", me, account)) =~
             ~r{/feed/my_events/feed\.ics\?token=}
  end

  test "My events calendar tracks RSVPs to other hosts and excludes followed-only events",
       %{account: account, me: me} do
    host = fake_user!()
    followed = fake_user!()
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(me, followed)
    event!(followed, "Followed only")
    going = event!(host, "Garden visit")
    interested = event!(host, "Seed swap")
    assert {:ok, _} = RSVPs.answer(me, going, :going)
    assert {:ok, _} = RSVPs.answer(me, interested, :interested)

    href = copy_href(user_html("/events/my", me, account))
    calendar = fn -> conn() |> get(href) |> response(200) |> summaries() |> Enum.sort() end
    assert calendar.() == ["Garden visit", "Harvest Supper", "Seed swap"]

    assert {:ok, :interested} = RSVPs.remove(me, interested)
    assert calendar.() == ["Garden visit", "Harvest Supper"]
  end

  test "the social calendar keeps followed events and its token cannot open My events", %{me: me} do
    followed = fake_user!()
    assert {:ok, _} = Bonfire.Social.Graph.Follows.follow(me, followed)
    event!(followed, "Followed only")

    path = Bonfire.UI.Social.FeedController.feed_path("ics", :my, %{}, current_user: me)
    assert "Followed only" in (conn() |> get(path) |> response(200) |> summaries())

    assert_raise Bonfire.Fail, fn -> get(conn(), "/feed/my_events/feed.ics") end
    assert_raise Bonfire.Fail, fn -> get(conn(), String.replace(path, "/my/", "/my_events/")) end
  end

  test "a click on an item moves it to the top of the signed-in viewer's order", %{
    account: account,
    me: me
  } do
    conn(user: me, account: account)
    |> visit("/events")
    |> wait_async()
    |> click_link("#{@menu} [data-role=add_outlook_com]", "Outlook.com")

    assert %{id: :ics} =
             hd(
               Bonfire.Gatherings.Calendar.menu_providers(
                 current_user: Bonfire.Me.Users.get_current(me.id)
               )
             )

    assert Bonfire.Gatherings.Calendar.menu_providers(
             current_user: Bonfire.Me.Users.get_current(me.id)
           )
           |> Enum.map(& &1.id)
           |> Enum.at(1) == :outlook_com
  end

  test "a guest's menu has no Reset link" do
    doc = guest_html("/events") |> Floki.parse_document!()

    # the positive first: the menu is there
    assert Floki.find(doc, "#{@menu} [data-role=add_google]") != []
    assert Floki.find(doc, "#{@menu} [data-role=reset_link]") == []
  end

  test "a signed-in viewer's menu has Reset link last, which ends the older link and gives the menu a new one",
       %{account: account, me: me} do
    old_href = copy_href(user_html("/events/my", me, account))
    assert old_href =~ ~r{/feed/my_events/feed\.ics\?token=}
    assert conn() |> get(old_href) |> response(200)

    session =
      conn(user: me, account: account)
      |> visit("/events/my")
      |> wait_async()
      |> assert_has("#{@menu} [data-role=reset_link]", text: "Reset link")

    # the last item of the menu
    last =
      session.view
      |> Phoenix.LiveViewTest.render()
      |> Floki.parse_document!()
      |> Floki.find("#{@menu} li")
      |> List.last()

    assert Floki.find(last, "[data-role=reset_link]") != []

    session = click_button(session, "#{@menu} [data-role=reset_link]", "Reset link")

    new_href = copy_href(Phoenix.LiveViewTest.render(session.view))
    assert new_href != old_href
    assert conn() |> get(new_href) |> response(200)
    assert_raise(Bonfire.Fail, fn -> get(conn(), old_href) end)
  end

  describe "a category or label page" do
    setup %{me: me} do
      jazz = fake_category!(me, nil, %{type: :topic, name: "Jazz"})

      {:ok, family} =
        Bonfire.Classify.Categories.get_or_create_topic(
          %{
            name: "Family friendly",
            username: "family_friendly_#{System.unique_integer([:positive])}",
            type: :label
          },
          me
        )

      bebop = fake_category!(me, jazz, %{type: :topic, name: "Bebop"})

      event!(me, "Kids Jazz", %{tags: [jazz, family]})
      event!(me, "Late Jazz", %{tags: [jazz]})
      event!(me, "Bebop night", %{tags: [bebop]})
      event!(me, "Family picnic", %{tags: [family]})
      event!(me, "Untagged thing")
      {:ok, jazz: jazz, family: family}
    end

    # the page's path, and the query its link has: the category's ref as `category`, the label's as `tag`, each only when the page has it
    defp page(:category, %{jazz: c}),
      do: {"/events/category/#{c.character.username}", %{"category" => c.character.username}}

    defp page(:label, %{family: l}),
      do: {"/events/label/#{l.character.username}", %{"tag" => l.character.username}}

    defp page(:both, %{jazz: c, family: l}),
      do:
        {"/events/category/#{c.character.username}/label/#{l.character.username}",
         %{"category" => c.character.username, "tag" => l.character.username}}

    for kind <- [:category, :label, :both] do
      test "the #{kind} page's link is the events feed, with its category and tag as the query",
           ctx do
        {path, expected} = page(unquote(kind), ctx)
        href = copy_href(guest_html(path))

        assert URI.parse(href).path == "/feed/events/feed.ics"
        assert URI.decode_query(URI.parse(href).query || "") == expected
      end
    end

    # what each page lists (the category with its subtopics' events, the label's, both for events with both: `Events.tag_groups/3`) is what its feed holds
    for {kind, listed} <- [
          category: ["Bebop night", "Kids Jazz", "Late Jazz"],
          label: ["Family picnic", "Kids Jazz"],
          both: ["Kids Jazz"]
        ] do
      test "the #{kind} page's feed holds the events of the page", ctx do
        {_path, query} = page(unquote(kind), ctx)

        body =
          Phoenix.ConnTest.build_conn()
          |> get("/feed/events/feed.ics?" <> URI.encode_query(query))
          |> response(200)

        assert unquote(listed) == body |> summaries() |> Enum.sort()
      end
    end

    test "a category or tag the viewer cannot find is not found", %{} do
      assert_raise(Bonfire.Fail, fn ->
        get(Phoenix.ConnTest.build_conn(), "/feed/events/feed.ics?category=no_such_category")
      end)
    end
  end
end
