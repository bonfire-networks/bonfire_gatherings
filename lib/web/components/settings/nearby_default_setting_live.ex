defmodule Bonfire.Gatherings.Settings.NearbyDefaultSettingLive do
  @moduledoc """
  "Events near me": the radius Discover's events start within, around the viewer's saved location. An instance's default (set on the instance settings page, else in `config :bonfire_gatherings, Bonfire.Gatherings.Events`), and each user's choice (the settings cascade).

  The setting holds the radius as the number shown, in the viewer's units (the `:measurement_units` setting, as the Nearby filter row's choices are), or `"anywhere"` for no default filter.
  """
  use Bonfire.UI.Common.Web, :stateless_component
  use Bonfire.Common.Settings

  alias Bonfire.Geolocate.FeedFilterNearbyLive, as: Nearby

  @keys [Bonfire.Gatherings.Events, :default_nearby_radius]
  @anywhere "anywhere"

  @doc "The radius setting in kilometres, or nil for Anywhere (or a value that is not a radius)."
  def radius_km(context) do
    # the key written out, as the registry drops a key given as a module attribute
    case Settings.declare_and_get(
           [
             category: :events,
             order: 4,
             name: l("Events near me"),
             description:
               l(
                 "How far from your saved location to include in events listings. In kilometres, or miles if your measurement units are imperial."
               ),
             scopes: [:user, :instance],
             # numbers, as `remember/2` writes them; a form's "25" is matched by its text
             type: {:enum, ["anywhere" | Bonfire.Geolocate.FeedFilterNearbyLive.radii()]},
             # written out, as the registry keeps only a literal map of `l/1` texts (no bindings): one label per `FeedFilterNearbyLive.radii/0`
             labels: %{
               "anywhere" => l("Anywhere"),
               5 => l("5 km or mi"),
               10 => l("10 km or mi"),
               25 => l("25 km or mi"),
               50 => l("50 km or mi"),
               100 => l("100 km or mi")
             }
           ],
           [Bonfire.Gatherings.Events, :default_nearby_radius],
           nil,
           context
         )
         |> radius() do
      radius when is_number(radius) and radius > 0 -> Nearby.to_km(radius, Nearby.units(context))
      _ -> nil
    end
  end

  defp radius(radius) when is_number(radius), do: radius

  defp radius(radius) when is_binary(radius) do
    case Float.parse(radius) do
      {radius, ""} -> radius
      _ -> nil
    end
  end

  defp radius(_), do: nil

  @doc "The Nearby filter that Discover starts with: around the viewer's saved location (never geocoded here) at the radius setting, keeping events with no place; nil for Anywhere or with no saved location."
  def filter(context) do
    with km when is_number(km) <- radius_km(context),
         %{lat: lat, long: long} <- Nearby.viewer_location(context) do
      %{lat: lat, long: long, km: km, include_no_place: true}
    else
      _ -> nil
    end
  end

  @doc "Saves the radius of a Nearby filter (nil, or with no radius, is Anywhere) as the user's own setting."
  def remember(user, nearby) do
    value =
      case nearby do
        %{km: km} when is_number(km) -> Nearby.from_km(km, Nearby.units(user))
        _ -> @anywhere
      end

    Settings.put(@keys, value, current_user: user, scope: :user)
  end
end
