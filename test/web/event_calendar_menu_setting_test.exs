defmodule Bonfire.Gatherings.Web.EventCalendarMenuSettingTest do
  @moduledoc "Which items the event page's \"Add to calendar\" menu shows, and in what order, is a setting each person can change for themselves (an ordered subset of the menu's providers, on the Events extension's settings page); a click on an item moves it to the top of the person's own order."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  use Bonfire.Common.Settings
  alias Bonfire.UI.Common.DeclaredSettingLive

  @keys [:bonfire_gatherings, Bonfire.Gatherings.Calendar, :menu]
  @settings_page "/settings/user/bonfire_gatherings"
  # Download iCal is `fixed: true` in the config, first
  @default_order ~w(add_ics add_proton add_google add_outlook_com add_outlook_work add_outlook_desktop add_yahoo add_aol)

  setup do
    account = fake_account!()
    user = fake_user!(account)

    {:ok, event} =
      Bonfire.Gatherings.Events.create(
        current_user: user,
        boundary: "public",
        event_attrs: %{
          post_content: %{name: "Harvest Supper", html_body: "Bring a dish"},
          time_span: %{
            has_beginning: ~U[2030-09-20 18:00:00Z],
            has_end: ~U[2030-09-20 22:00:00Z]
          }
        }
      )

    {:ok, event: event, account: account, user: user}
  end

  # the id of the settings list's section ("shown" or "hidden"), and of one of its items
  defp list(name), do: "##{DeclaredSettingLive.dom_id(@keys)}_#{name}"
  defp item(list, index), do: "#{list(list)}-item-#{index}"

  # the data-role of each calendar link of the menu, in the order of the page (a submenu's items where it sits)
  defp roles(user, account, event) do
    conn(user: user, account: account)
    |> get("/discussion/#{event.id}")
    |> html_response(200)
    |> Floki.parse_document!()
    |> Floki.find("[data-role=add_to_calendar] a")
    |> Floki.attribute("data-role")
  end

  test "by default the menu shows every item, in the configured order", %{
    event: event,
    account: account,
    user: user
  } do
    assert roles(user, account, event) == @default_order
  end

  test "an item turned off in settings is left out of the menu, and the others stay", %{
    event: event,
    account: account,
    user: user
  } do
    conn(user: user, account: account)
    |> visit(@settings_page)
    |> wait_async()
    |> uncheck("Yahoo")
    |> wait_async()

    roles = roles(user, account, event)
    refute "add_yahoo" in roles
    assert roles == @default_order -- ["add_yahoo"]
  end

  test "an item moved down in a person's settings moves in their menu only", %{
    event: event,
    account: account,
    user: user
  } do
    other_account = fake_account!()
    other = fake_user!(other_account)

    conn(user: user, account: account)
    |> visit(@settings_page)
    |> wait_async()
    |> assert_has(item("shown", 1), text: "Proton")
    |> unwrap(fn view ->
      view
      |> Phoenix.LiveViewTest.element("#{item("shown", 1)}-down")
      |> Phoenix.LiveViewTest.render_click()
    end)

    assert roles(user, account, event) |> Enum.take(3) == ["add_ics", "add_google", "add_proton"]
    assert roles(other, other_account, event) == @default_order
  end

  test "a click on an item moves it to the top of that person's order, in the menu and in settings",
       %{event: event, account: account, user: user} do
    other_account = fake_account!()
    other = fake_user!(other_account)

    # control: before the click Proton is first after the fixed item
    assert Enum.at(roles(user, account, event), 1) == "add_proton"

    conn(user: user, account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> click_link("[data-role=add_outlook_com]", "Outlook.com")

    # its group first after the fixed item, and it first inside the group
    assert roles(user, account, event) ==
             ~w(add_ics add_outlook_com add_outlook_work add_outlook_desktop add_proton add_google add_yahoo add_aol)

    assert roles(other, other_account, event) == @default_order

    conn(user: user, account: account)
    |> visit(@settings_page)
    |> wait_async()
    |> assert_has(item("shown", 0), text: "Download iCal")
    |> assert_has(item("shown", 1), text: "Outlook.com")
  end

  test "a click on an item leaves the fixed item first, and the item second", %{
    event: event,
    account: account,
    user: user
  } do
    conn(user: user, account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> click_link("[data-role=add_google]", "Google")

    assert roles(user, account, event) |> Enum.take(2) == ["add_ics", "add_google"]
  end

  test "a click on the fixed item moves nothing, and the instance default is left as it was", %{
    event: event,
    account: account,
    user: user
  } do
    conn(user: user, account: account)
    |> visit("/discussion/#{event.id}")
    |> wait_async()
    |> click_link("[data-role=add_ics]", "Download iCal")

    assert roles(user, account, event) == @default_order
    assert Settings.get(@keys, nil, scope: :instance) == nil
  end

  describe "the subscribe menu uses the same setting" do
    @feed "https://bonfire.example/feed/events/feed.ics"

    # the user is loaded again, as a request does: the menu reads the settings its struct holds
    defp reload(user), do: Bonfire.Me.Users.get_current(user.id)

    defp subscribe_ids(user),
      do:
        Bonfire.Gatherings.Calendar.subscribe_links(@feed, "Events", current_user: reload(user))
        |> Enum.map(fn {provider, _} -> provider.id end)

    test "by default it has the providers that subscribe, in the configured order, then Copy link",
         %{user: user} do
      assert subscribe_ids(user) ==
               [:ics, :google, :outlook_com, :outlook_work, :outlook_desktop, :copy]
    end

    test "Google hidden in the setting is gone from it too", %{user: user} do
      assert :google in subscribe_ids(user)

      {:ok, _} =
        Settings.put(@keys, ~w(ics proton outlook_com outlook_work outlook_desktop yahoo aol),
          current_user: user,
          scope: :user
        )

      ids = subscribe_ids(user)
      assert :outlook_com in ids
      refute :google in ids
    end

    test "a click on a subscribe item moves it to the top of the same order", %{user: user} do
      assert :ok = Bonfire.Gatherings.Calendar.move_to_top(:outlook_work, current_user: user)

      assert subscribe_ids(user) ==
               [:ics, :outlook_work, :google, :outlook_com, :outlook_desktop, :copy]

      # the "Add to calendar" menu follows the same order
      assert Bonfire.Gatherings.Calendar.menu_providers(current_user: reload(user))
             |> Enum.map(& &1.id)
             |> Enum.take(3) == [:ics, :outlook_work, :proton]
    end
  end

  test "the settings page shows the setting as a shown list and a hidden list", %{
    account: account,
    user: user
  } do
    conn(user: user, account: account)
    |> visit(@settings_page)
    |> wait_async()
    |> assert_has("#{list("shown")} h3", text: "Shown, in order")
    |> assert_has("#{list("hidden")} h3", text: "Hidden")
    |> assert_has(item("shown", 0), text: "Download iCal")
    |> assert_has(item("shown", 1), text: "Proton")
    |> assert_has(item("shown", 2), text: "Google")
    # the fixed item can be neither moved nor hidden
    |> refute_has("#{item("shown", 0)} button")
    |> refute_has("#{item("shown", 0)} input[type=checkbox]")
    |> assert_has("#{item("shown", 1)} input[type=checkbox]")
  end
end
