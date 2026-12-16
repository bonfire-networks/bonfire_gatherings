defmodule Bonfire.Gatherings.Web.NewEventButtonLive do
  @moduledoc "The New button on `/events`: opens the composer's event form, where the instance allows it."
  use Bonfire.UI.Common.Web, :stateless_component

  # this feature's page in the settings: each feature has its own, declared by the extension that owns it
  Settings.declare_settings_category(:events,
    name: l("Events"),
    parent: :features,
    order: 3
  )

  # read with `Config.get/2` (see `local_creation?/0`), which declares nothing, so declared here. On: events made here are sent out like posts; off leaves only events arriving over C2S or federation
  Settings.declare_key([Bonfire.Gatherings.Events, :local_creation],
    category: :events,
    order: 1,
    name: l("Event publishing"),
    description: l("Users can create events on this instance."),
    scopes: [:instance],
    type: :boolean,
    default: false
  )

  @doc "The instance toggle, off by default. Read on every composer render, so from Config (one key), where instance settings are mirrored, rather than `Settings.get/3`, which copies all of the app's config each time."
  def local_creation? do
    # require Bonfire.Common.Settings
    # Bonfire.Common.Settings.get([Bonfire.Gatherings.Events, :local_creation], false, :instance) == true
    require Bonfire.Common.Config
    Bonfire.Common.Config.get([Bonfire.Gatherings.Events, :local_creation], false) == true
  end
end
