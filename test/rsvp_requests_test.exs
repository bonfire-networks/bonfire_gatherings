defmodule Bonfire.Gatherings.RSVPRequestsTest do
  @moduledoc "An event that people ask to attend: going sends a request to the organiser, who accepts it (which records the person as going) or declines it; a person's interest needs no approval."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  alias Bonfire.Common.Repo
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Social.Requests

  defp event!(user, membership \\ "on_request", boundary \\ "public") do
    {:ok, event} =
      Events.create(
        current_user: user,
        boundary: boundary,
        membership: membership,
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

  defp join_verb, do: Bonfire.Boundaries.Verbs.get_id!(:join)
  defp pending?(person, event), do: Requests.requested?(person, join_verb(), event)

  defp request!(person, event) do
    assert {:ok, request} = Requests.get(person, join_verb(), event, skip_boundary_check: true)
    request
  end

  defp notifications(user) do
    case Bonfire.Social.FeedLoader.feed(:notifications, current_user: user, limit: 20) do
      %{edges: edges} -> edges
      _ -> []
    end
  end

  setup do
    organiser = fake_user!(fake_account!())
    me = fake_user!(fake_account!())
    {:ok, organiser: organiser, me: me, event: event!(organiser)}
  end

  describe "going, on an event to ask to attend" do
    test "sends a request, and records no answer", %{organiser: organiser, me: me, event: event} do
      refute Bonfire.Boundaries.can?(me, :join, event)

      assert {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert pending?(me, event)
      assert nil == RSVPs.my_answer(me, event)
      assert %{going: 0, interested: 0} = RSVPs.counts(event)
      assert RSVPs.requested?(me, event)

      request = request!(me, event)
      assert Enum.any?(notifications(organiser), &(&1.activity.id == request.id))
    end

    test "again is the same one request", %{me: me, event: event} do
      assert {:ok, :requested} = RSVPs.answer(me, event, :going)
      first = request!(me, event)
      assert {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert request!(me, event).id == first.id
    end

    test "interested and not going are recorded at once, with no request", %{
      me: me,
      event: event
    } do
      assert {:ok, _} = RSVPs.answer(me, event, :interested)
      assert :interested = RSVPs.my_answer(me, event)
      assert %{going: 0, interested: 1} = RSVPs.counts(event)

      assert {:ok, _} = RSVPs.answer(me, event, :not_going)
      assert :not_going = RSVPs.my_answer(me, event)

      refute pending?(me, event)
    end

    for answer <- [:interested, :not_going] do
      test "a pending request goes when the person answers #{answer} instead", %{
        organiser: organiser,
        me: me,
        event: event
      } do
        assert {:ok, :requested} = RSVPs.answer(me, event, :going)
        assert pending?(me, event)

        assert {:ok, _} = RSVPs.answer(me, event, unquote(answer))

        assert unquote(answer) == RSVPs.my_answer(me, event)
        refute pending?(me, event)
        assert {:ok, []} = RSVPs.list_requests_for_organiser(organiser, event)

        # control: going still makes a request
        assert {:ok, :requested} = RSVPs.answer(me, event, :going)
        assert pending?(me, event)
      end
    end
  end

  describe "the organiser accepting a request" do
    test "records the person as going, counts them, and leaves no request", %{
      organiser: organiser,
      me: me,
      event: event
    } do
      {:ok, :requested} = RSVPs.answer(me, event, :going)
      request = request!(me, event)

      assert {:ok, _} = Requests.accept(request.id, current_user: organiser)

      assert :going = RSVPs.my_answer(me, event)
      assert %{going: 1, interested: 0} = RSVPs.counts(event)
      refute pending?(me, event)
      refute RSVPs.requested?(me, event)

      assert {:error, _} = Requests.accept(request.id, current_user: organiser),
             "a request is accepted once"
    end

    test "is refused to anyone else, and the request stays pending", %{
      me: me,
      event: event
    } do
      stranger = fake_user!(fake_account!())
      {:ok, :requested} = RSVPs.answer(me, event, :going)
      request = request!(me, event)

      assert {:error, _} = Requests.accept(request.id, current_user: stranger)
      assert {:error, _} = Requests.accept(request.id, current_user: me)

      assert pending?(me, event)
      assert nil == RSVPs.my_answer(me, event)
    end

    test "replaces an interest they had given", %{organiser: organiser, me: me, event: event} do
      {:ok, _} = RSVPs.answer(me, event, :interested)
      {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert {:ok, _} = Requests.accept(request!(me, event).id, current_user: organiser)

      assert :going = RSVPs.my_answer(me, event)
      assert %{going: 1, interested: 0} = RSVPs.counts(event)
    end
  end

  describe "the organiser declining a request" do
    test "leaves the person out, and the request no longer pending, until they ask again", %{
      organiser: organiser,
      me: me,
      event: event
    } do
      {:ok, :requested} = RSVPs.answer(me, event, :going)
      request = request!(me, event)

      assert {:ok, _} = Requests.ignore(request.id, current_user: organiser)

      refute pending?(me, event)
      assert nil == RSVPs.my_answer(me, event)
      assert %{going: 0} = RSVPs.counts(event)

      assert {:ok, :requested} = RSVPs.answer(me, event, :going)
      assert pending?(me, event)
      assert request!(me, event).id != request.id
    end

    test "is refused to anyone else", %{me: me, event: event} do
      stranger = fake_user!(fake_account!())
      {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert {:error, _} = Requests.ignore(request!(me, event).id, current_user: stranger)
      assert pending?(me, event)
    end
  end

  describe "telling a local person their request to attend was decided" do
    defp about_event(user, event),
      do: Enum.filter(notifications(user), &(&1.activity.object_id == event.id))

    test "accepting tells them they are going, linking the event, and the organiser gets nothing more",
         %{organiser: organiser, me: me, event: event} do
      {:ok, :requested} = RSVPs.answer(me, event, :going)
      assert [] == about_event(me, event)
      organiser_before = length(about_event(organiser, event))

      assert {:ok, _} = RSVPs.accept_request(organiser, request!(me, event).id)

      assert [told] = about_event(me, event)
      assert told.activity.object_id == event.id
      assert told.activity.subject_id == me.id
      assert :going = RSVPs.my_answer(me, event)

      organiser_after = about_event(organiser, event)

      assert {organiser_before, length(organiser_after),
              Enum.count(organiser_after, &(&1.activity.id == told.activity.id))} == {1, 1, 1}
    end

    test "control: declining tells them nothing", %{organiser: organiser, me: me, event: event} do
      {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert {:ok, _} = RSVPs.decline_request(organiser, request!(me, event).id)

      assert [] == about_event(me, event)
    end
  end

  describe "answer_for/5, an answer recorded on someone's behalf" do
    test "is recorded as the person's own by the organiser, and refused to anyone else", %{
      organiser: organiser,
      me: me,
      event: event
    } do
      stranger = fake_user!(fake_account!())

      assert {:error, _} = RSVPs.answer_for(stranger, me, event, :going)
      assert nil == RSVPs.my_answer(me, event)

      assert {:ok, _} = RSVPs.answer_for(organiser, me, event, :going)
      assert :going = RSVPs.my_answer(me, event)
      assert %{going: 1} = RSVPs.counts(event)
    end

    test "takes the pending request away, as it answers it", %{
      organiser: organiser,
      me: me,
      event: event
    } do
      {:ok, :requested} = RSVPs.answer(me, event, :going)

      assert {:ok, _} = RSVPs.answer_for(organiser, me, event, :going)

      refute pending?(me, event)
    end
  end

  describe "list_requests_for_organiser/2" do
    test "lists the pending requests with the person, for the organiser only", %{
      organiser: organiser,
      me: me,
      event: event
    } do
      other = fake_user!(fake_account!())
      {:ok, :requested} = RSVPs.answer(me, event, :going)
      {:ok, :requested} = RSVPs.answer(other, event, :going)
      {:ok, _} = Requests.ignore(request!(other, event).id, current_user: organiser)

      assert {:ok, [%{request: request, person: person}]} =
               RSVPs.list_requests_for_organiser(organiser, event)

      assert request.id == request!(me, event).id
      assert person.id == me.id

      assert {:error, _} = RSVPs.list_requests_for_organiser(me, event)
    end
  end

  test "a public event nobody may join or ask to join is refused, and so is an interest in it",
       %{organiser: organiser, me: me} do
    event = event!(organiser, "invite_only", "public")

    # the public boundary's own request grant is what asking to attend is, so it goes with a membership that grants nothing
    :ok =
      Bonfire.Boundaries.Dimensions.apply_membership(event, "invite_only",
        skip_boundary_check: true
      )

    refute Bonfire.Boundaries.can?(me, :request, event)
    assert {:error, _} = RSVPs.answer(me, event, :going)
    assert {:error, _} = RSVPs.answer(me, event, :interested)
    assert [] = Repo.all(Bonfire.Data.Social.Request)
  end
end
