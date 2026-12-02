defmodule Bonfire.Gatherings.Settings.DefaultWhoCanInviteLive do
  @moduledoc """
  "Who can invite to my private events": the level an event that only invited people may attend starts with (see `Bonfire.Gatherings.WhoCanInvite`), unless you choose otherwise when you create it. It applies to events posted from other apps too.
  """
  use Bonfire.UI.Common.Web, :stateless_component
  use Bonfire.Common.Settings

  declare_settings(:select, l("Who can invite to my private events"),
    keys: [:bonfire_gatherings, :default_who_can_invite],
    options: [
      {"organisers", l("Only organisers")},
      {"one_level", l("Organisers and the people they invite")},
      {"chain", l("Anyone invited")}
    ],
    default_value: "one_level",
    icon: "ph:gift-duotone",
    description:
      l(
        "Who can invite more people to the private events you create: only you and the other organisers, the people you invite as well (but not the people they invite), or everyone who is invited."
      ),
    scope: :user,
    id: "events_default_who_can_invite",
    label_name: l("Who can invite to my private events")
  )
end
