defmodule Headways.Query do
  @moduledoc """
  Lookup query shapes accepted by the managed runtime's `get` functions).

  ## Child platform

  Direction and route are inferred from the platform's schedule metadata.
  Use this for touchpoints tied to a single platform or route
  or to show a destination-specific range (e.g. the Ashmont platform at JFK/UMass).

  ## Parent station

  The range is calculated from departures for the selected routes in that
  direction across all of the station's platforms. Use this for touchpoints
  that describe the whole station.

  `route_ids` selects which original route IDs were merged for the entry, and
  is compared as a set (order does not matter):

      # Combined Green Line headway at Copley
      %{
        parent_stop_id: "place-coecl",
        direction_id: 0,
        route_ids: ["Green-B", "Green-C", "Green-D", "Green-E"]
      }

      # D branch only at Copley
      %{parent_stop_id: "place-coecl", direction_id: 0, route_ids: ["Green-D"]}
  """

  @typedoc "Query for a single child platform."
  @type child_platform :: %{stop_id: String.t()}

  @typedoc "Query for a parent station in one direction for a set of routes."
  @type parent_station :: %{
          parent_stop_id: String.t(),
          direction_id: Headways.Schedule.direction_id(),
          route_ids: [String.t(), ...]
        }

  @type t :: child_platform() | parent_station()
end
