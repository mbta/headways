defmodule Headways.RuntimeTest do
  use ExUnit.Case, async: false

  defmodule FakeProvider do
    @behaviour Headways.ScheduleProvider
    @impl true
    def load(_request, _opts), do: {:ok, %{schedules: []}}
  end

  test "starts under a supervisor and serves stub lookups" do
    start_supervised!({Headways, schedule_provider: {FakeProvider, foo: :bar}, refresh: false})

    assert Headways.get(%{stop_id: "70085"}) == {:ok, {7, 12}}

    assert Headways.get(%{parent_stop_id: "place-jfk", direction_id: 0, route_ids: ["Red"]},
             time: DateTime.utc_now()
           ) == {:ok, {7, 12}}

    assert {:ok, %{}} = Headways.get_all("place-jfk", 0)
    assert %{load_state: :loaded} = Headways.status()
  end

  test "rejects invalid providers" do
    assert_raise ArgumentError, fn -> Headways.Runtime.start_link(schedule_provider: String) end
    assert_raise KeyError, fn -> Headways.Runtime.start_link([]) end
  end
end
