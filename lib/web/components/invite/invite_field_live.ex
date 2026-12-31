defmodule Bonfire.Gatherings.Web.InviteFieldLive do
  @moduledoc "The \"Invite people\" field of the event form: the people and circles picked so far (kept in the composer's `smart_input_opts` as `invite_picks`, so that they are cleared with the rest of the form once posted), the button to open the picker (`Bonfire.Invite.Links.Web.InvitePickerLive`), and the hidden fields that send them with the event: `invite_ids[]` for people and `invite_circle_ids[]` for circles."
  use Bonfire.UI.Common.Web, :stateless_component

  prop smart_input_opts, :any, default: %{}

  @doc "The picks, as `{id, name}` for a person and `{id, name, \"circle\"}` for a circle."
  def picks(smart_input_opts), do: e(smart_input_opts, :invite_picks, nil) || []

  @doc "The ids of the picks of one kind (`\"user\"` or `\"circle\"`)."
  def ids(picks, type),
    do: for(pick <- picks, selected_type(pick) == type, do: elem(pick, 0))

  defp selected_type({_id, _name, "circle"}), do: "circle"
  defp selected_type(_), do: "user"
end
