defmodule Bonfire.Gatherings.Web.EventBoundaryLabelTest do
  @moduledoc "An event's boundary label names its event preset (who can see it and who can attend it), where a post's names only who can see it: in the label made from its loaded boundary, and in the label its card shows."
  use Bonfire.Gatherings.ConnCase, async: false
  import PhoenixTest

  alias Bonfire.Boundaries
  alias Bonfire.Boundaries.Presets
  alias Bonfire.Gatherings.Events

  setup do
    account = fake_account!()
    organiser = fake_user!(account)

    {:ok, conn: conn(user: organiser, account: account), organiser: organiser}
  end

  defp event!(user, name, membership, boundary) do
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

  # the boundary as a feed loads it, with the membership of an event
  defp loaded(object, membership?) do
    Boundaries.boundaries_on_objects([object.id], nil,
      membership_object_ids: if(membership?, do: [object.id], else: [])
    )
    |> Map.get(object.id)
  end

  # the label of a boundary tuple, which is plain text or a map with the name, icon and description
  defp label({_slug, %{name: name}}), do: name
  defp label({_slug, name}), do: name

  test "narrowing who can see an event leaves who can attend it as it was", %{
    organiser: organiser
  } do
    event = event!(organiser, "Narrowed Supper", "open", "public")
    join_acl_id = Boundaries.Acls.get_id!(:everyone_may_join)
    acl_ids = fn -> Boundaries.Controlleds.list_acl_ids_on_objects([event.id])[event.id] end
    assert join_acl_id in acl_ids.(), "control: anyone may attend"

    assert {:ok, _} =
             Bonfire.Social.Objects.reset_preset_boundary(organiser, event, nil,
               to_boundaries: "mentions"
             )

    assert join_acl_id in acl_ids.()
    refute Boundaries.Acls.get_id!(:everyone_may_see_read) in acl_ids.()
  end

  describe "the label made from an event's loaded boundary" do
    test "is Ask to attend for a public event people ask to attend", %{organiser: organiser} do
      event = event!(organiser, "Ask Supper", "on_request", "public")

      assert event
             |> loaded(true)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Ask to attend"
    end

    test "is Open for a public event anyone can attend", %{organiser: organiser} do
      event = event!(organiser, "Open Supper", "open", "public")

      assert event
             |> loaded(true)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Open"
    end

    test "is Local community for a local event for local people", %{organiser: organiser} do
      event = event!(organiser, "Local Supper", "local:members", "local")

      assert event
             |> loaded(true)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Local community"
    end

    test "is Private for an event shown to the people it mentions, by invitation", %{
      organiser: organiser
    } do
      event = event!(organiser, "Private Supper", "invite_only", "mentions")

      assert event
             |> loaded(true)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Private"
    end

    test "gives the two labels for a pair no preset has: public, and only local people attend", %{
      organiser: organiser
    } do
      event = event!(organiser, "Neighbours' Supper", "open", "public")

      :ok =
        Bonfire.Boundaries.Dimensions.apply_membership(event, "local:members",
          skip_boundary_check: true
        )

      assert event
             |> loaded(true)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Public, Users of this instance"
    end

    test "reads the membership from the event's ACLs when the boundary has none", %{
      organiser: organiser
    } do
      event = event!(organiser, "Ask Supper Too", "on_request", "public")
      boundary = loaded(event, false)

      refute Map.has_key?(boundary, :membership_acl_ids)

      assert boundary
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Gatherings.Event)
             |> label() ==
               "Ask to attend"
    end

    test "is Public for a post, whatever its ACLs", %{organiser: organiser} do
      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: organiser,
          post_attrs: %{post_content: %{html_body: "a post"}},
          boundary: "public"
        )

      assert post
             |> loaded(false)
             |> Presets.preset_boundary_tuple_from_acl(Bonfire.Data.Social.Post)
             |> label() ==
               "Public"
    end
  end

  # the boundary the card's "More actions" menu shows, in its "Boundary details" modal
  defp boundary_details(session) do
    session
    |> open_more_menu()
    |> click_button("[data-id=boundary_details] [data-role=open_modal]", "Boundary details")
  end

  describe "the label an event's card shows in its more actions menu" do
    test "is Ask to attend for a public event people ask to attend", %{
      conn: conn,
      organiser: organiser
    } do
      event = event!(organiser, "Ask Supper", "on_request", "public")

      conn
      |> visit("/discussion/#{event.id}")
      |> wait_async()
      |> assert_has("[data-id=event_preview]", text: "Ask Supper")
      |> boundary_details()
      |> assert_has("[data-id=preset]", text: "Ask to attend")
    end

    test "is Open for a public event anyone can attend", %{conn: conn, organiser: organiser} do
      event = event!(organiser, "Open Supper", "open", "public")

      conn
      |> visit("/discussion/#{event.id}")
      |> wait_async()
      |> assert_has("[data-id=event_preview]", text: "Open Supper")
      |> boundary_details()
      |> assert_has("[data-id=preset]", text: "Open")
    end

    test "is Public for a post", %{conn: conn, organiser: organiser} do
      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: organiser,
          post_attrs: %{post_content: %{html_body: "a post for everyone"}},
          boundary: "public"
        )

      conn
      |> visit("/discussion/#{post.id}")
      |> wait_async()
      |> boundary_details()
      |> assert_has("[data-scope=public-boundary-set]", text: "Public")
      |> refute_has("[data-id=preset]")
    end
  end
end
