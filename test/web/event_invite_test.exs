defmodule Bonfire.Gatherings.Web.EventInviteTest do
  @moduledoc "The Invite action on an event (in its boost menu and in the answer box), the picker it opens, and the \"Who can invite\" choice on the create form."
  use Bonfire.Gatherings.ConnCase, async: false
  use Repatch.ExUnit
  use Bonfire.Common.Utils

  import Phoenix.LiveViewTest,
    only: [
      has_element?: 2,
      has_element?: 3,
      render_click: 1,
      render_click: 3,
      render_submit: 2,
      element: 2,
      element: 3
    ]

  import PhoenixTest

  alias Bonfire.Common.Settings
  alias Bonfire.Gatherings.Events

  @composer_type "Bonfire.Gatherings.Web.CreateEventLive"

  setup do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    Process.put([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation], true)

    on_exit(fn ->
      Process.delete([:bonfire_gatherings, Bonfire.Gatherings.Events, :local_creation])
    end)

    account = fake_account!()
    organiser = fake_user!(account)

    {:ok, account: account, organiser: organiser, conn: conn(user: organiser, account: account)}
  end

  defp event!(user, name, boundary, membership) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        membership: membership,
        event_attrs: %{
          post_content: %{name: name},
          time_span: %{
            has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
            has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
          }
        }
      )

    event
  end

  defp invite_only_instance! do
    Repatch.patch(Bonfire.Me.Accounts, :instance_is_invite_only?, [mode: :shared], fn -> true end)
  end

  defp signed_in do
    account = fake_account!()
    user = fake_user!(account)
    {user, conn(user: user, account: account)}
  end

  defp open(conn, object) do
    conn
    |> visit("/discussion/#{object.id}")
    |> wait_async()
  end

  describe "the Invite action" do
    test "shows in the boost menu of an event, and not of a post", %{
      conn: conn,
      organiser: organiser
    } do
      event = event!(organiser, "Harvest Supper", "public", "open")

      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: organiser,
          boundary: "public",
          post_attrs: %{post_content: %{html_body: "just a post"}}
        )

      conn
      |> open(event)
      |> assert_has("[data-role=boost_enabled]")
      |> assert_has("[data-role=invite_action][data-in=boost_menu]")

      conn
      |> open(post)
      |> assert_has("[data-role=boost_enabled]")
      |> refute_has("[data-role=invite_action]")
    end

    test "is next to Add to calendar in the row of the counts, and opens the picker", %{
      organiser: organiser
    } do
      event = event!(organiser, "Harvest Supper", "public", "open")
      {_user, conn} = signed_in()

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row]")
      |> assert_has("[data-role=rsvp_row] [data-role=add_to_calendar]")
      |> unwrap(fn view ->
        view
        |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
        |> render_click()

        assert has_element?(view, "[data-role=invite_picker]")
        Phoenix.LiveViewTest.render(view)
      end)
    end

    test "on a Private event shows only to someone who may invite", %{
      organiser: organiser,
      conn: organiser_conn
    } do
      event = event!(organiser, "Secret Supper", "public", "invite_only")

      {guest, guest_conn} = signed_in()
      refute Bonfire.Boundaries.can?(guest, :invite, event)

      organiser_conn
      |> open(event)
      |> assert_has("[data-role=invite_action][data-in=boost_menu]")

      guest_conn
      |> open(event)
      |> assert_has("[data-id=event_preview]", text: "Secret Supper")
      |> refute_has("[data-role=invite_action]")
    end
  end

  describe "the Share menu in the answer row" do
    @row_menu "[data-role=rsvp_row] [data-role=share_menu]"

    test "is beside Invite, and has the QR code of the event's page", %{
      conn: conn,
      organiser: organiser
    } do
      event = event!(organiser, "Harvest Supper", "public", "open")

      image =
        Bonfire.UI.Common.QRCodeController.path(
          Bonfire.Common.URIs.canonical_url(event, preload_if_needed: true),
          "ph:calendar-blank-duotone"
        )

      conn
      |> open(event)
      |> assert_has("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row]")
      |> assert_has("#{@row_menu} button", text: "Share")
      |> assert_has("#{@row_menu} [data-role=boost_enabled]")
      |> click_button("#{@row_menu} [data-role=qr_link]", "Share QR code")
      |> assert_has("[data-role=qr_code] img[src='#{image}']")
      |> refute_has("[data-role=qr_closed_note]")
    end

    test "on an invite-only event shows without Invite to someone who may not invite, and says the link only opens the page",
         %{organiser: organiser} do
      event = event!(organiser, "Secret Supper", "public", "invite_only")
      {guest, guest_conn} = signed_in()
      refute Bonfire.Boundaries.can?(guest, :invite, event)

      guest_conn
      |> open(event)
      |> assert_has(@row_menu)
      |> refute_has("[data-role=invite_action]")
      |> click_button("#{@row_menu} [data-role=qr_link]", "Share QR code")
      |> assert_has("[data-role=qr_closed_note]", text: "This only opens the page")
    end

    test "shows to a visitor", %{organiser: organiser} do
      event = event!(organiser, "Harvest Supper", "public", "open")

      conn()
      |> get_conn_render("/discussion/#{event.id}")
      |> assert_has("#{@row_menu} [data-role=qr_link]", text: "Share QR code")
    end
  end

  describe "the Invite action on an event hosted elsewhere" do
    @remote_organiser "https://mocked.local/users/karen"

    defp remote_event!(name, join_mode) do
      {:ok, data} =
        ActivityPub.Federator.Transformer.handle_incoming(%{
          "@context" => "https://www.w3.org/ns/activitystreams",
          "type" => "Event",
          "id" => "https://mocked.local/events/#{Needle.UID.generate()}",
          "attributedTo" => @remote_organiser,
          "name" => name,
          "joinMode" => join_mode,
          "startTime" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600, :second)),
          "endTime" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 7200, :second)),
          "to" => ["https://www.w3.org/ns/activitystreams#Public"]
        })

      {:ok, event} = Bonfire.Federate.ActivityPub.Incoming.receive_activity(data)
      event
    end

    # an invite-only event from its host, and the `Invite` its organiser sends to our person
    defp invited_by_remote_organiser!(user) do
      event = remote_event!("Faraway Feast", "invite")
      {:ok, %{ap_id: invitee_id}} = ActivityPub.Actor.get_cached(pointer: user)
      {:ok, %{data: %{"id" => event_id}}} = ActivityPub.Object.get_cached(pointer: event)

      {:ok, _} =
        ActivityPub.Federator.Transformer.handle_incoming(%{
          "@context" => "https://www.w3.org/ns/activitystreams",
          "type" => "Invite",
          "id" => "#{event_id}/invite",
          "actor" => @remote_organiser,
          "object" => event_id,
          "to" => [invitee_id]
        })

      event
    end

    test "is hidden even from someone its organiser invited, as only the host offers invitations",
         %{} do
      {invitee, invitee_conn} = signed_in()
      event = invited_by_remote_organiser!(invitee)

      invitee_conn
      |> open(event)
      |> assert_has("[data-id=event_preview]", text: "Faraway Feast")
      |> refute_has("[data-role=invite_action]")
    end

    test "is hidden from a viewer of a public one", %{} do
      {viewer, viewer_conn} = signed_in()
      event = remote_event!("Open Faraway Feast", "free")

      assert Bonfire.Boundaries.can?(viewer, :read, event), "control: they can see it"

      viewer_conn
      |> open(event)
      |> assert_has("[data-id=event_preview]", text: "Open Faraway Feast")
      |> refute_has("[data-role=invite_action]")
    end
  end

  describe "the picker" do
    test "picking a person and confirming invites them, with a flash of how many", %{
      conn: conn,
      organiser: organiser
    } do
      event = event!(organiser, "Harvest Supper", "public", "open")
      friend = fake_user!(fake_account!())

      conn
      |> open(event)
      |> unwrap(fn view ->
        view
        |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
        |> render_click()

        assert has_element?(view, "[data-role=contact_picker_submit][disabled]")
        refute has_element?(view, "[data-role=invite_picker] h3")

        view
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{"id" => id(friend), "name" => "Friend", "type" => "user"})

        assert has_element?(view, "[data-role=contact_picker_selected]", "Friend")
        refute has_element?(view, "[data-role=contact_picker_submit][disabled]")

        view |> element("[data-role=contact_picker_submit]") |> render_click()

        assert Phoenix.LiveViewTest.render(view) =~ "1 person invited"
        Phoenix.LiveViewTest.render(view)
      end)

      assert [_] = invited_edges(friend, event)
    end

    if Bonfire.Common.Extend.extension_enabled?(:bonfire_invite_links) do
      test "lets someone who may invite to the instance choose that people elsewhere can sign up, off by default" do
        account = fake_account!()
        admin = fake_admin!(account)
        event = event!(admin, "Harvest Supper", "public", "open")
        toggle = "[data-role=invite_picker] [data-role=invite_with_signup]"
        submit = "[data-role=contact_picker_submit]"

        open_picker = fn view ->
          view
          |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
          |> render_click()
        end

        # control: signups are open, so there is nothing to choose
        conn(user: admin, account: account)
        |> open(event)
        |> unwrap(fn view ->
          open_picker.(view)
          assert has_element?(view, submit)
          refute has_element?(view, toggle)
          Phoenix.LiveViewTest.render(view)
        end)

        invite_only_instance!()

        conn(user: admin, account: account)
        |> open(event)
        |> unwrap(fn view ->
          open_picker.(view)
          refute has_element?(view, "#{toggle} input[checked]")
          refute has_element?(view, "#{submit}[phx-value-signup=true]")

          view |> element("#{toggle} input") |> render_click()
          assert has_element?(view, "#{toggle} input[checked]")
          assert has_element?(view, "#{submit}[phx-value-signup=true]")
          Phoenix.LiveViewTest.render(view)
        end)
      end

      test "doesn't offer signing up to someone who may not invite to the instance", %{
        conn: conn,
        organiser: organiser
      } do
        invite_only_instance!()

        conn
        |> open(event!(organiser, "Harvest Supper", "public", "open"))
        |> unwrap(fn view ->
          view
          |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
          |> render_click()

          assert has_element?(view, "[data-role=contact_picker_submit]")
          refute has_element?(view, "[data-role=invite_with_signup]")
          Phoenix.LiveViewTest.render(view)
        end)
      end

      test "makes a link to the event below the people, which lets in whoever uses it", %{
        conn: conn,
        organiser: organiser
      } do
        event = event!(organiser, "Harvest Supper", "mentions", "invite_only")
        friend = fake_user!(fake_account!())

        conn
        |> open(event)
        |> unwrap(fn view ->
          view
          |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
          |> render_click()

          view
          |> element("[data-role=invite_picker] form[data-id=generate_invite_link]")
          |> render_submit(%{"invite_link" => %{"max_uses" => "2", "max_days_valid" => "7"}})

          assert has_element?(view, "#invites_list input[value*='/invitation/']")

          assert %{edges: [link]} =
                   Bonfire.Invite.Links.list_paginated([], current_user: organiser, object: event)

          # the QR code opens with the event's icon, not the one for invites to the instance
          image =
            Bonfire.UI.Common.QRCodeController.path(
              Bonfire.Invite.Links.link_url(link),
              "ph:calendar-blank-duotone"
            )

          view |> element("#invites_list [data-role=qr_link]") |> render_click()
          assert has_element?(view, "[data-role=qr_code] img[src='#{image}']")

          Phoenix.LiveViewTest.render(view)
        end)

        assert %{edges: [link]} =
                 Bonfire.Invite.Links.list_paginated([], current_user: organiser, object: event)

        assert {:ok, _} = Bonfire.Invite.Links.use_link(friend, link.id)
        assert [_] = invited_edges(friend, event)
      end
    end

    test "confirming from a picker left open past the event's end says it has ended", %{
      conn: conn,
      organiser: organiser
    } do
      event = event!(organiser, "Harvest Supper", "public", "open")
      friend = fake_user!(fake_account!())

      conn
      |> open(event)
      |> unwrap(fn view ->
        view
        |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
        |> render_click()

        view
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{"id" => id(friend), "name" => "Friend", "type" => "user"})

        import Ecto.Query

        from(t in Bonfire.Data.Time.TimeSpan, where: t.id == ^event.id)
        |> Bonfire.Common.Repo.update_all(
          set: [
            has_beginning: DateTime.add(DateTime.utc_now(), -7200, :second),
            has_end: DateTime.add(DateTime.utc_now(), -3600, :second)
          ]
        )

        view |> element("[data-role=contact_picker_submit]") |> render_click()

        assert Phoenix.LiveViewTest.render(view) =~ "This event has ended"
        Phoenix.LiveViewTest.render(view)
      end)

      assert [] = invited_edges(friend, event)
    end

    test "picking a circle invites its members", %{conn: conn, organiser: organiser} do
      event = event!(organiser, "Harvest Supper", "public", "open")
      friend = fake_user!(fake_account!())

      {:ok, circle} =
        Bonfire.Boundaries.Circles.create(organiser, %{named: %{name: "supper club"}})

      {:ok, _} =
        Bonfire.Boundaries.Circles.add_to_circles(friend, circle, current_user: organiser)

      conn
      |> open(event)
      |> unwrap(fn view ->
        view
        |> element("[data-role=rsvp_row] [data-role=invite_action][data-in=rsvp_row] button")
        |> render_click()

        view
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{
          "id" => id(circle),
          "name" => "supper club",
          "type" => "circle"
        })

        assert has_element?(view, "[data-role=contact_picker_selected]", "supper club")

        view |> element("[data-role=contact_picker_submit]") |> render_click()
        assert Phoenix.LiveViewTest.render(view) =~ "1 person invited"
        Phoenix.LiveViewTest.render(view)
      end)

      assert [_] = invited_edges(friend, event)
    end

    defp invited_edges(person, event) do
      import Ecto.Query

      from(e in Bonfire.Data.Edges.Edge,
        where:
          e.subject_id == ^person.id and e.object_id == ^event.id and
            e.table_id == ^Bonfire.Invite.Links.Invited.__pointers__(:table_id)
      )
      |> Bonfire.Common.Repo.all()
    end
  end

  describe "the Invite people field of the create form" do
    defp socket(user),
      do: %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, __context__: %{current_user: user}, flash: %{}}
      }

    defp create_params(overrides) do
      Map.merge(
        %{
          "post" => %{
            "post_content" => %{"name" => "Repair café", "html_body" => "Bring a broken lamp"}
          },
          "starts_at" => "2030-06-01T16:00:00.000Z",
          "timezone" => "Europe/Rome",
          "to_boundaries" => ["public"]
        },
        overrides
      )
    end

    defp event_named(user, name) do
      %{edges: events} = Events.list_upcoming(current_user: user)

      events
      |> Bonfire.Common.Repo.maybe_preload([:post_content])
      |> Enum.find(&(e(&1, :post_content, :name, nil) == name))
    end

    test "the field is on the create form, with the picker behind a button", %{
      organiser: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        assert has_element?(composer, "[data-role=event_invite]", "Invite people")
        assert has_element?(composer, "[data-role=event_invite] [data-role=open_modal]")
      end)
    end

    test "the form offers letting people elsewhere sign up, only to someone who may invite to the instance",
         %{
           organiser: user,
           account: account
         } do
      invite_only_instance!()
      toggle = "[data-role=event_invite] input[type=checkbox][name=invite_with_signup]"

      with_event_composer(user, account, fn composer ->
        assert has_element?(composer, "[data-role=event_invite]")
        refute has_element?(composer, toggle)
      end)

      admin_account = fake_account!()

      with_event_composer(fake_admin!(admin_account), admin_account, fn composer ->
        assert has_element?(composer, toggle)
        refute has_element?(composer, toggle <> "[checked]")
      end)
    end

    test "the Add people button opens the picker, and a person picked shows on the form", %{
      organiser: user,
      account: account
    } do
      friend = fake_user!(fake_account!())

      with_event_composer(user, account, fn composer ->
        composer
        |> element("[data-role=event_invite] [data-role=open_modal]")
        |> render_click()

        assert has_element?(composer, "[data-role=invite_picker]")

        composer
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{"id" => id(friend), "name" => "Friend", "type" => "user"})

        assert has_element?(composer, "[data-role=event_invite_picks]", "Friend")
        assert has_element?(composer, "input[name='invite_ids[]'][value='#{id(friend)}']")

        # the picker stays open, and a second pick adds to the first
        assert has_element?(composer, "[data-role=invite_picker]")
        other = fake_user!(fake_account!())

        composer
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{"id" => id(other), "name" => "Other", "type" => "user"})

        assert has_element?(composer, "[data-role=invite_picker]")
        # the composer is still the event form, not reset to the post form
        assert has_element?(composer, "input[name=starts_at]")
        assert has_element?(composer, "#composer_type_policy_trigger")
        assert has_element?(composer, "[data-role=event_invite_picks]", "Friend")
        assert has_element?(composer, "[data-role=event_invite_picks]", "Other")
        assert has_element?(composer, "input[name='invite_ids[]'][value='#{id(friend)}']")
        assert has_element?(composer, "input[name='invite_ids[]'][value='#{id(other)}']")
      end)
    end

    test "closing the picker and reopening it starts from the people picked", %{
      organiser: user,
      account: account
    } do
      friend = fake_user!(fake_account!())

      with_event_composer(user, account, fn composer ->
        composer |> element("[data-role=event_invite] [data-role=open_modal]") |> render_click()

        composer
        |> Phoenix.LiveViewTest.with_target("[data-role=invite_picker]")
        |> render_click("toggle", %{"id" => id(friend), "name" => "Friend", "type" => "user"})

        composer |> element("[data-role=close-modal]") |> render_click()
        assert has_element?(composer, "#persistent_modal.modal-closed")

        composer |> element("[data-role=event_invite] [data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-role=invite_picker]")
        assert has_element?(composer, "[data-role=contact_picker_selected]", "Friend")
      end)
    end

    test "a circle picked is added, with the picker open and the composer kept", %{
      organiser: user,
      account: account
    } do
      {:ok, _circle} = Bonfire.Boundaries.Circles.create(user, %{named: %{name: "regulars"}})

      with_event_composer(user, account, fn composer ->
        composer |> element("[data-role=event_invite] [data-role=open_modal]") |> render_click()

        composer
        |> element("[data-role=invite_picker] [data-role=contact_picker_circle]", "regulars")
        |> render_click()

        assert has_element?(composer, "[data-role=invite_picker]")
        assert has_element?(composer, "[data-role=event_invite_picks]", "regulars")
        assert has_element?(composer, "[data-role=event_invite]")
        assert has_element?(composer, "input[name=place]")
        assert has_element?(composer, "input[name=starts_at]")
        assert has_element?(composer, "#composer_type_policy_trigger")
      end)
    end

    test "a boundary choice leaves the boundary modal open, and Add people then shows the picker",
         %{organiser: user, account: account} do
      with_event_composer(user, account, fn composer ->
        open_modal(composer)
        assert has_element?(composer, "[data-role=type_policy_section]")

        composer |> element("[data-type-policy-section=on_request]") |> render_click()
        assert has_element?(composer, "[data-role=type_policy_section]")

        composer |> element("[data-role=event_invite] [data-role=open_modal]") |> render_click()
        assert has_element?(composer, "[data-role=invite_picker]")
        refute has_element?(composer, "[data-role=type_policy_section]")
      end)
    end

    test "people and circle members picked are invited once the event is created", %{
      organiser: user
    } do
      [a, b, member] = for _ <- 1..3, do: fake_user!(fake_account!())
      {:ok, circle} = Bonfire.Boundaries.Circles.create(user, %{named: %{name: "regulars"}})
      {:ok, _} = Bonfire.Boundaries.Circles.add_to_circles(member, circle, current_user: user)

      assert {:noreply, socket} =
               Bonfire.Gatherings.LiveHandler.handle_event(
                 "create_event",
                 create_params(%{
                   "invite_ids" => [id(a), id(b)],
                   "invite_circle_ids" => [id(circle)]
                 }),
                 socket(user)
               )

      event = event_named(user, "Repair café")
      assert event
      for person <- [a, b, member], do: assert([_] = invited_edges(person, event))
      assert inspect(socket.assigns.flash) =~ "3 people invited"
    end

    test "a person who cannot be invited is reported, and the event is still created", %{
      organiser: user
    } do
      [a, blocker] = for _ <- 1..2, do: fake_user!(fake_account!())
      {:ok, _} = Bonfire.Boundaries.Blocks.block(user, :ghost, current_user: blocker)

      assert {:noreply, socket} =
               Bonfire.Gatherings.LiveHandler.handle_event(
                 "create_event",
                 create_params(%{"invite_ids" => [id(a), id(blocker)]}),
                 socket(user)
               )

      event = event_named(user, "Repair café")
      assert event
      assert [_] = invited_edges(a, event)
      assert [] = invited_edges(blocker, event)
      assert inspect(socket.assigns.flash) =~ "1 person invited"
      assert inspect(socket.assigns.flash) =~ "Could not invite"
    end
  end

  describe "the create form's Who can invite" do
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

    defp open_modal(composer),
      do:
        composer |> element("#define_permissions button[data-role=open_modal]") |> render_click()

    test "starts on Only organisers and posts the choice", %{
      organiser: user,
      account: account
    } do
      with_event_composer(user, account, fn composer ->
        open_modal(composer)
        section = "[data-role=who_can_invite_section]"

        assert has_element?(composer, "#{section} [data-type-policy-section=anyone_who_can_see]")
        assert has_element?(composer, section, "Anyone who can see it")

        for level <- ["organisers", "one_level", "chain"],
            do: refute(has_element?(composer, "#{section} [data-type-policy-section=#{level}]"))

        composer
        |> element("[data-type-policy=private]")
        |> render_click()

        open_modal(composer)
        assert has_element?(composer, "[data-role=who_can_invite_section]", "Who can invite")
        section = "[data-role=who_can_invite_section]"
        assert has_element?(composer, "#{section} [data-type-policy-section=one_level][checked]")
        assert has_element?(composer, section, "Only organisers")
        assert has_element?(composer, section, "Organisers and the people they invite")
        assert has_element?(composer, section, "Anyone invited")
        assert has_element?(composer, "#{section} [data-type-policy-section=chain]")
        assert has_element?(composer, "input[name=policy_who_can_invite][value=one_level]")

        composer
        |> element("[data-role=who_can_invite_section] [data-type-policy-section=chain]")
        |> render_click()

        assert has_element?(composer, "input[name=policy_who_can_invite][value=chain]")

        open_modal(composer)

        assert has_element?(
                 composer,
                 "[data-role=who_can_invite_section] [data-type-policy-section=chain][checked]"
               )
      end)
    end

    test "starts on the default setting", %{organiser: user, account: account} do
      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_who_can_invite], "chain",
          current_user: user,
          scope: :user
        )

      user = Bonfire.Common.Repo.maybe_preload(user, :settings, force: true)

      with_event_composer(user, account, fn composer ->
        composer |> element("[data-type-policy=private]") |> render_click()
        assert has_element?(composer, "input[name=policy_who_can_invite][value=chain]")
      end)
    end
  end
end
