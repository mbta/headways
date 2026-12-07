defmodule Headways.Validation do
  @moduledoc """
  Validation of consumer-supplied inputs to the pure calculation and lookup
  APIs.

  `Headways.calculate_day/2`, `Headways.calculate_window/2`, and
  `Headways.lookup/3` call these functions
  before doing any work, and return their errors unchanged, so consumers can
  also call them directly (e.g. in an adapter's tests) to check normalized
  input.

  > #### Stubbed {: .warning}
  >
  > `validate_schedules/1` currently only checks that each schedule has a
  > `stop_id` or `parent_stop_id`, and `validate_time_window/1` accepts any
  > input and returns `:ok`. The documented error reasons are the contract that
  > the real implementation will follow. `validate_query/1` is fully
  > implemented.
  """

  alias Headways.{Query, Schedule, TimeWindow}

  @typedoc """
  Why a single schedule record is invalid.

    * `:not_a_schedule` - the element is not a `Headways.Schedule` struct.
    * `{:invalid_field, field}` - a field is missing or has the wrong type,
      e.g. `{:invalid_field, :departure_time}` for a `NaiveDateTime` or `nil`.
    * `:missing_stop` - neither `stop_id` nor `parent_stop_id` is set.
  """
  @type invalid_schedule_reason :: :not_a_schedule | :missing_stop | {:invalid_field, atom()}

  @typedoc """
  Errors returned by `validate_schedules/1`.

    * `{:invalid_schedule, index, reason}` - the record at zero-based `index`
      in the supplied list is invalid.
    * `{:mixed_direction_ids, direction_ids}` - the list contains departures
      in more than one direction. Callers must filter to a single
      `direction_id` per calculation.
  """
  @type schedule_error ::
          {:invalid_schedule, index :: non_neg_integer(), invalid_schedule_reason()}
          | {:mixed_direction_ids, [Schedule.direction_id()]}

  @typedoc """
  Errors returned by `validate_time_window/1`.

    * `:not_a_time_window` - the argument is not a `Headways.TimeWindow`.
    * `:end_not_after_start` - `end_time` is not strictly after `start_time`.
    * `:not_an_effective_window` - the boundaries do not match one of the
      library's effective windows for `service_date` (see `Headways.TimeWindow`).
  """
  @type time_window_error ::
          {:invalid_time_window,
           :not_a_time_window | :end_not_after_start | :not_an_effective_window}

  @typedoc """
  Errors returned by `validate_query/1`.

    * `:unrecognized_shape` - the query (including any extra keys) matches neither
      `t:Headways.Query.child_platform/0` nor `t:Headways.Query.parent_station/0`.
    * `{:invalid_field, field}` - a recognized key has the wrong type or value,
      e.g. `{:invalid_field, :direction_id}` for `2`, or
      `{:invalid_field, :route_ids}` for `[]`.
  """
  @type query_error :: {:invalid_query, :unrecognized_shape | {:invalid_field, atom()}}

  @type error :: schedule_error() | time_window_error() | query_error()

  @doc """
  Validates a list of normalized schedule records.

  Checks that every element is a well-formed `Headways.Schedule` (see that
  module for field, timezone, and service-day requirements) and that all
  records share a single `direction_id`. An empty list is valid.

  ## Examples

      Headways.Validation.validate_schedules([%Headways.Schedule{direction_id: 0, ...}])
      #=> :ok

      Headways.Validation.validate_schedules([
        %Headways.Schedule{direction_id: 0, ...},
        %Headways.Schedule{direction_id: 1, ...}
      ])
      #=> {:error, {:mixed_direction_ids, [0, 1]}}

      Headways.Validation.validate_schedules([%{stop_id: "70085"}])
      #=> {:error, {:invalid_schedule, 0, :not_a_schedule}}

      Headways.Validation.validate_schedules([
        %Headways.Schedule{stop_id: nil, parent_stop_id: nil, ...}
      ])
      #=> {:error, {:invalid_schedule, 0, :missing_stop}}
  """
  @spec validate_schedules([Schedule.t()]) :: :ok | {:error, schedule_error()}
  def validate_schedules(schedules) when is_list(schedules) do
    schedules
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn
      {%Schedule{stop_id: nil, parent_stop_id: nil}, index} ->
        {:error, {:invalid_schedule, index, :missing_stop}}

      _ ->
        nil
    end)
  end

  @doc """
  Validates an explicit effective time window.

  ## Examples

      Headways.Validation.validate_time_window(%Headways.TimeWindow{
        service_date: ~D[2026-09-30],
        start_time: DateTime.from_naive!(~N[2026-09-30 07:00:00], "America/New_York"),
        end_time: DateTime.from_naive!(~N[2026-09-30 09:00:00], "America/New_York")
      })
      #=> :ok

      # 08:00-10:00 straddles two effective windows
      Headways.Validation.validate_time_window(%Headways.TimeWindow{
        service_date: ~D[2026-09-30],
        start_time: DateTime.from_naive!(~N[2026-09-30 08:00:00], "America/New_York"),
        end_time: DateTime.from_naive!(~N[2026-09-30 10:00:00], "America/New_York")
      })
      #=> {:error, {:invalid_time_window, :not_an_effective_window}}
  """
  @spec validate_time_window(TimeWindow.t()) :: :ok | {:error, time_window_error()}
  def validate_time_window(_time_window), do: :ok

  @doc """
  Validates a lookup query against the shapes defined in `Headways.Query`.

  ## Examples

      Headways.Validation.validate_query(%{stop_id: "70085"})
      #=> :ok

      Headways.Validation.validate_query(%{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"]})
      #=> :ok

      Headways.Validation.validate_query(%{parent_stop_id: "place-jfk"})
      #=> {:error, {:invalid_query, :unrecognized_shape}}

      Headways.Validation.validate_query(%{parent_stop_id: "place-jfk", direction_id: 2, route_ids: ["Red"]})
      #=> {:error, {:invalid_query, {:invalid_field, :direction_id}}}
  """
  @spec validate_query(Query.t()) :: :ok | {:error, query_error()}
  def validate_query(%{stop_id: stop_id} = query) when map_size(query) == 1 do
    if is_binary(stop_id), do: :ok, else: invalid_query_field(:stop_id)
  end

  def validate_query(
        %{parent_stop_id: parent_stop_id, direction_id: direction_id, route_ids: route_ids} =
          query
      )
      when map_size(query) == 3 do
    cond do
      not is_binary(parent_stop_id) -> invalid_query_field(:parent_stop_id)
      direction_id not in [0, 1] -> invalid_query_field(:direction_id)
      not valid_route_ids?(route_ids) -> invalid_query_field(:route_ids)
      true -> :ok
    end
  end

  def validate_query(_query), do: {:error, {:invalid_query, :unrecognized_shape}}

  @spec valid_route_ids?(term()) :: boolean()
  defp valid_route_ids?([_ | _] = route_ids), do: Enum.all?(route_ids, &is_binary/1)
  defp valid_route_ids?(_route_ids), do: false

  @spec invalid_query_field(atom()) :: {:error, query_error()}
  defp invalid_query_field(field), do: {:error, {:invalid_query, {:invalid_field, field}}}
end
