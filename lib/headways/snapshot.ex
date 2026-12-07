defmodule Headways.Snapshot do
  @moduledoc """
  A `Headways.Snapshot` struct is returned by `Headways.calculate_window/2`,
  and a list of `Headways.Snapshot`'s is returned by `Headways.calculate_day/2`.

  A snapshot is plain data: it holds no processes or ETS tables, and consumers
  using the pure API may store it however they like (in memory, in their own
  cache, etc.).

  Each snapshot is a single calculated headway result.

  ## Fields

    * `:stop_id` - a child platform ID (e.g. `"70085"`, matched by
      `t:Headways.Query.child_platform/0`) or a parent station ID (e.g.
      `"place-jfk"`, matched by `t:Headways.Query.parent_station/0`).
    * `:direction_id` - GTFS direction ID. Required for parent station
      entries; optional (`nil`) for platform entries.
    * `:route_ids` - the original route IDs whose departures were merged, e.g.
      `["Red"]`, `["Green-D"]`, or `["Green-B", "Green-C", "Green-D", "Green-E"]`.
      Required for parent station entries; optional for platform entries.
    * `:window` - the effective `Headways.TimeWindow` this entry applies to.
    * `:result` - `{:ok, range}`, or an error when schedule coverage is complete
      but no range can be calculated:
      * `:no_service` - no departures were scheduled in the window.
      * `:insufficient_departures` - fewer than two departures were scheduled
        in the window, so no interval exists.

  ## Examples

      # Child platform
      %Headways.Snapshot{
        stop_id: "70085",
        window: window,
        result: {:ok, {8, 13}}
      }

      # Parent station
      %Headways.Snapshot{
        stop_id: "place-jfk",
        direction_id: 0,
        route_ids: ["Red"],
        window: window,
        result: {:ok, {4, 7}}
      }
  """

  @enforce_keys [:stop_id, :window, :result]
  defstruct [:stop_id, :window, :result, direction_id: nil, route_ids: nil]

  @typedoc "Reasons a fully covered window has no calculable range."
  @type no_range_reason :: :no_service | :insufficient_departures

  @type result :: {:ok, Headways.Range.t()} | {:error, no_range_reason()}

  @type t :: %__MODULE__{
          stop_id: String.t(),
          direction_id: Headways.Schedule.direction_id() | nil,
          route_ids: [String.t()] | nil,
          window: Headways.TimeWindow.t(),
          result: result()
        }
end
