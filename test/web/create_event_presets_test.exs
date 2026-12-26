defmodule Bonfire.Gatherings.Web.CreateEventPresetsTest do
  @moduledoc "The event composer's presets (Open, Ask to attend, Local community, Private): the dropdown that replaces \"Visible to\", the default event preset setting, and what a chosen preset does to the event made."
  use Bonfire.Gatherings.ConnCase, async: false
  use Bonfire.Common.Utils

  import Phoenix.LiveViewTest,
    only: [
      has_element?: 2,
      has_element?: 3,
      render_click: 1,
      render_click: 3,
      element: 2,
      element: 3
    ]

  import PhoenixTest

  alias Bonfire.Common.Settings
  alias Bonfire.Gatherings.EventPresets
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.LiveHandler

  @composer_type "Bonfire.Gatherings.Web.CreateEventLive"

  setup do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    Process.put([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation], true)

    on_exit(fn ->
      Process.delete([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation])
    end)

    account = fake_account!()
    user = fake_user!(account)
    %{account: account, user: user}
  end

  defp socket(user),
    do: %Phoenix.LiveView.Socket{
      assigns: %{__changed__: %{}, __context__: %{current_user: user}, flash: %{}}
    }

  defp params(overrides) do
    Map.merge(
      %{
        "post" => %{
          "post_content" => %{"name" => "Repair café", "html_body" => "Bring a broken lamp"}
        },
        "starts_at" => "2030-06-01T16:00:00.000Z",
        "ends_at" => "2030-06-01T18:00:00.000Z",
        "timezone" => "Europe/Rome",
        "place" => "Via Baltea 3, Torino",
        "to_boundaries" => ["public"]
      },
      overrides
    )
  end

  # the page's composer, switched to the event form
  defp with_event_composer(user, account, fun) do
    conn(user: user, account: account)
    |> visit("/feed/local")
    |> wait_async()
    |> unwrap(fn view ->
      composer = Bonfire.UI.Common.Testing.Helpers.composer_view(view)

      composer
      |> Phoenix.LiveViewTest.with_target("#smart_input")
      |> render_click("Bonfire.UI.Common.SmartInput:select_smart_input", %{
        "opts" => Jason.encode!(%{open: true}),
        "component" => @composer_type
      })

      fun.(composer)
      Phoenix.LiveViewTest.render(view)
    end)
  end

  defp choose_preset(composer, id) do
    composer |> element("[data-type-policy=#{id}]") |> render_click()
  end

  defp event_named(user, name) do
    %{edges: events} = Events.list_upcoming(current_user: user)

    events
    |> repo().maybe_preload([:post_content])
    |> Enum.find(&(e(&1, :post_content, :name, nil) == name))
  end

  defp repo, do: Bonfire.Common.Config.repo()

  describe "the composer's dropdown" do
    test "offers the four presets in place of the Visible to picker, and starts on Open", %{
      user: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        assert has_element?(
                 composer,
                 "#composer_policy_line #composer_type_policy_trigger",
                 "Open"
               )

        refute has_element?(composer, "#composer_visibility_picker")

        for {id, label} <- [
              {"open", "Open"},
              {"ask_to_attend", "Ask to attend"},
              {"local_community", "Local community"},
              {"private", "Private"}
            ] do
          assert has_element?(composer, "[data-type-policy=#{id}]", label)
        end

        assert has_element?(composer, "input[name='to_boundaries[]'][value=public]")
        assert has_element?(composer, "input[name=policy_choice][value=open]")
      end)
    end

    test "has Custom boundaries as its last entry, as the post composer's Visible to picker does",
         %{
           user: user,
           account: account
         } do
      with_event_composer(user, account, fn composer ->
        assert has_element?(
                 composer,
                 "#composer_type_policy_panel #define_permissions",
                 "Custom boundaries"
               )
      end)
    end

    test "choosing a preset sets the boundary from its visibility and sends the choice", %{
      user: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        choose_preset(composer, "local_community")
        assert has_element?(composer, "#composer_type_policy_trigger", "Local community")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=local]")
        assert has_element?(composer, "input[name=policy_choice][value=local_community]")

        choose_preset(composer, "private")
        assert has_element?(composer, "#composer_type_policy_trigger", "Private")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=mentions]")

        choose_preset(composer, "ask_to_attend")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=public]")
        assert has_element?(composer, "input[name=policy_choice][value=ask_to_attend]")
      end)
    end

    test "starts on the default event preset setting", %{user: user, account: account} do
      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_event_preset], "private",
          current_user: user,
          scope: :user
        )

      user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)

      with_event_composer(user, account, fn composer ->
        assert has_element?(composer, "#composer_type_policy_trigger", "Private")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=mentions]")
        assert has_element?(composer, "input[name=policy_choice][value=private]")
      end)
    end

    test "other composers keep the Visible to picker", %{user: user, account: account} do
      conn(user: user, account: account)
      |> visit("/feed/local")
      |> wait_async()
      |> unwrap(fn view ->
        composer = Bonfire.UI.Common.Testing.Helpers.composer_view(view)
        assert has_element?(composer, "#composer_policy_line #composer_visibility_picker")
        refute has_element?(composer, "#composer_type_policy_trigger")
        Phoenix.LiveViewTest.render(view)
      end)
    end
  end

  describe "switching the composer's type" do
    defp pick_type(composer, label) do
      composer
      |> element("button[id^=composer_type_Elixir]", label)
      |> render_click()
    end

    test "resets the boundary to the new type's default and clears the policy choice", %{
      user: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        choose_preset(composer, "local_community")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=local]")

        pick_type(composer, "Post")
        refute has_element?(composer, "#composer_type_policy_trigger")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=public]")
        refute has_element?(composer, "input[name='to_boundaries[]'][value=local]")
        refute has_element?(composer, "input[name=policy_choice]")

        pick_type(composer, "Event")
        assert has_element?(composer, "#composer_type_policy_trigger", "Open")
        assert has_element?(composer, "input[name='to_boundaries[]'][value=public]")
        assert has_element?(composer, "input[name=policy_choice][value=open]")
      end)
    end
  end

  test "the description takes what the toolbar inserts at the cursor, such as an emoji", %{
    user: user,
    account: account
  } do
    with_event_composer(user, account, fn composer ->
      assert has_element?(composer, "#event_description[data-insert-at-cursor]")
      assert has_element?(composer, "#composer_post_title[data-insert-text-at-cursor]")
    end)
  end

  describe "the New event button on /events" do
    test "opens the event composer, not the plain post one", %{user: user, account: account} do
      conn(user: user, account: account)
      |> visit("/events")
      |> wait_async()
      |> unwrap(fn view ->
        composer = Bonfire.UI.Common.Testing.Helpers.composer_view(view)

        # the button's own click, with whatever it pushes
        view |> element("#events_header_new") |> render_click()

        assert has_element?(composer, "#composer_type_policy_trigger")
        assert has_element?(composer, "input[name=starts_at]")
        Phoenix.LiveViewTest.render(view)
      end)
    end

    test "opens the event composer after the post composer was opened on the page", %{
      user: user,
      account: account
    } do
      conn(user: user, account: account)
      |> visit("/events")
      |> wait_async()
      |> unwrap(fn view ->
        composer = Bonfire.UI.Common.Testing.Helpers.composer_view(view)

        composer
        |> Phoenix.LiveViewTest.with_target("#smart_input")
        |> render_click("Bonfire.UI.Common.SmartInput:select_smart_input", %{
          "opts" => Jason.encode!(%{open: true})
        })

        refute has_element?(composer, "input[name=starts_at]")

        view |> element("#events_header_new") |> render_click()

        assert has_element?(composer, "#composer_type_policy_trigger")
        assert has_element?(composer, "input[name=starts_at]")
        Phoenix.LiveViewTest.render(view)
      end)
    end

    test "a type given as text resolves to the composer that declares it" do
      assert Bonfire.UI.Common.SmartInput.LiveHandler.active_smart_input_component(nil, "event") ==
               Bonfire.Gatherings.Web.CreateEventLive
    end
  end

  describe "the boundary modal's Who can attend section" do
    test "lists the attendance choices, starts on the preset's, and a choice is kept", %{
      user: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-role=type_policy_section]", "Who can attend")
        assert has_element?(composer, "[data-type-policy-section=open][checked]")

        refute has_element?(composer, "[data-type-policy-section=invite_only]")

        composer |> element("[data-type-policy-section=on_request]") |> render_click()
        # the choice is kept: the dropdown and the form follow it, and the modal opens on it
        assert has_element?(composer, "input[name=policy_membership][value=on_request]")
        assert has_element?(composer, "#composer_type_policy_trigger", "Ask to attend")

        # the modal stays open on the choice
        assert has_element?(composer, "[data-role=type_policy_section]")

        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-type-policy-section=on_request][checked]")
        refute has_element?(composer, "[data-type-policy-section=open][checked]")
      end)
    end

    test "starts on the chosen preset's attendance", %{user: user, account: account} do
      with_event_composer(user, account, fn composer ->
        choose_preset(composer, "local_community")
        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-type-policy-section='local:members'][checked]")
        refute has_element?(composer, "[data-type-policy-section=invite_only]")
      end)
    end

    test "offers invite only for a Private event only", %{user: user, account: account} do
      with_event_composer(user, account, fn composer ->
        choose_preset(composer, "private")
        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-type-policy-section=invite_only][checked]")
        assert has_element?(composer, "[data-type-policy-section=open]")
        assert has_element?(composer, "input[name=policy_membership][value=invite_only]")
      end)
    end
  end

  describe "the boundary modal's Who can invite section" do
    test "holds only \"Anyone who can see it\" on an open event, and all four on an invite-only one",
         %{user: user, account: account} do
      with_event_composer(user, account, fn composer ->
        section = "[data-role=who_can_invite_section]"
        anyone = "#{section} [data-type-policy-section=anyone_who_can_see]"

        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()
        assert has_element?(composer, section, "Who can invite")
        assert has_element?(composer, "#{anyone}[checked]")
        assert has_element?(composer, section, "Anyone who can see it")

        for level <- ["organisers", "one_level", "chain"],
            do: refute(has_element?(composer, "#{section} [data-type-policy-section=#{level}]"))

        choose_preset(composer, "private")
        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()

        for level <- ["organisers", "chain", "anyone_who_can_see"],
            do: assert(has_element?(composer, "#{section} [data-type-policy-section=#{level}]"))

        assert has_element?(composer, "#{section} [data-type-policy-section=one_level][checked]")
      end)
    end
  end

  describe "the default event preset" do
    test "follows the default post boundary when unset" do
      for {post_default, expected} <- [
            {:public, "open"},
            {:local, "local_community"},
            {:mentions, "private"},
            {:private, "private"},
            {"some-custom-acl-id", "private"}
          ] do
        user = fake_user!()

        {:ok, _} =
          Settings.put([:bonfire_boundaries, :default_boundary_preset], post_default,
            current_user: user,
            scope: :user
          )

        user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)

        assert EventPresets.default_key(current_user: user) == expected,
               "post default #{inspect(post_default)} should give #{expected}"
      end
    end

    test "its own setting wins over the post default", %{user: user} do
      {:ok, _} =
        Settings.put([:bonfire_boundaries, :default_boundary_preset], :local,
          current_user: user,
          scope: :user
        )

      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_event_preset], "ask_to_attend",
          current_user: user,
          scope: :user
        )

      user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)
      assert EventPresets.default_key(current_user: user) == "ask_to_attend"
    end

    test "is changed from the settings page", %{user: user, account: account} do
      conn(user: user, account: account)
      |> visit("/settings/user/bonfire_gatherings")
      |> assert_has("*", text: "Default event preset")
      |> select("Default event preset", option: "Local community")

      user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)
      assert EventPresets.default_key(current_user: user) == "local_community"
    end
  end

  describe "creating with a preset" do
    test "Open: anyone can see it and join it (needs the membership module)", %{user: user} do
      {:noreply, _} =
        LiveHandler.handle_event(
          "create_event",
          params(%{"policy_choice" => "open", "to_boundaries" => ["public"]}),
          socket(user)
        )

      event = event_named(user, "Repair café")
      remote = Bonfire.Social.Fake.fake_remote_user!()
      assert Bonfire.Boundaries.can?(remote, :read, event)
      assert Bonfire.Boundaries.can?(remote, :join, event)
    end

    test "Local community: a local user can join and a remote user cannot (needs the membership module)",
         %{user: user} do
      {:noreply, _} =
        LiveHandler.handle_event(
          "create_event",
          params(%{"policy_choice" => "local_community", "to_boundaries" => ["local"]}),
          socket(user)
        )

      event = event_named(user, "Repair café")
      assert Bonfire.Boundaries.can?(fake_user!(), :join, event)
      refute Bonfire.Boundaries.can?(Bonfire.Social.Fake.fake_remote_user!(), :join, event)
    end

    test "Ask to attend: others can request but not join (needs the membership module)", %{
      user: user
    } do
      {:noreply, _} =
        LiveHandler.handle_event(
          "create_event",
          params(%{"policy_choice" => "ask_to_attend"}),
          socket(user)
        )

      event = event_named(user, "Repair café")
      other = fake_user!()
      assert Bonfire.Boundaries.can?(other, :read, event)
      assert Bonfire.Boundaries.can?(other, :request, event)
      refute Bonfire.Boundaries.can?(other, :join, event)
    end

    test "Private: only the mentioned person can see and join it (needs the membership module)",
         %{user: user} do
      mentioned = fake_user!()
      other = fake_user!()

      {:noreply, _} =
        LiveHandler.handle_event(
          "create_event",
          params(%{
            "policy_choice" => "private",
            "to_boundaries" => ["mentions"],
            "post" => %{
              "post_content" => %{
                "name" => "Repair café",
                "html_body" => "Bring a lamp @#{e(mentioned, :character, :username, nil)}"
              }
            }
          }),
          socket(user)
        )

      event = event_named(user, "Repair café")
      assert Bonfire.Boundaries.can?(mentioned, :read, event)
      assert Bonfire.Boundaries.can?(mentioned, :join, event)
      refute Bonfire.Boundaries.can?(other, :read, event)
      refute Bonfire.Boundaries.can?(other, :join, event)
    end
  end
end
