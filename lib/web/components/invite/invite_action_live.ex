defmodule Bonfire.Gatherings.Web.InviteActionLive do
  @moduledoc "The \"Invite\" item of an event's menus (the boost menu, and the dropdowns of the Going and Interested buttons) and the small button beside Add to calendar in the answer block's row: opens the picker (`Bonfire.Gatherings.Web.InvitePickerLive`) in a modal. Shown only to someone who may invite."
  use Bonfire.UI.Common.Web, :stateless_component

  prop object, :any, required: true
  prop object_boundary, :any, default: nil

  @doc "Where it sits, for the tests and the styling: `\"boost_menu\"`, `\"rsvp_menu\"` (the Going and Interested dropdowns, not Not going) or `\"rsvp_row\"` (a small ghost button beside Add to calendar). Limitation: any other value is styled as a menu item."
  prop in_menu, :string, default: "boost_menu"

  prop parent_id, :any, default: nil

  @doc "Whether the viewer may invite to the event: nobody once it has ended (`Bonfire.Gatherings.Events.ended?/2`), else who holds `:invite` there (read from the boundary the page loaded, else asked of the event). The object's `time_span` must be loaded, or it raises. It only decides what is shown: `Bonfire.Gatherings.RSVPs.invite/4` does the refusing."
  def may_invite?(context, object, object_boundary) do
    case current_user(context) do
      nil ->
        false

      user ->
        not Bonfire.Gatherings.Events.ended?(object) and
          Bonfire.Boundaries.can?(user, :invite, boundary_or_object(object, object_boundary))
    end
  end

  @doc "The classes of the open button: a menu item, or a small ghost button in the row."
  def button_class("rsvp_row"), do: "btn btn-ghost btn-xs gap-1"
  def button_class(_in_menu), do: "flex w-full py-2 px-3 gap-2 transition-interactive focus-ring"

  defp boundary_or_object(_object, %{} = object_boundary), do: object_boundary
  defp boundary_or_object(object, _), do: object
end
