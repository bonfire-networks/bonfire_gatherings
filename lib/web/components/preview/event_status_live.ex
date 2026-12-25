defmodule Bonfire.Gatherings.Web.EventStatusLive do
  @moduledoc "The row of the answer block that says where things stand in place of the answer buttons: the viewer's answer, their pending request, or why there is nothing to answer. The slot holds what they can do about it, if anything."
  use Bonfire.UI.Common.Web, :stateless_component

  prop title, :string, required: true
  prop text, :string, default: nil
  prop icon, :string, required: true

  @doc "For the tests: an answer, `requested`, `ended`, or why the viewer may not answer."
  prop state, :any, required: true

  slot default

  @doc "What sits under the text, on its left edge."
  slot below

  @doc "The classes of a text action. Not a `btn`, which would outweigh the answer. The padding widens the tap area; the negative margins cancel it in the layout."
  def action_class,
    do:
      "flex items-center gap-2 shrink-0 -my-2.5 py-2.5 -mx-2 px-2 type-meta leading-6 font-medium whitespace-nowrap text-base-content hover:underline underline-offset-3 focus-ring rounded-field"

  @doc "The classes of a quieter text action, for what sits under the text."
  def quiet_action_class,
    do:
      "mt-1 -mb-2 pb-2 type-meta text-muted underline decoration-divider underline-offset-3 hover:text-base-content focus-ring"
end
