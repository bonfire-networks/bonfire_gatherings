defmodule Bonfire.Gatherings.Web.Preview.EventDateChipLive do
  @moduledoc "An event's start as a weekday, day and month chip, shared by the cover (`Bonfire.Gatherings.Web.Preview.EventCoverLive`) and the upcoming events widget's agenda, which style its box differently (`class`). The copy in `bonfire_ui_social`'s ActivityStreams event preview stays apart, as that extension can't depend on this one. Renders nothing without a start."
  use Bonfire.UI.Common.Web, :stateless_component

  @doc "When the event starts, as `Bonfire.Gatherings.Web.Preview.EventLive.starts/1` gives it."
  prop starts, :any, default: nil

  @doc "The box around the three lines: background, border, padding, width, position."
  prop class, :css_class, default: nil
end
