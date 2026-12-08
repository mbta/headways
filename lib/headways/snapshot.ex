defmodule Headways.Snapshot do
  @moduledoc """
  A list of `Headways.Snapshot` structs is returned by both
  `Headways.calculate_window/2` and `Headways.calculate_day/2`.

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

  ## Serialization

  `to_map/1` and `from_map/1` convert snapshots to and from JSON-safe maps with
  string keys, and `encode/1` and `decode/1` convert a snapshot or a list of
  snapshots to and from a JSON string:

      %{
        "stop_id" => "place-jfk",
        "direction_id" => 0,
        "route_ids" => ["Red"],
        "start_time" => "2026-09-30T07:00:00-04:00",
        "end_time" => "2026-09-30T09:00:00-04:00",
        "status" => "ok",
        "range" => [4, 7]
      }

  `"status"` is `"ok"`, `"no_service"`, or `"insufficient_departures"`, and
  `"range"` is `nil` unless the status is `"ok"`. Window times are ISO 8601 with
  a UTC offset and are decoded into `America/New_York`.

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

  @typedoc "Errors returned when deserializing a snapshot."
  @type decode_error :: {:invalid_snapshot, term()}

  @status_by_name %{
    "ok" => :ok,
    "no_service" => :no_service,
    "insufficient_departures" => :insufficient_departures
  }

  @doc "Converts a snapshot into a JSON-safe map with string keys."
  @spec to_map(t()) :: map()
  def to_map(%__MODULE__{window: window, result: result} = snapshot) do
    {status, range} =
      case result do
        {:ok, {low, high}} -> {"ok", [low, high]}
        {:error, reason} -> {Atom.to_string(reason), nil}
      end

    %{
      "stop_id" => snapshot.stop_id,
      "direction_id" => snapshot.direction_id,
      "route_ids" => snapshot.route_ids,
      "start_time" => DateTime.to_iso8601(window.start_time),
      "end_time" => DateTime.to_iso8601(window.end_time),
      "status" => status,
      "range" => range
    }
  end

  @doc "Builds a snapshot from a map produced by `to_map/1`."
  @spec from_map(map()) :: {:ok, t()} | {:error, decode_error()}
  def from_map(%{} = map) do
    with {:ok, stop_id} <- fetch(map, "stop_id", &non_empty_string?/1),
         {:ok, direction_id} <- fetch(map, "direction_id", &(&1 in [nil, 0, 1])),
         {:ok, route_ids} <- fetch(map, "route_ids", &route_ids?/1),
         {:ok, start_time} <- fetch_datetime(map, "start_time"),
         {:ok, end_time} <- fetch_datetime(map, "end_time"),
         {:ok, result} <- parse_result(map["status"], map["range"]) do
      {:ok,
       %__MODULE__{
         stop_id: stop_id,
         direction_id: direction_id,
         route_ids: route_ids,
         window: %Headways.TimeWindow{start_time: start_time, end_time: end_time},
         result: result
       }}
    end
  end

  def from_map(other), do: {:error, {:invalid_snapshot, {:not_a_map, other}}}

  @doc "Encodes a snapshot, or a list of snapshots, as a JSON string."
  @spec encode(t() | [t()]) :: String.t()
  def encode(snapshots) when is_list(snapshots),
    do: snapshots |> Enum.map(&to_map/1) |> JSON.encode!()

  def encode(%__MODULE__{} = snapshot), do: snapshot |> to_map() |> JSON.encode!()

  @doc """
  Decodes a JSON string produced by `encode/1`. Returns a single snapshot or a
  list, matching what was encoded.
  """
  @spec decode(String.t()) :: {:ok, t() | [t()]} | {:error, decode_error()}
  def decode(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, maps} when is_list(maps) -> decode_list(maps)
      {:ok, map} -> from_map(map)
      {:error, reason} -> {:error, {:invalid_snapshot, {:invalid_json, reason}}}
    end
  end

  @spec decode_list([term()]) :: {:ok, [t()]} | {:error, decode_error()}
  defp decode_list(maps) do
    maps
    |> Enum.reduce_while({:ok, []}, fn map, {:ok, acc} ->
      case from_map(map) do
        {:ok, snapshot} -> {:cont, {:ok, [snapshot | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, snapshots} -> {:ok, Enum.reverse(snapshots)}
      error -> error
    end
  end

  @spec fetch(map(), String.t(), (term() -> boolean())) ::
          {:ok, term()} | {:error, decode_error()}
  defp fetch(map, key, valid?) do
    value = Map.get(map, key)
    if valid?.(value), do: {:ok, value}, else: invalid_field(key)
  end

  @spec fetch_datetime(map(), String.t()) :: {:ok, DateTime.t()} | {:error, decode_error()}
  defp fetch_datetime(map, key) do
    with value when is_binary(value) <- Map.get(map, key),
         {:ok, datetime, _offset} <- DateTime.from_iso8601(value) do
      {:ok, Headways.TimeWindow.to_local(datetime)}
    else
      _ -> invalid_field(key)
    end
  end

  @spec parse_result(term(), term()) :: {:ok, result()} | {:error, decode_error()}
  defp parse_result("ok", [low, high])
       when is_integer(low) and is_integer(high) and 0 < low and low <= high,
       do: {:ok, {:ok, {low, high}}}

  defp parse_result("ok", _range), do: invalid_field("range")

  defp parse_result(status, nil) when is_map_key(@status_by_name, status),
    do: {:ok, {:error, Map.fetch!(@status_by_name, status)}}

  defp parse_result(status, _range) when is_map_key(@status_by_name, status),
    do: invalid_field("range")

  defp parse_result(_status, _range), do: invalid_field("status")

  @spec route_ids?(term()) :: boolean()
  defp route_ids?(nil), do: true

  defp route_ids?(route_ids) when is_list(route_ids),
    do: Enum.all?(route_ids, &non_empty_string?/1)

  defp route_ids?(_route_ids), do: false

  @spec non_empty_string?(term()) :: boolean()
  defp non_empty_string?(value), do: is_binary(value) and value != ""

  @spec invalid_field(String.t()) :: {:error, decode_error()}
  defp invalid_field(key), do: {:error, {:invalid_snapshot, {:invalid_field, key}}}
end
