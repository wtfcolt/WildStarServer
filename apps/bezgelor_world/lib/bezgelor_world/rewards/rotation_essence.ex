defmodule BezgelorWorld.Rewards.RotationEssence do
  @moduledoc """
  The essence of a rotation-essence quest reward (Quest2RewardType_RotationEssence,
  type 10: the level 50 daily and weekly quests; `objectId` 0, `objectAmount` 24, 40 or 240).

  The reward names an amount but no currency: retail paid the essence the game's
  reward rotation had on offer that day (Crimson, Cobalt, Viridian or Violet Essence,
  AccountCurrencyType 15 to 18; the client's `RewardRotationEssence` table lists them
  with the level and difficulty they apply to). The rotation schedule itself is a
  server table the client does not have, so the day's essence is **designed**: the
  rows the character's level allows form a list of distinct currencies, in id order,
  and the quest day (reset at 10:00 UTC, like the dailies' repeat reset) picks one
  by `rem(day, count)`. Everyone gets the same essence on the same day and the
  four take turns. Pure: the caller supplies the rows and the time.

  Not done: the premium `RotationEssences` reward property (38, a multiplier on this
  reward for Signature accounts), the weekly bonus rotation shown in the group finder
  (`ServerRewardRotations` stays empty) and marking the reward as received for the day
  (`ServerRewardRotationLockedAdd`).
  """

  # Quest resets happen at 10:00 UTC (`Quest.QuestLog.next_reset/2`)
  @reset_hour 10

  @doc "The quest day of `now`: the UTC date, starting at the 10:00 UTC reset."
  @spec quest_day(DateTime.t()) :: Date.t()
  def quest_day(%DateTime{} = now), do: now |> DateTime.add(-@reset_hour * 3600, :second) |> DateTime.to_date()

  @doc """
  The account currency to pay on `now` to a character of `level`, from the
  `RewardRotationEssence` `rows`; `:none` when no row applies.
  """
  @spec currency([map()], non_neg_integer(), DateTime.t()) :: {:ok, pos_integer()} | :none
  def currency(rows, level, %DateTime{} = now) do
    currencies =
      rows
      |> Enum.filter(&(Map.get(&1, :minPlayerLevel, 0) <= level))
      |> Enum.map(& &1.accountCurrencyTypeId)
      |> Enum.filter(&BezgelorWorld.ContentPhases.account_currency_open?/1) # reckless: content phases
      |> Enum.uniq()
      |> Enum.sort()

    case currencies do
      [] -> :none
      list -> {:ok, Enum.at(list, rem(Date.to_gregorian_days(quest_day(now)), length(list)))}
    end
  end
end
