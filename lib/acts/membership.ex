defmodule Bonfire.Gatherings.Acts.Membership do
  @moduledoc """
  Applies who may attend an event (a slug of the `membership` dimension: `open`, `local:members`, `on_request` or `invite_only`) to the event the epic has just stored, inside the same transaction as the insert, so an event whose membership is refused is not stored. It runs before the event is federated, as what is sent of how it takes answers is read from that membership.

  Epic Options:
    * `:membership` - the slug to apply; without one, the default event preset of the person who makes the event (`Bonfire.Gatherings.EventPresets.default_key/1`: their setting, else the one that follows their default post boundary). `false` applies nothing: for an event whose attendance is settled by the caller (one that came in as an AP object).
    * `:who_can_invite` - for an `invite_only` event made here, who may invite people to it (a level of `Bonfire.Gatherings.WhoCanInvite`); without one, the setting of the person who makes the event. The creator is given `:invite` on such an event.
    * `:current_user` - the person who makes the event, who may configure it.

  Act Options:
    * `:on` - key to find the stored event at, default: `:event`.

  An event only people invited may attend (`invite_only`) is let join by the people it is shown to (those mentioned or picked in its boundary), as the slug alone grants no one `:join`.

  On any other, whoever can see it may invite to it (`Bonfire.Gatherings.WhoCanInvite.grant_viewers/1`).
  """
  use Bonfire.Common.Utils
  import Untangle
  import Bonfire.Epics

  alias Bonfire.Epics.Epic

  def run(epic, act) do
    on = Keyword.get(act.options, :on, :event)
    options = epic.assigns[:options] || []
    slug = options[:membership]

    cond do
      epic.errors != [] ->
        maybe_debug(epic, act, length(epic.errors), "Skipping due to epic errors")
        epic

      slug == false ->
        maybe_debug(epic, act, on, "Skipping: the caller settles who may attend")
        epic

      true ->
        case epic.assigns[on] do
          %{id: _} = event ->
            apply_membership(epic, act, event, slug || default_slug(options), options)

          _ ->
            Epic.add_error(epic, act, {:error, "No event to apply the membership to"})
        end
    end
  end

  defp default_slug(options) do
    key = Bonfire.Gatherings.EventPresets.default_key(current_user: options[:current_user])
    Bonfire.Gatherings.EventPresets.get(key).membership
  end

  defp apply_membership(epic, act, event, slug, options) do
    opts = [current_user: options[:current_user]]

    with :ok <-
           Bonfire.Boundaries.Dimensions.apply_membership(event, slug, opts),
         :ok <- maybe_grant_audience(event, slug, opts),
         :ok <- maybe_set_up_invitations(event, slug, options) do
      epic
    else
      other ->
        error(other, "Could not apply the membership #{inspect(slug)} to the event")
        Epic.add_error(epic, act, other)
    end
  end

  defp maybe_grant_audience(event, "invite_only", opts),
    do: Bonfire.Boundaries.Dimensions.grant_to_audience(event, :join, opts)

  defp maybe_grant_audience(_event, _slug, _opts), do: :ok

  defp maybe_set_up_invitations(event, "invite_only", options),
    do:
      Bonfire.Gatherings.WhoCanInvite.set_up(
        event,
        options[:current_user],
        options[:who_can_invite]
      )

  defp maybe_set_up_invitations(event, _slug, _options),
    do: Bonfire.Gatherings.WhoCanInvite.grant_viewers(event)
end
