defmodule Bonfire.Gatherings.Settings.DefaultEventPresetLive do
  @moduledoc """
  "Default event preset": the event preset the composer starts on (see `Bonfire.Gatherings.EventPresets`). Left on the first choice, it follows the default boundary for posts.
  """
  use Bonfire.UI.Common.Web, :stateless_component
  use Bonfire.Common.Settings

  declare_settings(:select, l("Default event preset"),
    keys: [:bonfire_gatherings, :default_event_preset],
    options: [
      {"", l("Same as my default boundary")},
      {"open", l("Open")},
      {"ask_to_attend", l("Ask to attend")},
      {"local_community", l("Local community")},
      {"private", l("Private")}
    ],
    default_value: nil,
    icon: "ph:lock-duotone",
    description:
      l(
        "Who can see and attend the events you create, unless you choose otherwise in the composer. By default it follows your default boundary for posts: public gives Open, local gives Local community, anything else gives Private."
      ),
    scope: :user,
    id: "events_default_preset",
    label_name: l("Default event preset")
  )
end
