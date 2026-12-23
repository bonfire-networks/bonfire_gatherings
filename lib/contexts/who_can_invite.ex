defmodule Bonfire.Gatherings.WhoCanInvite do
  @moduledoc """
  Who may invite people to an event. It is set as `:invite` grants on the event's own ACL, so whether someone may is one `can?(person, :invite, event)`.

  Invitations are offered only where the event is hosted, so nobody gets `:invite` on an event hosted elsewhere. On one hosted here that is not invite only, anyone who can see it may (`grant_viewers/1`). On one only invited people may attend (membership `invite_only`), it is the choice made when it was created, kept in the `info` map of the event's `extra_info` (`"who_can_invite"`), with the links, since it is one value that belongs to that event alone and is read only when someone invites.

  Limitations: the grants are made when the event is created or received, so someone it is shown to only later gets none, and making it invite only later does not take back those made before.

  The levels of an invite-only event:
    * `"organisers"` - those who hold `:invite` on the event can invite (the organiser always does), and the people they invite do not get it
    * `"one_level"` - the people invited by the organiser (or by someone who holds `:administer` or `:mediate` on the event) get `:invite`, and the people they invite do not (the default)
    * `"chain"` - everyone invited gets `:invite`
    * `"anyone_who_can_see"` - whoever can see the event gets `:invite`, invited or not, and so does everyone invited

  The choice a person makes for events they create comes from the `[:bonfire_gatherings, :default_who_can_invite]` setting.
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Repo
  import Ecto.Query

  alias Bonfire.Common.Settings
  alias Bonfire.Data.Identity.ExtraInfo

  @setting [:bonfire_gatherings, :default_who_can_invite]
  @key "who_can_invite"
  @anyone "anyone_who_can_see"
  @levels ["organisers", "one_level", "chain", @anyone]
  @default "one_level"

  @doc "The setting that holds the default level."
  def setting_keys, do: @setting

  @doc "The levels, in the order they are offered."
  def levels, do: @levels

  @doc "Whether the value (a string, or an atom of one) is a level."
  def level?(level), do: maybe_to_string(level) in @levels

  @doc "The level as a string if it is one, else nil."
  def cast(level), do: if(level?(level), do: maybe_to_string(level))

  @doc "The level a person's new events get: their (else the instance's) setting if it names a level, else `one_level`. A user whose settings are not loaded (as one who comes in over ActivityPub is) has them loaded."
  def default(%{} = user) do
    # their settings as they are now, which the one who posts over C2S may not have loaded with them (as `Bonfire.Gatherings.Events` does for the default preset)
    user = repo().maybe_preload(user, :settings, force: true)
    # the key written out, as the registry drops a key given as a module attribute
    cast(
      Settings.declare_and_get(
        [
          category: :events,
          order: 3,
          name: l("Who can invite people"),
          description:
            l(
              "Default setting for who can invite more people to the private events you organise."
            ),
          scopes: [:user, :instance],
          type: {:enum, ["organisers", "one_level", "chain", "anyone_who_can_see"]},
          # written out, as the registry can't read `@default`, so the settings page showed no choice selected
          default: "one_level",
          labels: %{
            "organisers" => l("Only organisers"),
            "one_level" => l("Organisers and the people they invite"),
            "chain" => l("Anyone invited"),
            "anyone_who_can_see" => l("Anyone who can see it")
          }
        ],
        [:bonfire_gatherings, :default_who_can_invite],
        @default,
        current_user: user
      )
    ) || @default
  end

  def default(_), do: @default

  @doc "The level the event has, or the default one if none was kept."
  def get(event) do
    event_id = id(event)

    info =
      if event_id,
        do: repo().one(from(x in ExtraInfo, where: x.id == ^event_id, select: x.info))

    cast(e(info, @key, nil)) || @default
  end

  @doc """
  Sets an invite-only event made here up for invitations: keeps its level (`level`, else the creator's default), and gives its creator `:invite` on the event's own ACL, which is made if it has none, so the invitations grant from it. With the level `anyone_who_can_see`, those who can see it get it too (`grant_viewers/1`). Returns `:ok`, or `{:error, reason}`; nothing is done for a creator on another instance, whose host takes care of its invitations.

  For an event that is not invite only, call `grant_viewers/1` instead: it has no level to keep.
  """
  def set_up(event, creator, level \\ nil) do
    cond do
      is_nil(creator) or not Bonfire.Social.is_local?(creator) ->
        :ok

      not is_nil(level) and not level?(level) ->
        {:error, "No such level of who can invite"}

      true ->
        level = cast(level) || default(creator)

        with :ok <- put(event, level),
             {:ok, acl} <-
               Bonfire.Boundaries.Acls.get_or_create_object_custom_acl(event,
                 current_user: creator,
                 skip_boundary_check: true
               ) do
          Bonfire.Boundaries.Grants.grant(id(creator), uid!(acl), :invite, true,
            skip_boundary_check: true
          )

          if level == @anyone, do: grant_viewers(event), else: :ok
        end
    end
  end

  @doc """
  Gives `:invite` on the event's own ACL (made if it has none) to everyone its boundaries let read it now (people, and circles such as local or guest), and to its creator. An event hosted elsewhere is left alone (`:ok`), as invitations are offered only where an event is hosted. Returns `:ok`, or the first refusal. Safe to repeat.

  No permission is checked: for when the event is made or received, or a data migration. Someone it is shown to later gets nothing until it is called again, and nothing is taken back from someone who can no longer read it (they cannot invite, as `Bonfire.Gatherings.RSVPs.invite/4` asks that they read it). Costs a query for who reads it, and a write for each of them.
  """
  def grant_viewers(event) do
    event = repo().maybe_preload(event, created: [creator: [character: [:peered]]])

    if Bonfire.Social.is_local?(event), do: do_grant_viewers(event), else: :ok
  end

  defp do_grant_viewers(event) do
    with {:ok, acl} <-
           Bonfire.Boundaries.Acls.get_or_create_object_custom_acl(event,
             skip_boundary_check: true
           ) do
      [e(event, :created, :creator_id, nil)]
      |> Enum.concat(
        event
        |> Bonfire.Boundaries.Controlleds.list_subjects_by_verb(:read)
        |> Enum.map(&id/1)
      )
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.map(
        &Bonfire.Boundaries.Grants.grant(&1, uid!(acl), :invite, true, skip_boundary_check: true)
      )
      |> Enum.find(:ok, &match?({:error, _}, &1))
    end
  end

  @doc "Keeps the level for the event, with any other value its `extra_info` holds. Returns `:ok`, or `{:error, reason}`."
  def put(event, level) do
    with level when is_binary(level) <- cast(level) || {:error, "No such level of who can invite"},
         {:ok, _} <- upsert(event, level) do
      :ok
    end
  end

  defp upsert(event, level) do
    case repo().one(from(x in ExtraInfo, where: x.id == ^id(event))) do
      nil ->
        %ExtraInfo{id: id(event)}
        |> ExtraInfo.changeset(%{info: %{@key => level}})
        |> repo().insert()

      %{info: info} = extra_info ->
        extra_info
        |> ExtraInfo.changeset(%{info: Map.put(info || %{}, @key, level)})
        |> repo().update()
    end
  end
end
