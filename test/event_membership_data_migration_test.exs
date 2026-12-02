defmodule Bonfire.Gatherings.EventMembershipDataMigrationTest do
  @moduledoc "Events made here before attendance had its own option have no membership, so nobody may join them: the data migration gives them `open`, and leaves alone the ones that already take someone's choice, and the ones hosted elsewhere."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.EventMembershipDataMigration, as: Migration

  defp event!(user, boundary \\ "public") do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        # as events were made before they took a membership
        membership: false,
        event_attrs: %{
          post_content: %{name: "A gathering"},
          time_span: %{
            has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
            has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
          }
        }
      )

    event
  end

  defp migrate!, do: Migration.migrate(Repo.all(Migration.base_query()))

  test "a local event with no membership may be joined by anyone after it, local or remote" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    organiser = fake_user!(fake_account!())
    local = fake_user!(fake_account!())
    remote = Bonfire.Social.Fake.fake_remote_user!()
    event = event!(organiser)

    refute Bonfire.Boundaries.can?(local, :join, event)
    refute Bonfire.Boundaries.can?(remote, :join, event)

    migrate!()

    assert Bonfire.Boundaries.can?(local, :join, event)
    assert Bonfire.Boundaries.can?(remote, :join, event)
    assert Bonfire.Boundaries.can?(local, :request, event)
  end

  test "an event that already has a membership keeps it" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    organiser = fake_user!(fake_account!())
    local = fake_user!(fake_account!())
    remote = Bonfire.Social.Fake.fake_remote_user!()
    event = event!(organiser, "local")

    :ok =
      Bonfire.Boundaries.Dimensions.apply_membership(event, "local:members",
        skip_boundary_check: true,
        replace: false
      )

    migrate!()

    assert Bonfire.Boundaries.can?(local, :join, event)
    refute Bonfire.Boundaries.can?(remote, :join, event)
  end

  test "an event hosted elsewhere is left as its host's joinMode made it" do
    Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
    remote = Bonfire.Social.Fake.fake_remote_user!()
    local = fake_user!(fake_account!())
    event = event!(remote)

    migrate!()

    refute Bonfire.Boundaries.can?(local, :join, event)
  end

  test "running it again changes nothing and raises nothing" do
    organiser = fake_user!(fake_account!())
    local = fake_user!(fake_account!())
    event = event!(organiser)

    migrate!()
    migrate!()

    assert Bonfire.Boundaries.can?(local, :join, event)
    assert Bonfire.Boundaries.Presets.membership_slug(event) == "open"
  end
end
