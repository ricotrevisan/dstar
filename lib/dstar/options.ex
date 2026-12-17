defmodule Dstar.Options do
  @moduledoc false

  # The one check for option keys. Every public function and macro that takes
  # options runs it before anything else, so a misspelt key raises instead of
  # being ignored. It belongs to the functional core: it must not depend on
  # Phoenix or the page layer.
  #
  # `function` is how the caller is named in the message, such as
  # "Dstar.Elements.patch/3" or "use Dstar.Page". Pass a literal where the
  # call is hot: the patch functions run for every SSE event.

  # Raises `ArgumentError` unless `opts` is a keyword list whose keys are all
  # in `accepted`.
  @spec reject_unknown!(term(), String.t(), [atom()]) :: :ok
  def reject_unknown!([], _function, _accepted), do: :ok

  def reject_unknown!(opts, function, accepted) do
    if known?(opts, accepted), do: :ok, else: reject!(opts, function, accepted)
  end

  # One pass and no allocation. The lists are short, so a linear membership
  # test is faster than building a set.
  defp known?([{key, _value} | rest], accepted) when is_atom(key) do
    :lists.member(key, accepted) and known?(rest, accepted)
  end

  defp known?([], _accepted), do: true
  defp known?(_not_a_keyword_list, _accepted), do: false

  defp reject!(opts, function, accepted) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError,
            "#{function} expects its options as a keyword list, got: #{inspect(opts)}"
    end

    unknown = Enum.uniq(Keyword.keys(opts)) -- accepted

    raise ArgumentError, "#{function} does not accept #{keys(unknown)}. " <> accepts(accepted)
  end

  defp accepts([]), do: "It takes no options."
  defp accepts(accepted), do: "Accepted options: #{keys(accepted)}."

  defp keys(keys), do: Enum.map_join(keys, ", ", &inspect/1)
end
