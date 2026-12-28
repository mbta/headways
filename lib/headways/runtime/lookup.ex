defmodule Headways.Runtime.Lookup do
  @moduledoc false

  # The read side of the cache: runs in the caller and applies the stale rules.

  alias Headways.{Query, Range, Runtime, Schedule, Snapshot, TimeWindow, Validation}
  alias Headways.Runtime.Cache

  @doc "Looks up the range for one child platform or parent station query."
  @spec get(Query.t(), [Runtime.get_option()]) :: Runtime.get_result()
  def get(query, opts) do
    with :ok <- Validation.validate_query(query),
         {:ok, time} <- lookup_time(opts) do
      case query do
        %{stop_id: stop_id} ->
          lookup(stop_id, nil, time)

        %{parent_stop_id: stop_id, direction_id: direction_id, route_ids: route_ids} ->
          lookup({stop_id, direction_id}, {:subset, route_ids}, time)
      end
    end
  end

  @doc "Looks up the ranges of each individual route at a parent station."
  @spec get_all(String.t(), Schedule.direction_id(), [Runtime.get_option()]) ::
          Runtime.get_all_result()
  def get_all(parent_stop_id, direction_id, opts)
      when is_binary(parent_stop_id) and direction_id in [0, 1] do
    with {:ok, time} <- lookup_time(opts) do
      key = {parent_stop_id, direction_id}

      results =
        for route_id <- single_route_ids(key),
            do: {route_id, lookup(key, {:exact, [route_id]}, time)}

      cond do
        Cache.meta().last_published_at == nil -> {:error, :not_loaded}
        error = Enum.find_value(results, &no_range_error/1) -> error
        true -> combine(results)
      end
    end
  end

  def get_all(_parent_stop_id, _direction_id, _opts),
    do: {:error, {:invalid_query, :unrecognized_shape}}

  @spec lookup_time(term()) :: {:ok, DateTime.t()} | {:error, Runtime.get_error()}
  defp lookup_time(opts) when is_list(opts) do
    case Keyword.fetch(opts, :time) do
      {:ok, %DateTime{} = time} -> {:ok, time}
      {:ok, other} -> {:error, {:invalid_option, :time, other}}
      :error -> {:ok, Cache.now()}
    end
  end

  defp lookup_time(_opts), do: {:error, {:invalid_options, :not_a_list}}

  @typep route_match :: nil | {:exact | :subset, [String.t()]}

  @spec lookup(Cache.key(), route_match(), DateTime.t()) :: Runtime.get_result()
  defp lookup(key, route_match, time) do
    meta = Cache.meta()
    entries = Enum.filter(Cache.entries(key), &matches_routes?(&1, route_match))
    current = Enum.filter(entries, &TimeWindow.contains?(&1.window, time))

    cond do
      meta.last_published_at == nil ->
        {:error, :not_loaded}

      current != [] ->
        case select_entry(current, route_match) do
          {:ok, entry} -> current_result(entry.result, meta.superseded_at)
          :ambiguous -> {:error, :ambiguous_routes}
        end

      meta.consecutive_failures > 0 ->
        prior_result(entries, time, route_match)

      true ->
        {:error, :unavailable}
    end
  end

  @spec matches_routes?(Snapshot.t(), route_match()) :: boolean()
  defp matches_routes?(_entry, nil), do: true

  defp matches_routes?(%{route_ids: route_ids}, {mode, requested}) when is_list(route_ids) do
    requested = MapSet.new(requested)
    available = MapSet.new(route_ids)

    case mode do
      :exact -> MapSet.equal?(requested, available)
      :subset -> MapSet.subset?(requested, available)
    end
  end

  defp matches_routes?(_entry, _route_match), do: false

  @spec select_entry([Snapshot.t(), ...], route_match()) :: {:ok, Snapshot.t()} | :ambiguous
  defp select_entry([entry | _], nil), do: {:ok, entry}

  defp select_entry(entries, _route_match) do
    smallest = entries |> Enum.map(&length(&1.route_ids)) |> Enum.min()
    candidates = Enum.filter(entries, &(length(&1.route_ids) == smallest))

    case Enum.uniq_by(candidates, &MapSet.new(&1.route_ids)) do
      [entry] -> {:ok, entry}
      _ -> :ambiguous
    end
  end

  @spec current_result(Snapshot.result(), DateTime.t() | nil) :: Runtime.get_result()
  defp current_result({:error, reason}, _superseded_at), do: {:error, reason}
  defp current_result({:ok, range}, nil), do: {:ok, range}

  defp current_result({:ok, range}, superseded_at) do
    if DateTime.diff(Cache.now(), superseded_at) <= Cache.stale_max_age_seconds(),
      do: {:stale, range},
      else: {:error, :unavailable}
  end

  # The range of the latest window which ended recently enough.
  @spec prior_result([Snapshot.t()], DateTime.t(), route_match()) ::
          {:stale, Range.t()} | {:error, :unavailable | :ambiguous_routes}
  defp prior_result(entries, time, route_match) do
    max_age = Cache.stale_max_age_seconds()

    recent =
      for %{window: window, result: {:ok, _}} = entry <- entries,
          DateTime.diff(time, window.end_time) in 0..max_age,
          do: entry

    case Enum.max_by(recent, &DateTime.to_unix(&1.window.end_time), fn -> nil end) do
      nil -> {:error, :unavailable}
      latest ->
        candidates =
          Enum.filter(recent, &(DateTime.compare(&1.window.end_time, latest.window.end_time) == :eq))

        case select_entry(candidates, route_match) do
          {:ok, %{result: {:ok, range}}} -> {:stale, range}
          :ambiguous -> {:error, :ambiguous_routes}
        end
    end
  end

  @spec single_route_ids(Cache.key()) :: [String.t()]
  defp single_route_ids(key) do
    Enum.uniq(for %{route_ids: [route_id]} <- Cache.entries(key), do: route_id)
  end

  @spec no_range_error({String.t(), Runtime.get_result()}) ::
          {:error, Snapshot.no_range_reason()} | nil
  defp no_range_error({_route_id, {:error, reason} = error})
       when reason in [:no_service, :insufficient_departures],
       do: error

  defp no_range_error(_result), do: nil

  @spec combine([{String.t(), Runtime.get_result()}]) :: Runtime.get_all_result()
  defp combine(results) do
    found =
      for {route_id, {status, range}} when status != :error <- results,
          do: {route_id, status, range}

    ranges = Map.new(found, fn {route_id, _status, range} -> {route_id, range} end)

    cond do
      found == [] -> {:error, :unavailable}
      Enum.any?(found, &match?({_, :stale, _}, &1)) -> {:stale, ranges}
      true -> {:ok, ranges}
    end
  end
end
