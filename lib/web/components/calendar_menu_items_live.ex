defmodule Bonfire.Gatherings.Web.CalendarMenuItemsLive do
  @moduledoc """
  The items of a calendar menu, as `<li>` elements for the caller's `<ul>` or `Dropdown`: an item of its own per provider, or a `<details>` submenu for the providers that share a `group`. Shared by "Add to calendar" (`Bonfire.Gatherings.Web.AddToCalendarLive`) and the "Subscribe in calendar" menus, which differ in their links only.

  Stateless, so a click on a signed-in viewer's item is handled by the page's socket (`Bonfire.Gatherings.LiveHandler`). Cost: no query; the settings are read by whoever builds the entries.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  alias Bonfire.Gatherings.Calendar

  @doc "The menu's items, as built by `group/1`."
  prop entries, :list, required: true

  @doc "A DOM id the ids of the items that need one start with (the \"Copy link\" item, whose hook needs it): unique on the page, as the menu's own id is."
  prop id, :string, required: true

  @doc "`:menu` (default) for `<li>` items, or `:buttons` for a button per provider, with a dropdown for each group, for a caller that has room to show them all (the \"Subscribe to this feed\" modal)."
  prop as, :atom, default: :menu, values: [:menu, :buttons]

  @doc """
  Groups `[{provider, href}]` for display, as `{nil, [item]}` for an item of its own or `{group, items}` for a submenu, which sits where its first item is. Keeps the order given.
  """
  def group(items) do
    by_group = Enum.group_by(items, fn {provider, _} -> provider[:group] end)

    items
    |> Enum.map(fn {provider, _} = item ->
      case provider[:group] do
        nil -> {nil, [item]}
        group -> {group, by_group[group]}
      end
    end)
    |> Enum.uniq_by(fn
      {nil, [item]} -> item
      {group, _} -> group
    end)
  end

  @doc "An item's link attributes: a web calendar opens in a new tab, the ICS file downloads in place, \"Copy link\" copies its link (`id` is the prefix of its DOM id). For a signed-in viewer (`context` with a current user) a provider's item also has a `phx-click` that moves it to the top of their menu (`Bonfire.Gatherings.LiveHandler`), beside its `href`, so the link works without a socket; a guest has no socket and no settings, so none. Each click on a signed-in viewer's item sends an event, which writes their settings unless the item is already first."
  def item_attrs(provider, href, context \\ nil, id \\ nil)

  def item_attrs(%{id: :copy}, href, _context, id),
    do: ["data-role": "subscribe_copy", id: "#{id}_copy", "phx-hook": "Copy", href: href]

  def item_attrs(provider, href, context, _id) do
    base =
      case provider do
        %{format: :ics} ->
          ["data-role": "add_#{provider.id}", href: href]

        _ ->
          [
            "data-role": "add_#{provider.id}",
            href: href,
            target: "_blank",
            rel: "noopener nofollow"
          ]
      end

    if current_user_id(context),
      do: base ++ ["phx-click": "Bonfire.Gatherings:calendar_used", "phx-value-id": provider.id],
      else: base
  end

  # not from the item's position, which changes as the viewer's last used calendar moves first
  defp group_id(id, group), do: "#{id}_group_#{:erlang.phash2(group)}"

  defp button_class, do: "btn btn-sm border-0 bg-fill hover:bg-fill-strong gap-2 font-medium"

  # one literal name per icon, since a name from a variable renders nothing
  defp provider_icon(assigns) do
    ~F"""
    {#case @provider}
      {#match %{id: :google}}
        <#Icon iconify="ph:google-logo" class="size-4" />
      {#match %{group: "Outlook"}}
        <#Icon iconify="ph:microsoft-outlook-logo" class="size-4" />
      {#match _}
        <#Icon iconify="ph:calendar-blank" class="size-4" />
    {/case}
    """
  end
end
