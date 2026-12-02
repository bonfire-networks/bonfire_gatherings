defmodule Bonfire.Gatherings.Web.InvitePickerLive do
  @moduledoc """
  The people and circles picker opened in a modal: the same contact picker as for a new message (`Bonfire.UI.Me.ContactPickerLive`), with the viewer's circles offered too. It holds the list picked.

  For an existing event (an Invite action), the button to confirm sends the list with the event to `Bonfire.Gatherings:invite` (handled by `Bonfire.Gatherings.LiveHandler`, which expands the circles into their members and invites each). For an event being written (`for_composer`), there is no button: each pick is kept in the composer's options (`invite_picks`), which the create form sends with the event.
  """
  use Bonfire.UI.Common.Web, :stateful_component

  prop object, :any, default: nil

  @doc "Picks to start from: `{id, name}` for a person, `{id, name, \"circle\"}` for a circle."
  prop initial, :list, default: []

  prop for_composer, :boolean, default: false

  data picked, :list, default: []

  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:picked, fn -> assigns[:initial] || [] end)}
  end

  def handle_event("toggle", %{"id" => id, "name" => name} = params, socket) do
    picked = socket.assigns.picked

    picked =
      if Enum.any?(picked, &(elem(&1, 0) == id)) do
        Enum.reject(picked, &(elem(&1, 0) == id))
      else
        entry = if params["type"] == "circle", do: {id, name, "circle"}, else: {id, name}
        picked ++ [entry]
      end

    if socket.assigns.for_composer,
      do:
        Bonfire.UI.Common.SmartInput.LiveHandler.set_smart_input_opts(socket, %{
          invite_picks: picked
        })

    {:noreply, assign(socket, picked: picked)}
  end
end
