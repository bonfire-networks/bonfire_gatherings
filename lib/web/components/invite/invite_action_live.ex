defmodule Bonfire.Gatherings.Web.InviteActionLive do
  @moduledoc "The \"Invite\" item of an event's menus (the boost menu, and the dropdowns of the Going, Interested and Not going buttons): opens the picker (`Bonfire.Gatherings.Web.InvitePickerLive`) in a modal. Shown only to someone who may invite."
  use Bonfire.UI.Common.Web, :stateless_component

  prop object, :any, required: true
  prop object_boundary, :any, default: nil

  @doc "The menu it sits in, for the tests and the styling (`\"boost_menu\"` or `\"rsvp_menu\"`)."
  prop in_menu, :string, default: "boost_menu"

  prop parent_id, :any, default: nil

  @doc "Whether the viewer may invite to the event: on an invite-only event, only who holds `:invite` there (read from the boundary the page loaded, else asked of the event); on any other, anyone signed in who can see it."
  def may_invite?(context, object, object_boundary) do
    case current_user(context) do
      nil ->
        false

      user ->
        Bonfire.Boundaries.can?(user, :invite, boundary_or_object(object, object_boundary)) or
          Bonfire.Boundaries.Presets.membership_slug(object) != "invite_only"
    end
  end

  defp boundary_or_object(_object, %{} = object_boundary), do: object_boundary
  defp boundary_or_object(object, _), do: object
end
