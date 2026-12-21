defmodule BezgelorWorld.ContentPhases.Vendors do
  @moduledoc """
  What a vendor offers under the content phases (Reckless fork), applied to the shop
  `BezgelorWorld.Vendor.open/2` built (one marked line there), so purchases, which look items up
  in the opened shop, follow it too:

    * a vendor named by a closed gate (`vendor_creatures`) opens an empty shop
    * an item named by a closed gate (`items`) is not offered
    * gear (Item2 families 1, 2 and 15, `@gear_families`) above the vendor's item-level cap (`vendor_item_level_caps`
      of a closed gate) is not offered
    * the open gates' `vendor_additions` are offered after the vendor's own list
    * the retail extra costs of `priv/content_phases/vendor_extra_costs.json` are charged, whatever
      the phase (bezgelor's vendor lists kept no extra costs, so Merchant Joka and Merchant Zaraak
      sold raid gear and imprints for credits; the costs come from their archived Jabbithole pages,
      `tools/phases/vendor_extra_costs.py`)

  Nothing is removed from the vendor data: raising the phase puts the items back.
  """

  alias BezgelorWorld.ContentPhases
  alias BezgelorWorld.ContentPhases.Manifest

  @gear_families [1, 2, 15]
  @costs_key {__MODULE__, :extra_costs}

  @doc "The shop `vendor` (`%{items: [...]}`) of `creature_id` under the current phase."
  @spec apply(non_neg_integer(), map()) :: map()
  def apply(creature_id, %{items: items} = vendor) do
    costs = Map.get(extra_costs(), creature_id, %{})
    cap = ContentPhases.vendor_item_level_cap(creature_id)

    own =
      if ContentPhases.vendor_open?(creature_id),
        do: for(i <- items, offered?(i.item_id, cap), do: with_costs(i, Map.get(costs, i.item_id))),
        else: []

    added =
      for %{item_id: id, costs: c} <- ContentPhases.vendor_additions(creature_id),
          ContentPhases.item_open?(id),
          known_item?(id),
          do: with_costs(%{item_id: id, category_index: 0}, c)

    %{vendor | items: (own ++ added) |> Enum.with_index(1) |> Enum.map(fn {i, n} -> Map.put(i, :index, n) end)}
  end

  def apply(_creature_id, vendor), do: vendor

  @doc "Is `item_id` offered at a vendor whose gear cap is `cap` (nil = none)?"
  @spec offered?(non_neg_integer(), non_neg_integer() | nil) :: boolean()
  def offered?(item_id, cap) do
    ContentPhases.item_open?(item_id) and
      (is_nil(cap) or
         case item(item_id) do
           {:ok, %{family_id: f} = item} when f in @gear_families -> (Map.get(item, :power_level) || 0) <= cap
           _ -> true
         end)
  end

  defp known_item?(id), do: match?({:ok, _}, item(id))

  defp item(id) do
    BezgelorData.get_item(id)
  rescue
    # (the tables not loaded)
    ArgumentError -> :error
  end

  # An entry that already has its own extra costs (a NexusForever vendor row) keeps them.
  defp with_costs(item, nil), do: item
  defp with_costs(item, []), do: item

  defp with_costs(item, costs) do
    if Map.get(item, :extra_cost1) do
      item
    else
      [c1 | rest] = costs
      item |> Map.put(:extra_cost1, c1) |> then(&if(rest == [], do: &1, else: Map.put(&1, :extra_cost2, hd(rest))))
    end
  end

  @doc "The retail extra costs: `%{creature_id => %{item_id => [cost]}}`."
  @spec extra_costs() :: map()
  def extra_costs do
    case :persistent_term.get(@costs_key, nil) do
      nil ->
        c = load_costs()
        :persistent_term.put(@costs_key, c)
        c

      c ->
        c
    end
  end

  defp load_costs do
    with {:ok, body} <- File.read(Path.join(Manifest.priv_dir(), "vendor_extra_costs.json")),
         {:ok, json} <- Jason.decode(body) do
      for {creature, items} <- json, into: %{} do
        {String.to_integer(creature),
         for({item, costs} <- items, into: %{}, do: {String.to_integer(item), Enum.map(costs, &Manifest.cost/1)})}
      end
    else
      _ -> %{}
    end
  end
end
