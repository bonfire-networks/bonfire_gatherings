defmodule Bonfire.Gatherings.RSVPsTest do
  @moduledoc "Answering an event (going, interested, not going): one answer per person, replaced by the next, counted per answer, told to the organiser, and listed for the organiser only."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.RSVP.{Going, Interested, NotGoing}
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Gatherings.Events

  # `membership` is who may attend (a membership slug); nil leaves the event as events were made before attendance had its own option
  defp event!(user, boundary \\ "public", membership \\ "open") do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        membership: membership || false,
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

  defp answer_edges(user, event) do
    import Ecto.Query
    table_ids = Enum.map([Going, Interested, NotGoing], & &1.__pointers__(:table_id))

    from(e in Bonfire.Data.Edges.Edge,
      where: e.subject_id == ^user.id and e.object_id == ^event.id and e.table_id in ^table_ids
    )
    |> Repo.all()
  end

  defp notifications(user) do
    # past the test page size of 2
    case Bonfire.Social.FeedLoader.feed(:notifications, current_user: user, limit: 20) do
      %{edges: edges} -> edges
      _ -> []
    end
  end

  describe "answer/4" do
    test "going, then interested, leaves one edge, the interested one, counted 0 going and 1 interested" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, %Going{}} = RSVPs.answer(me, event, :going)
      assert [going_edge] = answer_edges(me, event)
      assert going_edge.table_id == Going.__pointers__(:table_id)
      assert %{going: 1, interested: 0} = RSVPs.counts(event)

      assert {:ok, %Interested{}} = RSVPs.answer(me, event, :interested)
      assert [interested_edge] = answer_edges(me, event)
      assert interested_edge.table_id == Interested.__pointers__(:table_id)
      assert %{going: 0, interested: 1} = RSVPs.counts(event)
      assert :interested = RSVPs.my_answer(me, event)
    end

    test "not going counts in neither, and is my answer" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert nil == RSVPs.my_answer(me, event)
      assert {:ok, %NotGoing{}} = RSVPs.answer(me, event, :not_going)

      assert :not_going = RSVPs.my_answer(me, event)
      assert %{going: 0, interested: 0} = RSVPs.counts(event)
    end

    test "counts of many events come from one call, each with its own numbers" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      other = fake_user!(fake_account!())
      one = event!(organiser)
      two = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, one, :going)
      assert {:ok, _} = RSVPs.answer(other, one, :interested)

      assert %{} = counts = RSVPs.counts([one, two])
      assert counts[one.id] == %{going: 1, interested: 1}
      assert counts[two.id] == %{going: 0, interested: 0}
    end

    test "the same answer twice is not an error, returns the same shape, and leaves one edge and one count" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, %Going{edge: %{}} = first} = RSVPs.answer(me, event, :going)
      assert {:ok, %Going{edge: %{}} = second} = RSVPs.answer(me, event, :going)

      assert first.id == second.id
      assert first.edge.table_id == second.edge.table_id
      assert [_] = answer_edges(me, event)
      assert %{going: 1, interested: 0} = RSVPs.counts(event)
      assert [_] = notifications(organiser)
    end

    test "an answer given between the look for an earlier one and the insert is replaced, not raised" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      # the other request's answer, which the stale `nil` for the earlier answer below did not see
      assert {:ok, _} = RSVPs.answer(me, event, :going)

      assert {:ok, %Interested{edge: %{}}} = RSVPs.replace_answer(me, event, :interested, nil, [])
      assert [%{table_id: table_id}] = answer_edges(me, event)
      assert table_id == Interested.__pointers__(:table_id)
      assert %{going: 0, interested: 1} = RSVPs.counts(event)

      assert {:ok, %Interested{edge: %{}}} = RSVPs.replace_answer(me, event, :interested, nil, [])
      assert [_] = answer_edges(me, event)
    end

    test "the organiser has one notification per answer, and none for their own" do
      organiser = fake_user!(fake_account!())
      event = event!(organiser)

      for answer <- [:going, :interested, :not_going] do
        assert {:ok, _} = RSVPs.answer(fake_user!(fake_account!()), event, answer)
      end

      assert length(notifications(organiser)) == 3

      assert {:ok, _} = RSVPs.answer(organiser, event, :going)
      assert length(notifications(organiser)) == 3
    end

    test "changing an answer leaves the organiser one notification, of the new answer" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, event, :going)
      assert {:ok, _} = RSVPs.answer(me, event, :interested)

      assert [_] = notifications(organiser)
    end

    test "an answer is seen only by the person who gave it, not by another user" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      other = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, event, :going)

      assert [] = notifications(other)
      assert {:error, _} = RSVPs.list_for_organiser(other, event)
    end

    test "a remote event that cannot be joined (its host takes no answers over ActivityPub) is refused, and nothing is stored" do
      Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
      remote = Bonfire.Social.Fake.fake_remote_user!()
      me = fake_user!(fake_account!())
      event = event!(remote, "public", "invite_only")

      refute Bonfire.Boundaries.can?(me, :join, event)

      refute Bonfire.Social.is_local?(
               Repo.preload(event, created: [creator: [character: :peered]])
             )

      assert {:error, _} = RSVPs.answer(me, event, :going)
      assert [] = answer_edges(me, event)
    end

    test "a remote event that can be joined is answered, and the answer kept" do
      Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
      remote = Bonfire.Social.Fake.fake_remote_user!()
      me = fake_user!(fake_account!())
      event = event!(remote, "public", nil)

      Bonfire.Boundaries.Controlleds.add_acls(event, :everyone_may_join,
        skip_boundary_check: true
      )

      assert Bonfire.Boundaries.can?(me, :join, event)
      assert {:ok, _} = RSVPs.answer(me, event, :going)
      assert [_] = answer_edges(me, event)
      assert :going = RSVPs.my_answer(me, event)
    end

    test "someone who cannot see the event is refused, while someone who can is not" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      public = event!(organiser)
      hidden = event!(organiser, "mentions")

      assert {:ok, _} = RSVPs.answer(me, public, :going)

      assert {:error, _} = RSVPs.answer(me, hidden, :going)
      assert [] = answer_edges(me, hidden)
    end
  end

  describe "which events take answers (the :join verb, for local events too)" do
    test "an event with no attendance setting, as made before it had its own option, is refused, and answered once the data migration gave it `open`" do
      alias Bonfire.Gatherings.EventMembershipDataMigration, as: Migration
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser, "public", nil)

      refute Bonfire.Boundaries.can?(me, :join, event)

      # a public event carries the grant to ask, which is all that asking to attend is: going is a request until the migration
      assert {:ok, :requested} = RSVPs.answer(me, event, :going)
      assert [] = answer_edges(me, event)

      Migration.migrate(Repo.all(Migration.base_query()))

      assert Bonfire.Boundaries.can?(me, :join, event)
      assert {:ok, _} = RSVPs.answer(me, event, :going)
      assert :going = RSVPs.my_answer(me, event)
    end

    test "an event for local people only takes the answers of local people: a person of another instance is refused" do
      Tesla.Mock.mock(fn env -> ActivityPub.Test.HttpRequestMock.request(env) end)
      organiser = fake_user!(fake_account!())
      local = fake_user!(fake_account!())
      remote = Bonfire.Social.Fake.fake_remote_user!()
      event = event!(organiser, "local", "local:members")

      assert Bonfire.Boundaries.can?(local, :join, event)
      refute Bonfire.Boundaries.can?(remote, :join, event)

      assert {:ok, _} = RSVPs.answer(local, event, :going)
      assert {:error, _} = RSVPs.answer(remote, event, :going)
      assert [] = answer_edges(remote, event)
    end
  end

  describe "remove/2" do
    test "leaves no answer (not 'not going'), no count, and no notification, and only for that person" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      other = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, event, :going)
      assert {:ok, _} = RSVPs.answer(other, event, :interested)
      assert length(notifications(organiser)) == 2

      assert {:ok, :going} = RSVPs.remove(me, event)

      assert nil == RSVPs.my_answer(me, event)
      assert [] = answer_edges(me, event)
      assert %{going: 0, interested: 1} = RSVPs.counts(event)
      assert length(notifications(organiser)) == 1
      assert :interested = RSVPs.my_answer(other, event)
    end

    test "with no answer to remove changes nothing" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, nil} = RSVPs.remove(me, event)
      assert %{going: 0, interested: 0} = RSVPs.counts(event)
    end
  end

  describe "my_answers/2" do
    test "gives the person's answer to each of many events in one call, leaving out the ones they have not answered" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      other = fake_user!(fake_account!())
      going = event!(organiser)
      interested = event!(organiser)
      unanswered = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, going, :going)
      assert {:ok, _} = RSVPs.answer(me, interested, :interested)
      assert {:ok, _} = RSVPs.answer(other, unanswered, :going)

      assert RSVPs.my_answers(me, [going, interested, unanswered]) == %{
               going.id => :going,
               interested.id => :interested
             }

      assert RSVPs.my_answers(me, [going.id, unanswered.id]) == %{going.id => :going}
      assert RSVPs.my_answers(me, []) == %{}
      assert RSVPs.my_answers(nil, [going]) == %{}
    end
  end

  describe "list_for_organiser/2" do
    test "a person who is not the organiser gets an error" do
      organiser = fake_user!(fake_account!())
      me = fake_user!(fake_account!())
      event = event!(organiser)

      assert {:ok, _} = RSVPs.answer(me, event, :going)

      assert {:error, _} = RSVPs.list_for_organiser(me, event)
    end

    test "the organiser gets every answer, with the person's name" do
      organiser = fake_user!(fake_account!())
      event = event!(organiser)

      people =
        for answer <- [:going, :interested, :not_going], into: %{} do
          person = fake_user!(fake_account!())
          assert {:ok, _} = RSVPs.answer(person, event, answer)
          {answer, person}
        end

      assert {:ok, list} = RSVPs.list_for_organiser(organiser, event)

      assert length(list) == 3

      for {answer, person} <- people do
        assert %{person: listed} = Enum.find(list, &(&1.answer == answer))
        assert listed.profile.name == person.profile.name
      end
    end
  end

  describe "an event that has ended" do
    setup do
      organiser = fake_user!(fake_account!())

      {:ok, organiser: organiser, me: fake_user!(fake_account!()), event: event!(organiser)}
    end

    defp seconds_from_now(seconds), do: DateTime.add(DateTime.utc_now(), seconds, :second)

    # moves the event in time, as waiting would: an event is answered before it ends and read again after
    defp moved(event, has_beginning, has_end) do
      import Ecto.Query

      from(t in Bonfire.Data.Time.TimeSpan, where: t.id == ^event.id)
      |> Repo.update_all(set: [has_beginning: has_beginning, has_end: has_end])

      Repo.get!(Bonfire.Gatherings.Event, event.id)
    end

    defp ended(event), do: moved(event, seconds_from_now(-7200), seconds_from_now(-3600))

    defp today, do: DateTime.new!(Date.utc_today(), ~T[00:00:00.000000])

    test "takes no answer, and records nothing", %{me: me, event: event} do
      event = ended(event)

      for answer <- [:going, :interested, :not_going] do
        assert {:error, :event_ended} = RSVPs.answer(me, event, answer)
      end

      assert [] = answer_edges(me, event)
    end

    test "keeps the answer given before it ended, which can no longer be changed or withdrawn", %{
      me: me,
      event: event
    } do
      assert {:ok, _} = RSVPs.answer(me, event, :going)
      event = ended(event)

      assert {:error, :event_ended} = RSVPs.answer(me, event, :not_going)
      assert {:error, :event_ended} = RSVPs.remove(me, event)
      assert {:error, :event_ended} = RSVPs.withdraw_request(me, event)
      assert :going = RSVPs.my_answer(me, event)
    end

    test "is read from the database, whatever the event passed in was loaded with", %{
      me: me,
      event: event
    } do
      assert {:ok, _} = RSVPs.answer(me, event, :going)
      stale = Repo.preload(event, :time_span)
      ended(event)

      refute Events.ended?(stale), "control: the struct still says it is ahead"
      assert {:error, :event_ended} = RSVPs.answer(me, stale, :not_going)
      assert {:error, :event_ended} = RSVPs.remove(me, stale)
      assert {:error, :event_ended} = RSVPs.withdraw_request(me, stale)
      assert :going = RSVPs.my_answer(me, event)
    end

    test "takes an answer while its end is still ahead", %{me: me, event: event} do
      event = moved(event, seconds_from_now(-7200), seconds_from_now(3600))

      assert {:ok, _} = RSVPs.answer(me, event, :going)
    end

    test "with no end, has ended once the day it started on is over", %{me: me, event: event} do
      event = moved(event, DateTime.add(today(), -1, :second), nil)

      assert {:error, :event_ended} = RSVPs.answer(me, event, :going)
    end

    test "with no end, takes an answer on the day it started", %{me: me, event: event} do
      event = moved(event, today(), nil)

      assert {:ok, _} = RSVPs.answer(me, event, :going)
    end

    test "with no end, the day is the one in the event's time zone" do
      # 12:00 UTC on 1 June is 2 June in Kiritimati (UTC+14), which ends there at 10:00 UTC on 2 June
      event = %{
        time_span: %{
          has_beginning: ~U[2030-06-01 12:00:00Z],
          has_end: nil,
          timezone: "Pacific/Kiritimati"
        }
      }

      refute Events.ended?(event, ~U[2030-06-02 09:00:00Z])
      assert Events.ended?(event, ~U[2030-06-02 11:00:00Z])
    end
  end
end
