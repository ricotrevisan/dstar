{:ok, _} = Dstar.Utility.StreamRegistry.start(grace_ms: 100)

# assert_receive waits for another process, so its timeout only limits how
# long a broken test hangs. ExUnit's default is 100 ms, and on a busy machine
# a 100 ms timer alone can fire half a second late.
ExUnit.start(exclude: [:browser], assert_receive_timeout: 5_000)
