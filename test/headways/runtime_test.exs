defmodule Headways.RuntimeTest do
  use ExUnit.Case, async: false

  alias Headways.{Schedule, TimeWindow}

  @now DateTime.from_naive!(
         ~N[2026-09-30 08:00:00],
         "America/New_York",
         Tz.TimeZoneDatabase
       )
  @day ~D[2026-09-30]

  defmodule FakeProvider do
    @behaviour Headways.ScheduleProvider

    @impl true
    def load(request, opts) do
      send(opts[:notify], {:provider_request, request})

      case Agent.get_and_update(opts[:responses], fn [response | rest] -> {response, rest} end) do
        fun when is_function(fun, 1) -> fun.(request)
        response -> response
      end
    end
  end

  setup do
    responses = start_supervised!({Agent, fn -> [] end})
    %{responses: responses}
  end

  test "creates an empty ETS cache immediately and loads in the background", %{
    responses: responses
  } do
    provider = provider(responses, [successful_data("v1")])
    start_runtime(provider)

    assert Headways.get(%{stop_id: "70085"}, time: @now) == {:error, :not_loaded} or
             match?({:ok, _}, Headways.get(%{stop_id: "70085"}, time: @now))

    assert_receive {:provider_request, request}
    assert request.service_dates == [@day, ~D[2026-10-01]]
    # The 03:00-07:00 window has already ended
    assert length(request.windows) == 19
    assert hd(request.windows) == window("07:00", "09:00")
    wait_until_loaded()

    assert {:ok, {5, 10}} = Headways.get(%{stop_id: "70085"}, time: @now)
    assert :ets.whereis(Headways.Runtime.Cache) != :undefined
  end

  test "requests the next service day within two refresh intervals of the boundary", %{
    responses: responses
  } do
    for {time, dates, window_count} <- [
          {~T[00:59:00], [@day], 1},
          {~T[01:00:00], [@day, ~D[2026-10-01]], 11},
          {~T[03:00:00], [~D[2026-10-01]], 10}
        ] do
      now = TimeWindow.local_datetime(~D[2026-10-01], time)
      provider = provider(responses, [successful_data("v1")])
      start_runtime(provider, now: fn -> now end, refresh_interval: :timer.hours(1))

      assert_receive {:provider_request, request}
      assert request.service_dates == dates
      assert length(request.windows) == window_count

      stop_supervised!(Headways.Runtime)
    end
  end

  test "calculates each consumer-supplied schedule list independently", %{responses: responses} do
    window = window("07:00", "09:00")

    data = %{
      schedules: [
        departures("70085", "place-jfk", "Red", ["07:00", "07:05", "07:15"]),
        departures("70095", "place-jfk", "Orange", ["07:00", "07:10", "07:30"])
      ],
      coverage: [window],
      version: "v1",
      retrieved_at: @now
    }

    provider = provider(responses, [{:ok, data}])
    start_runtime(provider)
    wait_until_loaded()

    assert {:ok, {5, 10}} = Headways.get(%{stop_id: "70085"}, time: @now)
    assert {:ok, {10, 20}} = Headways.get(%{stop_id: "70095"}, time: @now)

    assert {:ok, %{"Orange" => {10, 20}, "Red" => {5, 10}}} =
             Headways.get_all("place-jfk", 0, time: @now)

    assert {:ok, {5, 10}} =
             Headways.get(
               %{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"]},
               time: @now
             )
  end

  test "parent lookup prefers exact and smallest route supersets", %{responses: responses} do
    b = departures(nil, "place-coecl", "Green-B", ["07:00", "07:10", "07:30"])
    c = departures(nil, "place-coecl", "Green-C", ["07:05", "07:20"])
    d = departures(nil, "place-coecl", "Green-D", ["07:07", "07:25"])

    data = %{schedules: [b ++ c ++ d, b ++ c, b ++ d, b], coverage: [window("07:00", "09:00")]}
    start_runtime(provider(responses, [{:ok, data}]))
    wait_until_loaded()

    query = %{parent_stop_id: "place-coecl", direction_id: 0, route_ids: ["Green-B"]}
    assert {:ok, {10, 20}} = Headways.get(query, time: @now)
    assert {:ok, {5, 10}} = Headways.get(%{query | route_ids: ["Green-C"]}, time: @now)
    assert {:ok, {5, 10}} = Headways.get(%{query | route_ids: ["Green-C", "Green-B"]}, time: @now)
    assert {:error, :unavailable} = Headways.get(%{query | route_ids: ["Green-E"]}, time: @now)
    assert {:ok, %{"Green-B" => {10, 20}}} = Headways.get_all("place-coecl", 0, time: @now)
  end

  test "reports ambiguous smallest route supersets, including stale fallback", %{
    responses: responses
  } do
    b = departures(nil, "place-coecl", "Green-B", ["07:00", "07:10", "07:30"])
    c = departures(nil, "place-coecl", "Green-C", ["07:05", "07:20"])
    d = departures(nil, "place-coecl", "Green-D", ["07:07", "07:25"])

    data = %{schedules: [b ++ c, b ++ d], coverage: [window("07:00", "09:00")]}
    start_runtime(provider(responses, [{:ok, data}, {:error, :transport}]))
    wait_until_loaded()

    query = %{parent_stop_id: "place-coecl", direction_id: 0, route_ids: ["Green-B"]}
    assert {:error, :ambiguous_routes} = Headways.get(query, time: @now)
    assert {:ok, {5, 10}} = Headways.get(%{query | route_ids: ["Green-C"]}, time: @now)
    assert {:error, :unavailable} = Headways.get_all("place-coecl", 0, time: @now)

    Headways.refresh()
    wait_until(fn -> Headways.status().consecutive_failures == 1 end)

    assert {:error, :ambiguous_routes} = Headways.get(query, time: local("09:30"))
    assert {:stale, {5, 10}} = Headways.get(%{query | route_ids: ["Green-C"]}, time: local("09:30"))
  end

  test "supports a single schedule list and reports authoritative no-range results", %{
    responses: responses
  } do
    provider =
      provider(responses, [
        {:ok,
         %{
           schedules: departures("70085", nil, "Red", ["08:00"]),
           coverage: [window("07:00", "09:00")],
           version: "v1"
         }}
      ])

    start_runtime(provider)
    wait_until_loaded()

    assert Headways.get(%{stop_id: "70085"}, time: @now) ==
             {:error, :insufficient_departures}
  end

  test "rejects provider data without required schedules", %{responses: responses} do
    provider =
      provider(responses, [
        {:ok, %{coverage: [window("07:00", "09:00")], version: "invalid"}}
      ])

    start_runtime(provider)
    wait_until(fn -> Headways.status().consecutive_failures == 1 end)

    assert Headways.status().load_state == :not_loaded
    assert {:error, :not_loaded} = Headways.get(%{stop_id: "70085"}, time: @now)
  end

  test "a provider error preserves the cache and status reports refresh health", %{
    responses: responses
  } do
    provider = provider(responses, [successful_data("v1"), {:error, :transport}])
    start_runtime(provider)
    wait_until_loaded()
    assert :ok = Headways.refresh()
    wait_until(fn -> Headways.status().consecutive_failures == 1 end)

    assert {:ok, {5, 10}} = Headways.get(%{stop_id: "70085"}, time: @now)

    assert %{
             load_state: :loaded,
             refreshing?: false,
             applied_version: "v1",
             consecutive_failures: 1
           } = Headways.status()
  end

  test "returns bounded stale values after a failed refresh or unpublished version", %{
    responses: responses
  } do
    provider = provider(responses, [successful_data("v1"), {:error, :transport}])
    start_runtime(provider)
    wait_until_loaded()
    Headways.refresh()
    wait_until(fn -> Headways.status().consecutive_failures == 1 end)

    assert {:stale, {5, 10}} =
             Headways.get(%{stop_id: "70085"}, time: local("09:30"))

    assert {:error, :unavailable} =
             Headways.get(%{stop_id: "70085"}, time: local("12:30"))

    {:ok, data} = successful_data("v2")
    [first | rest] = data.schedules
    mixed_directions = %{data | schedules: [%{first | direction_id: 1} | rest]}
    Agent.update(responses, fn _ -> [{:ok, mixed_directions}] end)

    Headways.refresh()
    wait_until(fn -> Headways.status().pending_version == "v2" end)

    assert Headways.status().applied_version == "v1"
    assert {:stale, {5, 10}} = Headways.get(%{stop_id: "70085"}, time: @now)
    assert {:stale, %{"Red" => {5, 10}}} = Headways.get_all("place-jfk", 0, time: @now)
  end

  @tag :capture_log
  test "reports a crashed or timed out worker and keeps refreshing", %{responses: responses} do
    provider =
      provider(responses, [
        fn _request -> raise "boom" end,
        fn _request -> Process.sleep(:infinity) end,
        successful_data("v1")
      ])

    start_runtime(provider, refresh_timeout: 50)
    wait_until(fn -> Headways.status().consecutive_failures == 1 end)

    Headways.refresh()
    wait_until(fn -> Headways.status().consecutive_failures == 2 end)

    Headways.refresh()
    wait_until_loaded()
    assert Headways.status().consecutive_failures == 0
  end

  test "refresh false avoids provider calls and manual refresh still works", %{
    responses: responses
  } do
    provider = provider(responses, [successful_data("v1")])
    start_runtime(provider, refresh: false)

    assert Headways.status().load_state == :not_loaded
    refute_receive {:provider_request, _}, 20

    assert :ok = Headways.refresh()
    wait_until_loaded()
    assert {:ok, {5, 10}} = Headways.get(%{stop_id: "70085"}, time: @now)
  end

  test "emits success, skipped, and failure telemetry", %{responses: responses} do
    id = {__MODULE__, make_ref()}

    :telemetry.attach_many(
      id,
      [
        [:headways, :refresh, :success],
        [:headways, :refresh, :skipped],
        [:headways, :refresh, :failure]
      ],
      &__MODULE__.forward_telemetry/4,
      self()
    )

    on_exit(fn -> :telemetry.detach(id) end)

    provider =
      provider(responses, [
        successful_data("v1"),
        successful_data("v1"),
        {:error, :transport}
      ])

    start_runtime(provider)
    wait_until_loaded()
    assert_receive {:telemetry, [:headways, :refresh, :success], %{duration: _}, %{version: "v1"}}

    Headways.refresh()
    assert_receive {:telemetry, [:headways, :refresh, :skipped], %{duration: _}, %{version: "v1"}}

    wait_until(fn -> not Headways.status().refreshing? end)
    Headways.refresh()

    assert_receive {:telemetry, [:headways, :refresh, :failure], %{duration: _},
                    %{stage: :provider, category: :unavailable}}
  end

  test "rejects invalid providers" do
    assert_raise ArgumentError, fn -> Headways.Runtime.start_link(schedule_provider: String) end
    assert_raise KeyError, fn -> Headways.Runtime.start_link([]) end
  end

  # Public so telemetry gets a module function capture rather than a local one
  def forward_telemetry(event, measurements, metadata, test_pid),
    do: send(test_pid, {:telemetry, event, measurements, metadata})

  defp start_runtime(provider, opts \\ []) do
    start_supervised!(
      {Headways,
       Keyword.merge(
         [
           schedule_provider: provider,
           refresh_interval: :timer.hours(24),
           refresh_timeout: 1_000,
           now: fn -> @now end
         ],
         opts
       )}
    )
  end

  defp provider(responses, initial_responses) do
    Agent.update(responses, fn _ -> initial_responses end)
    {FakeProvider, responses: responses, notify: self()}
  end

  defp successful_data(version) do
    {:ok,
     %{
       schedules: departures("70085", "place-jfk", "Red", ["07:00", "07:05", "07:15"]),
       coverage: [window("07:00", "09:00")],
       version: version,
       retrieved_at: @now
     }}
  end

  defp departures(stop_id, parent_stop_id, route_id, times) do
    Enum.with_index(times, fn time, index ->
      %Schedule{
        trip_id: "#{route_id}-#{index}",
        stop_id: stop_id,
        parent_stop_id: parent_stop_id,
        route_id: route_id,
        direction_id: 0,
        departure_time: local(time)
      }
    end)
  end

  defp wait_until_loaded do
    wait_until(fn -> Headways.status().load_state == :loaded end)
  end

  defp wait_until(fun, attempts \\ 100)

  defp wait_until(fun, attempts) when attempts > 0 do
    if fun.() do
      :ok
    else
      Process.sleep(10)
      wait_until(fun, attempts - 1)
    end
  end

  defp wait_until(_fun, 0), do: flunk("condition was not met")

  defp window(start_time, end_time),
    do: %TimeWindow{start_time: local(start_time), end_time: local(end_time)}

  defp local(time),
    do: TimeWindow.local_datetime(@day, Time.from_iso8601!(time <> ":00"))
end
