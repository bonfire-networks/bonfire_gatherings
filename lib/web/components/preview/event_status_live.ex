defmodule Bonfire.Gatherings.Web.EventStatusLive do
  @moduledoc "The row of the answer block that says where things stand in place of the answer buttons: the viewer's answer, their pending request, or why there is nothing to answer. The slot holds what they can do about it, if anything."
  use Bonfire.UI.Common.Web, :stateless_component

  prop title, :string, required: true
  prop text, :string, default: nil
  prop icon, :string, required: true

  @doc "Which state it is, for the tests: an answer, `requested`, `ended`, or a reason of `Bonfire.Gatherings.Web.EventRSVPLive.blocked_text/1`."
  prop state, :any, required: true

  slot default

  @doc "What sits under the text, on its left edge."
  slot below

  @doc "The classes of a text action in the block. Not a `btn`, whose padding and bold weight would outweigh the answer: the padding here only makes it easier to tap, and the negative margins take it back out of the layout."
  def action_class,
    do:
      "flex items-center gap-2 shrink-0 -my-2.5 py-2.5 -mx-2 px-2 type-meta leading-6 font-medium whitespace-nowrap text-base-content hover:underline underline-offset-3 focus-ring rounded-field"

  @doc "The classes of a quieter text action, for what sits under the text."
  def quiet_action_class,
    do:
      "mt-1 -mb-2 pb-2 type-meta text-muted underline decoration-divider underline-offset-3 hover:text-base-content focus-ring"
end
