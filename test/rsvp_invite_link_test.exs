if Bonfire.Common.Extend.extension_enabled?(:bonfire_invite_links) do
  defmodule Bonfire.Gatherings.RSVPInviteLinkTest do
    @moduledoc "Using an invite link to an event: it invites the person, as `RSVPs.invite/4` does by name, and leaves the answer to them."
    use Bonfire.Gatherings.DataCase, async: true

    import Bonfire.Me.Fake
    alias Bonfire.Gatherings.Events
    alias Bonfire.Gatherings.RSVPs
    alias Bonfire.Invite.Links

    setup do
      {:ok, organiser: fake_user!(), person: fake_user!()}
    end

    defp event!(user, opts \\ []) do
      {:ok, event} =
        Events.create(
          [
            current_user: user,
            boundary: "mentions",
            membership: "invite_only",
            event_attrs: %{
              post_content: %{name: "A gathering"},
              time_span: %{
                has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second),
                has_end: DateTime.add(DateTime.utc_now(), 7200, :second)
              }
            }
          ]
          |> Keyword.merge(opts)
        )

      event
    end

    defp link!(maker, event) do
      assert {:ok, link} =
               Links.create(maker, %{"max_uses" => 5, "max_days_valid" => 2}, object: event)

      link
    end

    defp uses_left(link) do
      assert {:ok, fresh} = Links.get(link.id)
      fresh.max_uses
    end

    defp can?(person, verb, event), do: Bonfire.Boundaries.can?(person, verb, event) == true

    test "lets the person see the event and answer it, without answering for them", %{
      organiser: organiser,
      person: person
    } do
      event = event!(organiser)
      link = link!(organiser, event)
      refute can?(person, :read, event), "control: only invited people see it"

      assert {:ok, _} = Links.use_link(person, link.id)

      assert can?(person, :see, event)
      assert can?(person, :read, event)
      assert RSVPs.my_answer(person, event) == nil
      assert uses_left(link) == 4

      assert {:ok, _} = RSVPs.answer(person, event, :going)
      assert RSVPs.my_answer(person, event) == :going
    end

    test "using it again takes no use, and keeps the answer they gave", %{
      organiser: organiser,
      person: person
    } do
      event = event!(organiser)
      link = link!(organiser, event)

      assert {:ok, _} = Links.use_link(person, link.id)
      assert {:ok, _} = Links.use_link(person, link.id)
      assert uses_left(link) == 4

      assert {:ok, _} = RSVPs.answer(person, event, :interested)
      assert {:ok, _} = Links.use_link(person, link.id)
      assert uses_left(link) == 4
      assert RSVPs.my_answer(person, event) == :interested
    end

    for {level, may_invite?} <- [{"one_level", true}, {"organisers", false}] do
      test "with an organiser's link, someone #{if may_invite?, do: "can", else: "can't"} invite others when the event's level is #{level}",
           %{organiser: organiser, person: person} do
        event = event!(organiser, who_can_invite: unquote(level))

        assert {:ok, _} = Links.use_link(person, link!(organiser, event).id)

        assert can?(person, :join, event), "control: the link let them in"
        assert can?(person, :invite, event) == unquote(may_invite?)
      end
    end

    test "someone who may not invite to the event can't make a link to it", %{
      organiser: organiser,
      person: person
    } do
      event = event!(organiser, who_can_invite: "organisers")
      assert {:ok, _} = RSVPs.invite(organiser, person, event)
      assert can?(person, :read, event), "control: they were invited"

      assert {:error, :not_permitted} =
               Links.create(person, %{"max_uses" => 5, "max_days_valid" => 2}, object: event)
    end

    test "is refused once the event has ended, and takes no use", %{
      organiser: organiser,
      person: person
    } do
      event =
        event!(organiser,
          event_attrs: %{
            post_content: %{name: "A past gathering"},
            time_span: %{
              has_beginning: DateTime.add(DateTime.utc_now(), -7200, :second),
              has_end: DateTime.add(DateTime.utc_now(), -3600, :second)
            }
          }
        )

      link = link!(organiser, event)

      assert {:error, :event_ended} = Links.use_link(person, link.id)
      refute can?(person, :read, event)
      assert uses_left(link) == 5
    end
  end
end
