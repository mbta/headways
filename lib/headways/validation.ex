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

  alias Headways.{Query, Schedule, ScheduleGroup, TimeWindow}

  @typedoc """
  Why a single schedule record is invalid.

    * `:not_a_schedule` - the element is not a `Headways.Schedule` struct.
    * `{:invalid_field, field}` - a field is missing or has the wrong type,
      e.g. `{:invalid_field, :departure_time}` for a `NaiveDateTime` passed in.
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
    * `:unknown_time_window` - the boundaries do not match one of the
      library's time windows for `service_date` (see `Headways.TimeWindow`).
  """
  @type time_window_error ::
          {:invalid_time_window, :not_a_time_window | :end_not_after_start | :unknown_time_window}

  @typedoc """
  Errors returned by `validate_query/1`.

    * `:unrecognized_shape` - the query (including any extra keys) matches neither
      `t:Headways.Query.child_platform/0` nor `t:Headways.Query.parent_station/0`.
    * `{:invalid_field, field}` - a recognized key has the wrong type or value,
      e.g. `{:invalid_field, :direction_id}` for `2`, or
      `{:invalid_field, :route_ids}` for `[]`.
  """
  @type query_error :: {:invalid_query, :unrecognized_shape | {:invalid_field, atom()}}

  @typedoc "An invalid field in a caller-defined group."
  @type group_error :: {:invalid_group, {:invalid_field, atom()}}

  @type error :: schedule_error() | time_window_error() | query_error() | group_error()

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
  @spec validate_schedules([Schedule.t()]) :: :ok | {:error, schedule_error()}
  def validate_schedules(schedules) when is_list(schedules) do
    with :ok <- validate_each_schedule(schedules) do
      case schedules |> Enum.map(& &1.direction_id) |> Enum.uniq() |> Enum.sort() do
        [_ | [_ | _]] = direction_ids -> {:error, {:mixed_direction_ids, direction_ids}}
        _ -> :ok
      end
    end
  end

  @spec validate_each_schedule([term()]) :: :ok | {:error, schedule_error()}
  defp validate_each_schedule(schedules) do
    schedules
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn {schedule, index} ->
      case validate_schedule(schedule) do
        :ok -> nil
        {:error, reason} -> {:error, {:invalid_schedule, index, reason}}
      end
    end)
  end

  @schedule_fields [
    :trip_id,
    :route_id,
    :direction_id,
    :departure_time,
    :stop_id,
    :parent_stop_id
  ]

  @spec validate_schedule(term()) :: :ok | {:error, invalid_schedule_reason()}
  defp validate_schedule(%Schedule{} = schedule) do
    invalid_field =
      Enum.find(@schedule_fields, &(not valid_field?(&1, Map.fetch!(schedule, &1))))

    cond do
      invalid_field -> {:error, {:invalid_field, invalid_field}}
      is_nil(schedule.stop_id) and is_nil(schedule.parent_stop_id) -> {:error, :missing_stop}
      true -> :ok
    end
  end

  defp validate_schedule(_schedule), do: {:error, :not_a_schedule}

  @spec valid_field?(atom(), term()) :: boolean()
  defp valid_field?(field, value) when field in [:trip_id, :route_id],
    do: non_empty_string?(value)

  defp valid_field?(:direction_id, value), do: value in [0, 1]
  defp valid_field?(:departure_time, value), do: match?(%DateTime{}, value)

  defp valid_field?(field, value) when field in [:stop_id, :parent_stop_id],
    do: is_nil(value) or non_empty_string?(value)

  @spec non_empty_string?(term()) :: boolean()
  defp non_empty_string?(value), do: is_binary(value) and value != ""

  @doc """
  Validates an explicit fixed time window.

  ## Examples

      Headways.Validation.validate_time_window(%Headways.TimeWindow{

        start_time: DateTime.from_naive!(~N[2026-09-30 07:00:00], "America/New_York"),
        end_time: DateTime.from_naive!(~N[2026-09-30 09:00:00], "America/New_York")
      })
      #=> :ok

      # 08:00-10:00 straddles two fixed windows
      Headways.Validation.validate_time_window(%Headways.TimeWindow{

        start_time: DateTime.from_naive!(~N[2026-09-30 08:00:00], "America/New_York"),
        end_time: DateTime.from_naive!(~N[2026-09-30 10:00:00], "America/New_York")
      })
      #=> {:error, {:invalid_time_window, :not_a_fixed_window}}
  """
  @spec validate_time_window(TimeWindow.t() | term()) :: :ok | {:error, time_window_error()}
  def validate_time_window(
        %TimeWindow{start_time: %DateTime{} = start_time, end_time: %DateTime{} = end_time} =
          time_window
      ) do
    cond do
      DateTime.compare(end_time, start_time) != :gt ->
        {:error, {:invalid_time_window, :end_not_after_start}}

      is_nil(TimeWindow.normalize_window(time_window)) ->
        {:error, {:invalid_time_window, :not_a_fixed_window}}

      true ->
        :ok
    end
  end

  def validate_time_window(_time_window), do: {:error, {:invalid_time_window, :not_a_time_window}}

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
      not valid_direction_id?(direction_id) -> invalid_query_field(:direction_id)
      not valid_route_ids?(route_ids) -> invalid_query_field(:route_ids)
      true -> :ok
    end
  end

  def validate_query(_query), do: {:error, {:invalid_query, :unrecognized_shape}}

  @spec validate_group(ScheduleGroup.t()) :: :ok | {:error, group_error()}
  def validate_group(%ScheduleGroup{} = group) do
    invalid_field =
      cond do
        not is_binary(group.stop_id) or group.stop_id == "" ->
          :stop_id

        not valid_direction_id?(group.direction_id) ->
          :direction_id

        not valid_route_ids?(group.route_ids) ->
          :route_ids

        not valid_departure_times?(group.departure_times) ->
          :departure_times

        true ->
          nil
      end

    if invalid_field, do: {:error, {:invalid_group, {:invalid_field, invalid_field}}}, else: :ok
  end

  @spec valid_route_ids?(term()) :: boolean()
  defp valid_route_ids?([_ | _] = route_ids), do: Enum.all?(route_ids, &is_binary/1)
  defp valid_route_ids?(_route_ids), do: false

  @spec valid_departure_times?(term()) :: boolean()
  defp valid_departure_times?([_ | _] = departure_times),
    do: Enum.all?(departure_times, &match?(%DateTime{}, &1))

  defp valid_departure_times?(_departure_times), do: false

  @spec valid_direction_id?(term()) :: boolean()
  defp valid_direction_id?(direction_id), do: direction_id in [0, 1]

  @spec invalid_query_field(atom()) :: {:error, query_error()}
  defp invalid_query_field(field), do: {:error, {:invalid_query, {:invalid_field, field}}}
end
