defmodule BezgelorWorld.ContentPhases.Manifest do
  @moduledoc """
  The content phase manifest (`priv/content_phases/manifest.json`, or the file named by the
  `CONTENT_PHASES_FILE` environment variable), compiled for lookups.

  A gate is a named group of content with an `unlock_phase`. While the current phase is below
  it the gate is closed, and everything it lists is held back. Each list key is one kind of
  thing (`@id_kinds`); the same id may be named by several gates and is held back while any of
  them is closed. Three keys are not lists of ids:

    * `prime_max_level`: while the gate is closed, the highest Prime level offered
    * `vendor_item_level_caps`: while the gate is closed, gear above the cap is hidden at that
      vendor (`"default"` for every vendor not named)
    * `vendor_additions`: the opposite way round, offered while the gate is open:
      `%{"<creature id>" => [%{"item_id" => id, "costs" => [extra cost]}]}`

  `loot_item_level_caps` gives, per phase, the highest item level a random gear roll may pick in
  each loot context (`BezgelorWorld.ContentPhases.Loot`); the table of the highest phase at or
  below the current one applies, so a phase lifts a cap by listing a table without it.

  The fork's own data (Reckless): docs/content-phases.md in the WildStarLinux repository.
  """

  @id_kinds ~w(worlds portal_creatures transport_creatures matching_game_types matching_maps quests items
              vendor_creatures schematics reward_tracks reward_track_rows world_bosses account_currencies)

  @contexts ~w(open_world public_event expedition adventure dungeon world_boss raid)

  defstruct default_phase: 1,
            phases: [],
            gates: [],
            index: %{},
            loot_caps: %{},
            source: nil

  @type t :: %__MODULE__{}

  @doc "The id kinds a gate can list."
  def id_kinds, do: @id_kinds

  @doc "The loot contexts a cap table can name."
  def contexts, do: @contexts

  @doc "The manifest path: `CONTENT_PHASES_FILE`, else the one shipped in priv."
  @spec path() :: String.t()
  def path do
    case System.get_env("CONTENT_PHASES_FILE") do
      p when is_binary(p) and p != "" -> p
      _ -> Path.join(priv_dir(), "manifest.json")
    end
  end

  @doc "The folder of the fork's shipped content phase data."
  @spec priv_dir() :: String.t()
  def priv_dir do
    case :code.priv_dir(:bezgelor_world) do
      dir when is_list(dir) -> Path.join(List.to_string(dir), "content_phases")
      _ -> Path.expand("../../../priv/content_phases", __DIR__)
    end
  end

  @doc "Read and compile the manifest at `path`. `{:ok, manifest}` or `{:error, reason}`."
  @spec load(String.t()) :: {:ok, t()} | {:error, term()}
  def load(path \\ path()) do
    with {:ok, body} <- File.read(path),
         {:ok, json} <- Jason.decode(body) do
      compile(json, path)
    end
  end

  @doc "Compile a decoded manifest. `{:ok, manifest}` or `{:error, reason}`."
  @spec compile(map(), String.t() | nil) :: {:ok, t()} | {:error, term()}
  def compile(json, source \\ nil)

  def compile(%{"gates" => gates} = json, source) when is_list(gates) do
    with {:ok, gates} <- gates |> Enum.map(&gate/1) |> collect(),
         :ok <- unique_ids(gates),
         {:ok, caps} <- loot_caps(Map.get(json, "loot_item_level_caps", %{})) do
      {:ok,
       %__MODULE__{
         default_phase: Map.get(json, "current_phase", 1),
         phases: for(%{"id" => id} = p <- Map.get(json, "phases", []), do: {id, Map.get(p, "name", "")}),
         gates: gates,
         index: index(gates),
         loot_caps: caps,
         source: source
       }}
    end
  end

  def compile(_json, _source), do: {:error, :no_gates}

  defp gate(%{"id" => id, "unlock_phase" => phase} = g) when is_binary(id) and is_integer(phase) do
    ids =
      for kind <- @id_kinds, Map.has_key?(g, kind), into: %{} do
        {String.to_atom(kind), Enum.map(g[kind], &key/1)}
      end

    {:ok,
     %{
       id: id,
       unlock_phase: phase,
       summary: Map.get(g, "summary", ""),
       ids: ids,
       prime_max_level: Map.get(g, "prime_max_level"),
       vendor_caps: vendor_caps(Map.get(g, "vendor_item_level_caps", %{})),
       vendor_additions: vendor_additions(Map.get(g, "vendor_additions", %{}))
     }}
  end

  defp gate(other), do: {:error, {:bad_gate, Map.get(other, "id", other)}}

  # World bosses are slugs; everything else is an integer id.
  defp key(id) when is_integer(id), do: id
  defp key(id) when is_binary(id), do: id

  defp vendor_caps(caps) do
    for {k, v} <- caps, not String.starts_with?(k, "_"), into: %{} do
      {if(k == "default", do: :default, else: String.to_integer(k)), v}
    end
  end

  defp vendor_additions(adds) do
    for {k, items} <- adds, not String.starts_with?(k, "_"), into: %{} do
      {String.to_integer(k),
       for %{"item_id" => id} = i <- items do
         %{item_id: id, costs: Enum.map(Map.get(i, "costs", []), &cost/1)}
       end}
    end
  end

  @doc "An extra cost as the vendor packet takes it."
  def cost(%{"type" => t, "item_or_currency_id" => id, "quantity" => n}),
    do: %{type: t, item_or_currency_id: id, quantity: n}

  defp collect(results) do
    case Enum.find(results, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(results, fn {:ok, g} -> g end)}
      error -> error
    end
  end

  defp unique_ids(gates) do
    dupes = gates |> Enum.frequencies_by(& &1.id) |> Enum.filter(fn {_, n} -> n > 1 end)
    if dupes == [], do: :ok, else: {:error, {:duplicate_gates, Enum.map(dupes, &elem(&1, 0))}}
  end

  # %{kind => %{id => [{gate_id, unlock_phase}]}}
  defp index(gates) do
    for g <- gates, {kind, ids} <- g.ids, id <- ids, reduce: %{} do
      acc ->
        Map.update(acc, kind, %{id => [{g.id, g.unlock_phase}]}, fn m ->
          Map.update(m, id, [{g.id, g.unlock_phase}], &[{g.id, g.unlock_phase} | &1])
        end)
    end
  end

  # %{phase => %{context => %{normal: cap, veteran: cap}}}
  defp loot_caps(tables) when is_map(tables) do
    Enum.reduce_while(tables, {:ok, %{}}, fn {phase, table}, {:ok, acc} ->
      case Integer.parse(phase) do
        {n, ""} ->
          caps =
            for {ctx, v} <- table, ctx in @contexts, into: %{} do
              case v do
                %{} = m -> {String.to_atom(ctx), %{normal: m["normal"], veteran: m["veteran"] || m["normal"]}}
                n when is_integer(n) -> {String.to_atom(ctx), %{normal: n, veteran: n}}
              end
            end

          {:cont, {:ok, Map.put(acc, n, caps)}}

        _ ->
          {:halt, {:error, {:bad_cap_phase, phase}}}
      end
    end)
  end

  defp loot_caps(_), do: {:error, :bad_loot_caps}
end
