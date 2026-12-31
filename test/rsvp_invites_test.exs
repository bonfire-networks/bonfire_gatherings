defmodule Bonfire.Gatherings.RSVPInvitesTest do
  @moduledoc "Inviting someone to an event: an invitation on an invite-only event from someone who may invite lets the invitee see and join it (and invite on, as the event's \"who can invite\" says); on any other event it is a nudge that grants nothing. It is recorded as `Invited`, which the invitee's answer replaces, and which no count includes."
  use Bonfire.Gatherings.DataCase, async: true

  import Bonfire.Me.Fake
  import Ecto.Query
  alias Bonfire.Boundaries.Acls
  alias Bonfire.Boundaries.Grants
  alias Bonfire.Common.Repo
  alias Bonfire.Common.Settings
  alias Bonfire.Gatherings.Events
  alias Bonfire.Gatherings.RSVP.Going
  alias Bonfire.Gatherings.RSVPs
  alias Bonfire.Gatherings.WhoCanInvite
  alias Bonfire.Invite.Links.Invited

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

  defp open_event!(user), do: event!(user, boundary: "public", membership: "open")

  defp grant!(event, person, verbs) do
    {:ok, acl} = Acls.get_object_custom_acl(event)
    Grants.grant(person.id, acl.id, verbs, true, skip_boundary_check: true)
  end

  defp can?(person, verb, event), do: Bonfire.Boundaries.can?(person, verb, event) == true

  defp invited_edges(person, event) do
    from(e in Bonfire.Data.Edges.Edge,
      where:
        e.subject_id == ^person.id and e.object_id == ^event.id and
          e.table_id == ^Invited.__pointers__(:table_id)
    )
    |> Repo.all()
  end

  defp notifications(user) do
    case Bonfire.Social.FeedLoader.feed(:notifications, current_user: user, limit: 20) do
      %{edges: edges} -> edges
      _ -> []
    end
  end

  setup do
    organiser = fake_user!(fake_account!())
    invitee = fake_user!(fake_account!())
    {:ok, organiser: organiser, invitee: invitee}
  end

  describe "the Invited record" do
    test "is the invitee's edge to the event, with the inviter as the activity's subject", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser)

      assert {:ok, %Invited{id: id}} = RSVPs.invite(organiser, invitee, event)

      assert [edge] = invited_edges(invitee, event)
      assert edge.id == id

      activity = Repo.one!(from(a in Bonfire.Data.Social.Activity, where: a.id == ^id))
      assert activity.subject_id == organiser.id
      assert activity.object_id == event.id
      assert activity.verb_id == Bonfire.Boundaries.Verbs.get_id!(:join)
    end

    test "tells the invitee, and not the inviter", %{organiser: organiser, invitee: invitee} do
      event = event!(organiser)

      assert {:ok, %Invited{id: id}} = RSVPs.invite(organiser, invitee, event)

      assert Enum.any?(notifications(invitee), &(&1.activity.id == id))
      refute Enum.any?(notifications(organiser), &(&1.activity.id == id))
    end

    test "is not an answer, and is not counted", %{organiser: organiser, invitee: invitee} do
      event = event!(organiser)
      assert {:ok, %Invited{}} = RSVPs.invite(organiser, invitee, event)

      assert nil == RSVPs.my_answer(invitee, event)
      assert %{} == RSVPs.my_answers(invitee, [event])
      assert %{going: 0, interested: 0} = RSVPs.counts(event)
      assert {:ok, []} = RSVPs.list_for_organiser(organiser, event)
    end

    test "the invitee's answer replaces it, with its activity", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser)
      assert {:ok, %Invited{id: id}} = RSVPs.invite(organiser, invitee, event)

      assert {:ok, %Going{}} = RSVPs.answer(invitee, event, :going)

      assert [] == invited_edges(invitee, event)
      assert :going = RSVPs.my_answer(invitee, event)
      refute Repo.one(from(a in Bonfire.Data.Social.Activity, where: a.id == ^id))
    end

    test "an answer given by someone who invited others leaves the invitations they sent", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser)
      assert {:ok, %Invited{id: id}} = RSVPs.invite(organiser, invitee, event)

      assert {:ok, %Going{}} = RSVPs.answer(organiser, event, :going)

      assert Repo.one(from(a in Bonfire.Data.Social.Activity, where: a.id == ^id))
      assert [_] = invited_edges(invitee, event)
    end

    test "someone who answered already keeps their answer, and is not told", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = open_event!(organiser)
      assert {:ok, %Going{}} = RSVPs.answer(invitee, event, :going)
      before = length(notifications(invitee))

      assert {:ok, %Going{}} = RSVPs.invite(organiser, invitee, event)

      assert :going = RSVPs.my_answer(invitee, event)
      assert [] == invited_edges(invitee, event)
      assert length(notifications(invitee)) == before
    end

    test "again is the same one invitation", %{organiser: organiser, invitee: invitee} do
      event = event!(organiser)
      assert {:ok, %Invited{id: id}} = RSVPs.invite(organiser, invitee, event)
      assert {:ok, %Invited{id: ^id}} = RSVPs.invite(organiser, invitee, event)

      assert [_] = invited_edges(invitee, event)
    end

    test "is counted only if it is new, and not for someone who has answered", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = open_event!(organiser)
      [other, going] = for _ <- 1..2, do: fake_user!(fake_account!())
      assert {:ok, %Going{}} = RSVPs.answer(going, event, :going)

      invite = fn people ->
        Bonfire.Invite.Links.Invitations.invite_all(organiser, event, %{
          "people" => Enum.map(people, & &1.id)
        })
      end

      assert {1, []} = invite.([invitee])
      assert {1, []} = invite.([invitee, other, going])
      assert {0, []} = invite.([invitee, other, going])
    end

    test "to oneself is refused", %{organiser: organiser} do
      event = event!(organiser)
      assert {:error, _} = RSVPs.invite(organiser, organiser, event)
    end

    test "to an ended event is refused, and records and tells nothing", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser)

      from(t in Bonfire.Data.Time.TimeSpan, where: t.id == ^event.id)
      |> Repo.update_all(
        set: [
          has_beginning: DateTime.add(DateTime.utc_now(), -7200, :second),
          has_end: DateTime.add(DateTime.utc_now(), -3600, :second)
        ]
      )

      # loaded again, as the struct in hand holds the times it was made with
      event = Repo.get!(Bonfire.Gatherings.Event, event.id)
      before = length(notifications(invitee))

      assert {:error, :event_ended} = RSVPs.invite(organiser, invitee, event)
      assert [] == invited_edges(invitee, event)
      assert length(notifications(invitee)) == before

      # control: one still ahead is invited to
      future = event!(organiser)
      assert {:ok, %Invited{}} = RSVPs.invite(organiser, invitee, future)
    end
  end

  describe "on an invite-only event" do
    test "control: the invitee can neither see nor join it before", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser)
      refute can?(invitee, :read, event)
      refute can?(invitee, :join, event)
    end

    # {who invites, may they, and does an invitee they invite get `:invite` too}, per level
    for {level, expected} <- [
          {"organisers", [organiser: false, holder: false, moderator: false]},
          {"one_level", [organiser: true, holder: false, moderator: true]},
          {"chain", [organiser: true, holder: true, moderator: true]}
        ],
        {role, invite_on?} <- expected do
      test "#{level}: an invitation from the #{role} lets the invitee read and join, and gives :invite: #{invite_on?}",
           %{organiser: organiser, invitee: invitee} do
        event = event!(organiser, who_can_invite: unquote(level))

        inviter =
          case unquote(role) do
            :organiser ->
              organiser

            :holder ->
              person = fake_user!(fake_account!())
              grant!(event, person, [:read, :join, :invite])
              person

            :moderator ->
              person = fake_user!(fake_account!())
              grant!(event, person, [:read, :join, :invite, :mediate])
              person
          end

        refute can?(invitee, :read, event)

        assert {:ok, %Invited{}} = RSVPs.invite(inviter, invitee, event)

        assert can?(invitee, :read, event)
        assert can?(invitee, :join, event)
        assert can?(invitee, :invite, event) == unquote(invite_on?)
        assert {:ok, %Going{}} = RSVPs.answer(invitee, event, :going)
      end
    end

    for level <- ["organisers", "one_level", "chain"], role <- [:invitee, :outsider] do
      test "#{level}: an invitation from an #{role} without :invite is refused, and grants nothing",
           %{organiser: organiser, invitee: invitee} do
        event = event!(organiser, who_can_invite: unquote(level))
        inviter = fake_user!(fake_account!())
        if unquote(role) == :invitee, do: grant!(event, inviter, [:read, :join])

        assert {:error, _} = RSVPs.invite(inviter, invitee, event)

        refute can?(invitee, :read, event)
        assert [] == invited_edges(invitee, event)
        assert [] == Enum.filter(notifications(invitee), &(&1.activity.object_id == event.id))
      end
    end

    test "an invitation arriving from elsewhere is held to the same: without :invite it is refused",
         %{organiser: organiser, invitee: invitee} do
      event = event!(organiser)
      inviter = fake_user!(fake_account!())
      grant!(event, inviter, [:read, :join])

      assert {:error, :may_not_invite} = RSVPs.record_invitation(inviter, invitee, event)
      assert {:error, _} = RSVPs.invite(inviter, invitee, event, skip_federation: true)

      refute can?(invitee, :read, event)
      assert [] == invited_edges(invitee, event)
    end

    test "the chain goes on: someone invited under `chain` can invite, and their invitee can too",
         %{organiser: organiser, invitee: invitee} do
      event = event!(organiser, who_can_invite: "chain")
      second = fake_user!(fake_account!())

      assert {:ok, %Invited{}} = RSVPs.invite(organiser, invitee, event)
      assert {:ok, %Invited{}} = RSVPs.invite(invitee, second, event)

      assert can?(second, :read, event)
      assert can?(second, :invite, event)
    end

    test "one level: someone invited by the organiser cannot invite, so the chain stops",
         %{organiser: organiser, invitee: invitee} do
      event = event!(organiser, who_can_invite: "one_level")
      assert {:ok, %Invited{}} = RSVPs.invite(organiser, invitee, event)

      # the organiser's invitee holds `:invite` at one level, and their own invitee does not
      second = fake_user!(fake_account!())
      assert {:ok, %Invited{}} = RSVPs.invite(invitee, second, event)

      third = fake_user!(fake_account!())
      refute can?(second, :invite, event)
      assert {:error, _} = RSVPs.invite(second, third, event)
    end
  end

  describe "on an event that is not invite-only" do
    test "an invitation is a nudge: recorded and told, and nothing is granted", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = open_event!(organiser)
      inviter = fake_user!(fake_account!())

      assert can?(invitee, :read, event)

      assert {:ok, %Invited{id: id}} = RSVPs.invite(inviter, invitee, event)

      assert [_] = invited_edges(invitee, event)
      assert Enum.any?(notifications(invitee), &(&1.activity.id == id))
      assert can?(invitee, :invite, event)

      refute Acls.object_custom_acl_grants?(event, [invitee.id], :invite, true)
      refute Acls.object_custom_acl_grants?(event, [invitee.id], :join, true)
    end

    test "to someone who cannot read the event is refused, naming them, and records nothing", %{
      organiser: organiser,
      invitee: invitee
    } do
      # only those it mentions can read it, and it is not invite-only, so an invitation would grant nothing
      event = event!(organiser, membership: "on_request", boundary: "mentions")
      refute can?(invitee, :read, event)

      assert {:error, message} = RSVPs.invite(organiser, invitee, event)
      assert message =~ invitee.profile.name

      assert [] == invited_edges(invitee, event)
      refute can?(invitee, :read, event)
    end

    test "is refused to someone who cannot read the event", %{organiser: organiser} do
      event = event!(organiser, membership: "on_request", boundary: "mentions")
      stranger = fake_user!(fake_account!())

      assert {:error, _} = RSVPs.invite(stranger, fake_user!(fake_account!()), event)
    end
  end

  describe "anyone who can see it" do
    test "on an open event, a viewer holds :invite, and someone who cannot see it does not", %{
      organiser: organiser,
      invitee: viewer
    } do
      assert can?(viewer, :invite, open_event!(organiser))

      shared =
        event!(organiser,
          boundary: "mentions",
          membership: "on_request",
          to_circles: [viewer.id]
        )

      assert can?(viewer, :invite, shared)
      refute can?(fake_user!(fake_account!()), :invite, shared)
    end

    for {level, invite_on?} <- [{"anyone_who_can_see", true}, {"organisers", false}] do
      test "invite-only shown to a circle, #{level}: a member nobody invited holds :invite: #{invite_on?}",
           %{organiser: organiser, invitee: member} do
        {:ok, circle} =
          Bonfire.Boundaries.Circles.create(organiser, %{named: %{name: "friends"}})

        {:ok, _} =
          Bonfire.Boundaries.Circles.add_to_circles(member, circle, current_user: organiser)

        event = event!(organiser, to_circles: [circle.id], who_can_invite: unquote(level))
        outsider = fake_user!(fake_account!())

        assert can?(member, :read, event)
        refute can?(outsider, :read, event)
        assert can?(member, :invite, event) == unquote(invite_on?)

        result = RSVPs.invite(member, outsider, event)

        if unquote(invite_on?) do
          assert {:ok, %Invited{}} = result
          assert can?(outsider, :join, event)
        else
          assert {:error, _} = result
          refute can?(outsider, :read, event)
        end
      end
    end

    test "an event that grants no one :invite takes no invitation from a viewer", %{
      organiser: organiser,
      invitee: invitee
    } do
      event = event!(organiser, boundary: "public", membership: false)
      viewer = fake_user!(fake_account!())
      assert can?(viewer, :read, event)

      assert {:error, _} = RSVPs.invite(viewer, invitee, event)
      assert [] == invited_edges(invitee, event)
    end
  end

  describe "who can invite" do
    test "is `one_level` unless set", %{organiser: organiser} do
      assert "one_level" == WhoCanInvite.default(organiser)
      assert "one_level" == WhoCanInvite.get(event!(organiser))
    end

    test "is the person's setting, for an event they make with none given", %{
      organiser: organiser
    } do
      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_who_can_invite], "chain",
          current_user: organiser,
          scope: :user
        )

      organiser = Repo.maybe_preload(organiser, :settings, force: true)
      assert "chain" == WhoCanInvite.default(organiser)
      assert "chain" == WhoCanInvite.get(event!(organiser))
    end

    test "is the setting also when the person's settings are not loaded, as for a C2S event", %{
      organiser: organiser
    } do
      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_who_can_invite], "organisers",
          current_user: organiser,
          scope: :user
        )

      bare =
        Repo.get!(Bonfire.Data.Identity.User, organiser.id)
        |> Repo.preload(character: [:peered])

      assert "organisers" == WhoCanInvite.get(event!(bare))
    end

    test "a choice made for the event wins over the setting", %{organiser: organiser} do
      {:ok, _} =
        Settings.put([:bonfire_gatherings, :default_who_can_invite], "chain",
          current_user: organiser,
          scope: :user
        )

      organiser = Repo.maybe_preload(organiser, :settings, force: true)

      assert "organisers" == WhoCanInvite.get(event!(organiser, who_can_invite: "organisers"))
    end

    test "a level that does not exist leaves no event behind", %{organiser: organiser} do
      assert {:error, _} =
               Events.create(
                 current_user: organiser,
                 boundary: "mentions",
                 membership: "invite_only",
                 who_can_invite: "everyone_and_their_dog",
                 event_attrs: %{
                   post_content: %{name: "No such level"},
                   time_span: %{has_beginning: DateTime.add(DateTime.utc_now(), 3600, :second)}
                 }
               )

      refute Repo.get_by(Bonfire.Data.Social.PostContent, name: "No such level")
    end

    test "the organiser holds :invite from the start", %{organiser: organiser} do
      event = event!(organiser)
      assert Acls.object_custom_acl_grants?(event, [organiser.id], :invite, true)
    end
  end
end
