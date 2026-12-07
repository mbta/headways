defmodule Headways.Schedule do
  @moduledoc """
  The normalized schedule record consumed by `Headways.calculate_day/2` and
  `Headways.calculate_window/2`.

  Consumers own retrieval and parsing (for example from the V3 API
  `/schedules` endpoint) and adapt their own structs into a list of
  `Headways.Schedule` records. The library owns validation and calculation; it
  never fetches data or decodes API responses itself.

  ## Fields

  | Field            | Type                 | Required | Notes |
  | ---------------- | -------------------- | -------- | ----- |
  | `trip_id`        | `String.t()`         | yes      | GTFS trip ID. |
  | `stop_id`        | `String.t()` or `nil`| one of\* | Child stop / platform ID (e.g. `"70085"`), never a parent station. Required for the record to contribute to child platform entries. |
  | `parent_stop_id` | `String.t()` or `nil`| one of\* | Parent station ID (e.g. `"place-jfk"`). Required for the record to contribute to parent-station entries. |
  | `route_id`       | `String.t()`         | yes      | Original GTFS route ID. Green Line branches keep their branch IDs (`"Green-B"`, not `"Green"`). |
  | `direction_id`   | `0` or `1`           | yes      | GTFS direction ID. |
  | `departure_time` | `DateTime.t()`       | yes      | Timezone-aware departure instant. See *Timezones* below. |

  \* At least one of `stop_id` or `parent_stop_id` is required, depending on
  whether the consumer wants child platform or parent station headways; both
  may be set. A record with neither is rejected by
  `Headways.Validation.validate_schedules/1` with `:missing_stop`.

  ## Timezones

    * `departure_time` **must** be a `DateTime`, not a `NaiveDateTime`. Any
      time zone (or UTC offset) is accepted; the library compares absolute
      instants, so `2026-09-30T08:00:00-04:00` and `2026-09-30T12:00:00Z` are the
      same departure.
    * Effective windows are defined in `America/New_York` wall-clock time.
    * Intervals between departures are computed from absolute instants, so
      daylight saving transitions do not produce negative or inflated gaps
      (01:50 EDT -> 01:05 EST is a 15 minute interval).

  ## Service-day rollover

  A service day does not end at midnight. Trips running after midnight before the
  service boundary belong to the *previous* service date, and the record must say so.
    * GTFS times past `24:00:00` (e.g. `25:10:00`) must be converted by the
      consumer into the real instant on the following calendar day
      (`01:10` the next morning), not wrapped to the start of `service_date`.

  ## Examples

      %Headways.Schedule{
        trip_id: "70251234",
        stop_id: "70085",
        parent_stop_id: "place-jfk",
        route_id: "Red",
        direction_id: 0,
        departure_time: DateTime.from_naive!(~N[2026-09-30 08:04:00], "America/New_York"),
      }

      # A post-midnight departure that still belongs to the 2026-09-30 service day
      %Headways.Schedule{
        trip_id: "70259999",
        stop_id: "70085",
        parent_stop_id: "place-jfk",
        route_id: "Red",
        direction_id: 0,
        departure_time: DateTime.from_naive!(~N[2026-10-01 00:31:00], "America/New_York"),
      }
  """

  @enforce_keys [:trip_id, :route_id, :direction_id, :departure_time]
  defstruct [
    :trip_id,
    :route_id,
    :direction_id,
    :departure_time,
    stop_id: nil,
    parent_stop_id: nil
  ]

  @typedoc "GTFS direction ID."
  @type direction_id :: 0 | 1

  @typedoc "A single normalized scheduled departure."
  @type t :: %__MODULE__{
          trip_id: String.t(),
          stop_id: String.t() | nil,
          parent_stop_id: String.t() | nil,
          route_id: String.t(),
          direction_id: direction_id(),
          departure_time: DateTime.t()
        }
end
