defmodule Bonfire.Gatherings.RemoteEventMembershipDataMigrationTest do
  @moduledoc "Events hosted elsewhere that arrived with no membership, or as invite only but still holding the public's grant to ask: the data migration gives those not yet ended what their host's document says, and leaves past ones and those with no stored document as they are."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Boundaries.Controlleds
  alias Bonfire.Boundaries.Dimensions
  alias Bonfire.Boundaries.Presets
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RemoteEventMembershipDataMigration, as: Migration
  alias Bonfire.Gatherings.RSVPs

  @organiser "https://mocked.local/users/karen"

  setup do
    Process.put(:federating, true)

    Tesla.Mock.mock_global(fn
      %{method: :get, url: @organiser} ->
        Tesla.Mock.json(Bonfire.Federate.ActivityPub.Simulate.actor_json(@organiser))

      env ->
        ActivityPub.Test.HttpRequestMock.request(env)
    end)

    :ok
  end

  defp in_days(days), do: DateTime.utc_now() |> DateTime.add(days, :day) |> DateTime.to_iso8601()

  # the event as its host sends it, so it has a stored ActivityPub object
  defp ingest!(join_mode, times \\ %{}) do
    {:ok, data} =
      ActivityPub.Federator.Transformer.handle_incoming(
        Map.merge(
          %{
            "@context" => "https://www.w3.org/ns/activitystreams",
            "type" => "Event",
            "id" => "https://events.local/events/#{Needle.UID.generate()}",
            "attributedTo" => @organiser,
            "name" => "Far Away Fair",
            "startTime" => in_days(1),
            "to" => ["https://www.w3.org/ns/activitystreams#Public"]
          },
          Map.merge(if(join_mode, do: %{"joinMode" => join_mode}, else: %{}), times)
        )
      )

    {:ok, event} = Bonfire.Federate.ActivityPub.Incoming.receive_activity(data)

    event
  end

  # as an event was left with no membership: only the public boundary, whose grant to ask it holds
  defp without_membership(event) do
    :ok =
      Dimensions.remove_slugs(event, [Presets.membership_slug(event)], skip_boundary_check: true)

    with_public_ask(event)
  end

  defp with_public_ask(event) do
    Controlleds.add_acls(event, :everyone_may_request, skip_boundary_check: true)
    event
  end

  defp migrate!, do: Migration.migrate(Repo.all(Migration.base_query()))

  defp user!, do: fake_user!(fake_account!())

  test "an invite only event still holding the public's grant to ask loses it" do
    event = ingest!("invite") |> with_public_ask()

    assert {:ok, :requested} = RSVPs.answer(user!(), event, :going),
           "before: it can be asked to attend"

    migrate!()

    assert Presets.membership_slug(event) == "invite_only"
    assert {:error, _} = RSVPs.answer(user!(), event, :going)
  end

  test "an event with no membership gets the one its joinMode says" do
    invite = ingest!("invite") |> without_membership()
    open = ingest!(nil) |> without_membership()
    asked = ingest!("restricted") |> without_membership()
    user = user!()

    refute Bonfire.Boundaries.can?(user, :join, open), "before"

    migrate!()

    refute Bonfire.Boundaries.can?(user, :request, invite)
    assert Presets.membership_slug(open) == "open"
    assert Bonfire.Boundaries.can?(user, :join, open)
    assert Presets.membership_slug(asked) == "on_request"
    refute Bonfire.Boundaries.can?(user, :join, asked)
  end

  test "an event under way is repaired, and one that has ended is left as it is" do
    under_way =
      ingest!("invite", %{"startTime" => in_days(-1), "endTime" => in_days(1)})
      |> with_public_ask()

    ended =
      ingest!("invite", %{"startTime" => in_days(-3), "endTime" => in_days(-2)})
      |> with_public_ask()

    started_with_no_end = ingest!("invite", %{"startTime" => in_days(-1)}) |> with_public_ask()

    ended_without_membership =
      ingest!(nil, %{"startTime" => in_days(-3), "endTime" => in_days(-2)})
      |> without_membership()

    user = user!()

    migrate!()

    refute Bonfire.Boundaries.can?(user, :join, ended_without_membership)
    refute Bonfire.Boundaries.can?(user, :request, under_way)
    assert Bonfire.Boundaries.can?(user, :request, ended)
    assert Bonfire.Boundaries.can?(user, :request, started_with_no_end)
  end

  test "an event with no stored ActivityPub object is left as it is" do
    remote = Bonfire.Social.Fake.fake_remote_user!()

    {:ok, event} =
      Events.create(
        current_user: remote,
        boundary: "public",
        membership: false,
        event_attrs: %{
          post_content: %{name: "A gathering"},
          time_span: %{has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second)}
        }
      )

    user = user!()

    migrate!()

    assert Bonfire.Boundaries.can?(user, :request, event)
    refute Bonfire.Boundaries.can?(user, :join, event)
  end

  test "an event hosted here is not touched, and running it twice changes nothing" do
    {:ok, local} =
      Events.create(
        current_user: user!(),
        boundary: "public",
        membership: false,
        event_attrs: %{
          post_content: %{name: "Ours"},
          time_span: %{has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second)}
        }
      )

    open = ingest!(nil) |> without_membership()
    user = user!()

    migrate!()
    migrate!()

    refute Bonfire.Boundaries.can?(user, :join, local)
    assert Presets.membership_slug(open) == "open"
  end
end
