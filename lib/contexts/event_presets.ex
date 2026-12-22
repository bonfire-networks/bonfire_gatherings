defmodule Bonfire.Gatherings.EventPresets do
  @moduledoc """
  The presets the event composer offers (`event_presets` in `:bonfire_gatherings` config), each bundling who can see the event (a post boundary preset) with who can attend it (a slug of the `membership` dimension).

  The composer starts on `default_key/1`: the person's (else the instance's) `[:bonfire_gatherings, :default_event_preset]` setting, else the preset that matches their default post boundary.

  A preset is chosen in the composer's dropdown. Its attendance can then be changed on its own, in the boundary modal's "Who can attend" section. The choice lives in the composer's `smart_input_opts` as `type_policy_choice` (a preset key) and `type_policy_membership` (a membership slug), and reaches `create_event` as the `policy_choice` and `policy_membership` form fields.
  """
  use Bonfire.Common.Utils
  use Bonfire.Common.Localise

  alias Bonfire.Common.Settings

  @setting [:bonfire_gatherings, :default_event_preset]
  @custom_icon "ph:sliders-horizontal-duotone"

  @doc "The setting that holds the default preset key."
  def setting_keys, do: @setting

  @doc "The preset keys, in the order they are offered."
  def keys, do: Config.get(:event_preset_order, [], :bonfire_gatherings)

  @doc "A preset's config map (`label`, `description`, `icon`, `visibility`, `membership`), or nil."
  def get(key) when is_binary(key),
    do: Bonfire.Boundaries.Presets.preset_meta(Bonfire.Gatherings.Event, key)

  def get(_), do: nil

  @doc "The preset key the composer starts on: the setting, if it names a preset, else the one matching the default post boundary (public: open, local: local community, anything else: private)."
  def default_key(context), do: explicit_key(context) || from_post_default(context)

  @doc "The preset key the person (else the instance) has set as their default, if it names a preset, with no fallback: nil when none is set."
  def explicit_key(context) do
    # saved settings may come back with atom values
    # the key written out, as the registry drops a key given as a module attribute
    key =
      Settings.declare_and_get(
        [
          category: :events,
          order: 2,
          name: l("Default event preset"),
          description:
            l(
              "Who can see and attend the events you create, unless you choose otherwise in the composer. By default it follows your default boundary for posts: public gives Open, local gives Local community, anything else gives Private."
            ),
          scopes: [:user, :instance],
          type: {:enum, ["open", "ask_to_attend", "local_community", "private"]},
          labels: %{
            nil => l("Same as my default boundary"),
            "open" => l("Open"),
            "ask_to_attend" => l("Ask to attend"),
            "local_community" => l("Local community"),
            "private" => l("Private")
          }
        ],
        [:bonfire_gatherings, :default_event_preset],
        nil,
        context
      )
      |> maybe_to_string()

    if key != "" and get(key), do: key
  end

  defp from_post_default(context) do
    case Bonfire.Boundaries.Presets.default_boundaries(context) do
      [{"public", _} | _] -> "open"
      [{"local", _} | _] -> "local_community"
      _ -> "private"
    end
  end

  @doc "The membership slugs offered in the \"Who can attend\" section, in order."
  def membership_slugs, do: Bonfire.Boundaries.Presets.dimension_slug_order(:membership)

  @doc "A preset's visibility as a boundary list."
  def to_boundaries(%{visibility: visibility, label: label}), do: [{visibility, label}]

  @doc "The boundary the composer holds: the default preset's while nothing has been chosen and the boundary is still the default post one, else the one it has."
  def boundaries_for(nil, to_boundaries, context) do
    if slug(to_boundaries) == slug(Bonfire.Boundaries.Presets.default_boundaries(context)),
      do: to_boundaries(get(default_key(context))),
      else: to_boundaries
  end

  def boundaries_for(_choice, to_boundaries, _context), do: to_boundaries

  @doc "The slug of a boundary list's first entry (`[{\"public\", \"Public\"}]` gives `\"public\"`)."
  def slug([{slug, _} | _]), do: to_string(slug)
  def slug([slug | _]) when is_binary(slug), do: slug
  def slug(_), do: nil

  @doc "The attendance slug to apply to a new event, from the form's `policy_membership` and `policy_choice` fields (a missing or unknown one falls back to the preset's, and that to the default preset's)."
  def membership_for(choice, membership, context) do
    if membership in membership_slugs() do
      membership
    else
      (get(choice) || get(default_key(context))).membership
    end
  end

  @doc "What the composer's dropdown and the modal's section show: the dropdown's options, the boundary the composer holds, the chosen attendance and the attendance choices."
  def policy(smart_input_opts, to_boundaries, context) do
    choice = e(smart_input_opts, :type_policy_choice, nil)
    to_boundaries = boundaries_for(choice, to_boundaries, context)
    visibility = slug(to_boundaries)
    key = if get(choice), do: choice, else: default_key(context)
    membership = e(smart_input_opts, :type_policy_membership, nil) || get(key).membership

    matching =
      Bonfire.Boundaries.Presets.preset_slug_for_dims(Bonfire.Gatherings.Event, %{
        visibility: visibility,
        membership: membership
      })

    selected = matching && get(matching)

    # the choice is for where only invited people attend: on any other event, anyone who can see it may invite
    {who_can_invite, levels} =
      if membership == "invite_only",
        do:
          {who_can_invite_for(e(smart_input_opts, :type_policy_who_can_invite, nil), context),
           Bonfire.Gatherings.WhoCanInvite.levels()},
        else: {"anyone_who_can_see", ["anyone_who_can_see"]}

    %{
      label: l("Who can see and attend"),
      icon: (selected && selected.icon) || @custom_icon,
      selected_label: (selected && selected.label) || l("Custom"),
      description: l("Choose who can see the event and who can attend it."),
      to_boundaries: to_boundaries,
      fields: %{
        "policy_choice" => matching || key,
        "policy_membership" => membership,
        "policy_who_can_invite" => who_can_invite
      },
      extra_sections: [who_can_invite_section(who_can_invite, levels)],
      options:
        for key <- keys(), preset = get(key) do
          %{
            id: key,
            label: preset.label,
            icon: preset.icon,
            description: preset.description,
            selected?: key == matching
          }
        end,
      section: %{
        title: l("Who can attend"),
        options:
          for slug <- membership_slugs(),
              invite_only_fits?(slug, visibility),
              meta = Bonfire.Boundaries.Presets.dimension_options(:membership)[slug] do
            %{
              id: slug,
              label: meta[:label],
              description: meta[:description],
              selected?: slug == membership
            }
          end
      }
    }
  end

  # an event anyone (or anyone local) can see has no invited audience: invite only is offered only where the event is shown to the mentioned or picked people
  defp invite_only_fits?("invite_only", visibility), do: visibility not in ["public", "local"]
  defp invite_only_fits?(_slug, _visibility), do: true

  # the levels are `Bonfire.Gatherings.WhoCanInvite`'s; the form starts on the person's default one
  defp who_can_invite_for(slug, context),
    do:
      Bonfire.Gatherings.WhoCanInvite.cast(slug) ||
        Bonfire.Gatherings.WhoCanInvite.default(current_user(context))

  defp who_can_invite_section(chosen, levels) do
    %{
      id: "who_can_invite",
      title: l("Who can invite"),
      options: Enum.filter(who_can_invite_options(chosen), &(&1.id in levels))
    }
  end

  defp who_can_invite_options(chosen),
    do: [
      %{
        id: "organisers",
        label: l("Only organisers"),
        description: l("Only you and the other organisers can invite people."),
        selected?: chosen == "organisers"
      },
      %{
        id: "one_level",
        label: l("Organisers and the people they invite"),
        description: l("People you invite can invite others too, but those they invite cannot."),
        selected?: chosen == "one_level"
      },
      %{
        id: "chain",
        label: l("Anyone invited"),
        description:
          l(
            "Everyone invited can invite others, who can invite others in turn: you do not control who gets invited."
          ),
        selected?: chosen == "chain"
      },
      %{
        id: "anyone_who_can_see",
        label: l("Anyone who can see it"),
        description:
          l("Everyone who can see the event can invite others to it, without being invited."),
        selected?: chosen == "anyone_who_can_see"
      }
    ]

  @doc "What choosing in the dropdown (`%{\"id\" => preset key}`) or in the section (`%{\"choice\" => membership slug}`) sets, as `{:ok, boundary to hold (nil to keep the current one), new smart_input_opts entries}`."
  def choose(params, smart_input_opts, context)

  def choose(%{"id" => key}, _smart_input_opts, _context) do
    if preset = get(key),
      do:
        {:ok, to_boundaries(preset),
         %{type_policy_choice: key, type_policy_membership: nil, type_policy_who_can_invite: nil}},
      else: :error
  end

  def choose(%{"section" => "who_can_invite", "choice" => slug}, _smart_input_opts, _context) do
    if Bonfire.Gatherings.WhoCanInvite.level?(slug),
      do: {:ok, nil, %{type_policy_who_can_invite: slug}},
      else: :error
  end

  # only the attendance changes: the boundary (and the preset chosen, if any) stay as they are
  def choose(%{"choice" => slug}, _smart_input_opts, _context) do
    if slug in membership_slugs(),
      do: {:ok, nil, %{type_policy_membership: slug}},
      else: :error
  end

  def choose(_, _, _), do: :error
end
