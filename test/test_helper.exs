{:ok, _} = Dstar.Utility.StreamRegistry.start(grace_ms: 100)

# assert_receive waits for another process, so its timeout only limits how
# long a broken test hangs. ExUnit's default is 100 ms, and on a busy machine
# a 100 ms timer alone can fire half a second late.
ExUnit.start(exclude: [:browser], assert_receive_timeout: 5_000)

defmodule Dstar.TestLog do
  @moduledoc false

  # `ExUnit.CaptureLog` captures what every process logs while it runs, so in
  # an `async: true` test the log can hold another test's entries. Assert on
  # the entries that mention something only this test logs, such as its own
  # handler module.
  def entries_about(log, marker) when is_binary(log) and is_binary(marker) do
    log
    |> String.split(~r/\n(?=\d\d:\d\d:\d\d\.\d{3} )/, trim: true)
    |> Enum.filter(&String.contains?(&1, marker))
  end
end
