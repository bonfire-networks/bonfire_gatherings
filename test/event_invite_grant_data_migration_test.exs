defmodule Bonfire.Gatherings.EventInviteGrantDataMigrationTest do
  @moduledoc "Events made before who may invite was set on their boundary: the data migration gives those not yet ended, and not invite-only, `:invite` for anyone who can see them, and leaves the rest as they are."
  use Bonfire.Gatherings.DataCase, async: false

  import Bonfire.Me.Fake
  alias Bonfire.Boundaries.Dimensions
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.EventInviteGrantDataMigration, as: Migration
  alias Bonfire.Gatherings.Events

  defp user!, do: fake_user!(fake_account!())

  defp in_hours(hours), do: DateTime.add(DateTime.utc_now(), hours, :hour)

  # as an event was left before: its membership, and no `:invite` for its viewers
  defp event_before!(slug, starts \\ 1, ends \\ 2) do
    {:ok, event} =
      Events.create(
        current_user: user!(),
        boundary: "public",
        membership: false,
        event_attrs: %{
          post_content: %{name: "A gathering"},
          time_span: %{has_beginning: in_hours(starts), has_end: in_hours(ends)}
        }
      )

    :ok = Dimensions.apply_membership(event, slug, skip_boundary_check: true)
    event
  end

  defp migrate!, do: Migration.migrate(Repo.all(Migration.base_query()))

  defp invite?(user, event), do: Bonfire.Boundaries.can?(user, :invite, event) == true

  test "an event that is not invite-only, and has not ended, lets its viewers invite" do
    events = for slug <- ["open", "on_request", "local:members"], do: event_before!(slug)
    user = user!()

    for event <- events, do: refute(invite?(user, event), "before")

    migrate!()
    migrate!()

    for event <- events, do: assert(invite?(user, event))
  end

  test "an ended event and an invite-only one are left as they are" do
    ended = event_before!("open", -3, -2)
    invite_only = event_before!("invite_only")
    user = user!()

    migrate!()

    refute invite?(user, ended)
    refute invite?(user, invite_only)
  end
end
