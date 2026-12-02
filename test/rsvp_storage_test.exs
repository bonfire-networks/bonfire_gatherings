defmodule Bonfire.Gatherings.RSVPStorageTest do
  @moduledoc "How an answer to an event (going, interested, not going) is stored: one edge per person and event, whose `table_id` is the answer, counted per answer."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.RSVP.{Going, Interested, NotGoing}
  alias Bonfire.Gatherings.Events

  defp event!(user) do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: "public",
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

  defp answer(schema, user, event) do
    id = Needle.UID.generate(schema)

    struct(schema, id: id)
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_assoc(
      :edge,
      Bonfire.Data.Edges.Edge.changeset(%Bonfire.Data.Edges.Edge{id: id}, %{
        subject_id: user.id,
        object_id: event.id,
        table_id: schema.__pointers__(:table_id)
      })
    )
    |> Repo.insert()
  end

  defp counts(event) do
    event = Repo.preload(event, [:going_count, :interested_count], force: true)

    {Map.get(event.going_count || %{}, :object_count, 0),
     Map.get(event.interested_count || %{}, :object_count, 0)}
  end

  test "a person's second answer to the same event is refused by the database, whichever it is" do
    me = fake_user!(fake_account!())
    event = event!(me)

    assert {:ok, _} = answer(Going, me, event)

    assert_raise Ecto.ConstraintError, ~r/unique/i, fn -> answer(Interested, me, event) end
  end

  test "an invitation is the fourth type the database keeps to one per person and event, and counts in neither" do
    me = fake_user!(fake_account!())
    event = event!(me)

    assert {:ok, _} = answer(Bonfire.Gatherings.RSVP.Invited, me, event)
    assert {0, 0} = counts(event)
    assert_raise Ecto.ConstraintError, ~r/unique/i, fn -> answer(Going, me, event) end

    other = fake_user!(fake_account!())
    assert {:ok, _} = answer(Going, other, event)

    assert_raise Ecto.ConstraintError, ~r/unique/i, fn ->
      answer(Bonfire.Gatherings.RSVP.Invited, other, event)
    end
  end

  test "going by one person and interested by another count 1 and 1" do
    me = fake_user!(fake_account!())
    other = fake_user!(fake_account!())
    event = event!(me)

    assert {0, 0} = counts(event)
    assert {:ok, _} = answer(Going, me, event)
    assert {:ok, _} = answer(Interested, other, event)

    assert {1, 1} = counts(event)
  end

  test "not going counts in neither" do
    me = fake_user!(fake_account!())
    other = fake_user!(fake_account!())
    event = event!(me)

    assert {:ok, _} = answer(NotGoing, other, event)

    assert {0, 0} = counts(event)
  end
end
