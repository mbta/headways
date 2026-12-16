defmodule Headways.ScheduleGroup do
  @moduledoc """
  A caller-defined group of departures for one headway result.

  `stop_id` identifies the platform or station, and `direction_id` and
  `route_ids` describe the departures included in the group. Callers are
  responsible for ensuring the metadata matches the departures and for
  removing duplicate schedule records before extracting departure times.
  Departures may be unsorted and may fall outside the requested window, but
  the list must not be empty; an empty list is rejected with
  `{:error, {:invalid_group, {:invalid_field, :departure_times}}}`.
  """

  @enforce_keys [:stop_id, :direction_id, :route_ids, :departure_times]
  defstruct [:stop_id, :direction_id, :route_ids, :departure_times]

  @type t :: %__MODULE__{
          stop_id: String.t(),
          direction_id: Headways.Schedule.direction_id(),
          route_ids: [String.t()],
          departure_times: [DateTime.t()]
        }
end
