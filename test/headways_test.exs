defmodule HeadwaysTest do
  use ExUnit.Case
  doctest Headways

  test "greets the world" do
    assert Headways.hello() == :world
  end
end
