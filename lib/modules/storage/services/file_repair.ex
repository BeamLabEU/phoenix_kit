defmodule PhoenixKit.Modules.Storage.FileRepair do
  @moduledoc """
  Puts one file's storage right: what `FileReport.verify/1` finds wrong, and
  what the reconciler would make.

  It does, in order:

    1. **Reads every copy back** (`FileReport.verify/1`).
    2. **Copies a good copy over a bad one** — a copy that is gone from its
       bucket or whose bytes differ from the checksum recorded for it — from
       another bucket that holds a good one (`Manager.copy_object/3`).
    3. **Makes again what no good copy is left of**, when it is a size made
       from the original (`VariantGenerator.generate_variant/5`, which also
       uses a fresh key for a repaired size). An original with no good
       copy anywhere cannot be made again: that is reported, not hidden — and
       because every size is made from the original, nothing is made from an
       original that is damaged.
    4. **Records a copy it finds** in an enabled bucket for an object with no
       location row (`Locations.record/2`).
    5. **Reconciles** (`Reconciler.reconcile_file/1`): sizes the variant set
       wants and the file lacks, sizes made from another spec, and copies where
       the storage profile wants them.
    6. **Reads everything back again**, so the result says what is right now.

  Steps 2 to 4 run twice: a size made again may leave a bucket of the file's
  profile without it, and the second pass copies it there.

  Returns `{:ok, %{actions: [action], verification: [result]}}`, where an action
  is `%{name:, kind:, bucket:, from:}` and `kind` is one of `:restored`,
  `:regenerated`, `:recorded`, `:unrecoverable`, `:unreadable`, `:skipped`,
  `:failed` or `:reconciled`. `{:error, :edit_in_progress}` while an image edit
  is rendering: the bytes are about to change. `{:error, :busy}` while another
  repair or reconciliation holds the file lock, or `{:error, :not_found}` if
  the file was deleted.
  """

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Audit
  alias PhoenixKit.Modules.Storage.File, as: StorageFile
  alias PhoenixKit.Modules.Storage.FileReport
  alias PhoenixKit.Modules.Storage.Locations
  alias PhoenixKit.Modules.Storage.Manager
  alias PhoenixKit.Modules.Storage.Reconciler
  alias PhoenixKit.Modules.Storage.VariantGenerator

  @passes 2

  @type action :: %{
          name: String.t(),
          kind: atom(),
          bucket: String.t() | nil,
          from: String.t() | nil
        }

  @spec repair(StorageFile.t(), keyword()) ::
          {:ok, %{actions: [action()], verification: [map()], problems_left: non_neg_integer()}}
          | {:error, :edit_in_progress | :busy | :not_found}
  def repair(file, opts \\ [])

  def repair(%StorageFile{} = file, opts) do
    case Reconciler.with_file_lock(file.uuid, fn -> repair_locked(file.uuid, opts) end) do
      :skipped -> {:error, :busy}
      result -> result
    end
  end

  # Under the file's lock.
  defp repair_locked(uuid, opts) do
    case Storage.get_file(uuid) do
      nil -> {:error, :not_found}
      %StorageFile{edit_state: "pending"} -> {:error, :edit_in_progress}
      current -> Manager.with_bucket_answers(fn -> do_repair(current, opts) end)
    end
  end

  defp do_repair(file, opts) do
    {actions, original_ok?} =
      Enum.reduce_while(1..@passes, {[], true}, fn pass, {done, _ok?} ->
        current = reload(file)
        # The first reading is what finds the damage; it is the one recorded.
        audit = if pass == 1, do: Keyword.put(opts, :found_by, "repair")
        {taken, original_ok?} = repair_objects(current, FileReport.verify(current, audit: audit))

        # A pass that did nothing leaves nothing for the next one.
        if taken == [],
          do: {:halt, {done, original_ok?}},
          else: {:cont, {done ++ taken, original_ok?}}
      end)

    current = reload(file)

    # Sizes and placements are the reconciler's. Not while the original is
    # damaged beyond repair (it would make sizes from bad bytes), and not after a
    # copy could not be put right: the reconciler trusts a bucket that holds the
    # object, and could drop the only good copy elsewhere in favour of a bad one.
    reconcile =
      if original_ok? and
           not Enum.any?(actions, &(&1.kind in [:failed, :unreadable, :unrecoverable, :skipped])),
         do: reconcile(current),
         else: []

    actions = Enum.uniq_by(actions, &{&1.name, &1.kind, &1.bucket}) ++ reconcile
    final = reload(file)
    verification = FileReport.verify(final)

    # What is still wrong counts what verification found and what the file lacks
    # (a size, the original), and a reconciliation that could not finish.
    problems_left =
      FileReport.problem_count(final, verification, reconciled?: reconciled?(reconcile))

    # The trail: what was done to this file, and how much was still wrong.
    Audit.log_repair(current, actions, problems_left, opts)

    {:ok, %{actions: actions, verification: verification, problems_left: problems_left}}
  end

  # False only when the reconciler said it could not finish.
  defp reconciled?(actions),
    do: not Enum.any?(actions, &(&1.kind == :reconciled and &1.outcome == :stale))

  # The reconciler's pass, and what it changed: a size it made, a copy it placed or
  # took away. The pass itself is one `:reconciled` line (the report's summary; it
  # is not written to the trail); the changes are actions of their own.
  defp reconcile(file) do
    before = FileReport.renditions(file)
    outcome = Reconciler.reconcile_file(file)
    changes = reconcile_changes(before, FileReport.renditions(reload(file)))

    changes ++ [action("original", :reconciled, outcome: outcome)]
  end

  defp reconcile_changes(before, later) do
    old = Map.new(before, &{&1.name, &1})

    Enum.flat_map(later, fn row ->
      prior = Map.get(old, row.name)

      # A size that was made is stored where it was made: not a placement of its own.
      case made(row, prior) do
        [] -> placed(row, prior)
        made -> made
      end
    end)
  end

  defp made(%{state: :ok, name: name}, %{state: state}) when state in [:missing, :failed, :stale],
    do: [action(name, if(state == :missing, do: :made, else: :regenerated))]

  defp made(_row, _prior), do: []

  # Copies on buckets the file was not on, and no longer on buckets it was.
  defp placed(row, prior) do
    now = bucket_map(row)
    was = if prior, do: bucket_map(prior), else: %{}

    for(
      {uuid, name} <- now,
      not Map.has_key?(was, uuid),
      do: placement(row.name, :copied, uuid, name)
    ) ++
      for(
        {uuid, name} <- was,
        not Map.has_key?(now, uuid),
        do: placement(row.name, :removed, uuid, name)
      )
  end

  defp bucket_map(row), do: Map.new(row.copies, &{to_string(&1.bucket.uuid), &1.bucket.name})

  defp placement(rendition, kind, uuid, name),
    do: action(rendition, kind, bucket: name, bucket_uuid: uuid)

  # ── objects ───────────────────────────────────────────────────

  # One pass over the instances, the original first. `{actions, original_ok?}`.
  defp repair_objects(file, results) do
    instances = Storage.list_file_instances(file.uuid)
    by_name = Enum.group_by(results, & &1.name)
    expected = VariantGenerator.expected_variants(file)

    {ordered_originals, others} = Enum.split_with(instances, &(&1.variant_name == "original"))

    # No original at all (its record is gone): nothing to make a size from.
    start =
      if ordered_originals == [],
        do: {[action("original", :unrecoverable)], false},
        else: {[], true}

    Enum.reduce(ordered_originals ++ others, start, fn instance, {done, original_ok?} ->
      rows = Map.get(by_name, instance.variant_name, [])
      {taken, healthy?} = repair_instance(file, instance, rows, expected, original_ok?)
      {done ++ taken, if(instance.variant_name == "original", do: healthy?, else: original_ok?)}
    end)
  end

  # `healthy?` is whether the instance has a good copy when this is done.
  defp repair_instance(file, instance, rows, expected, original_ok?) do
    %{good: good, bad: bad, unreadable: unreadable} = sort_copies(rows)
    name = instance.variant_name
    left = unread(name, unreadable)

    # Every copy the records name is bad, but another bucket may hold a good one
    # nothing recorded (an object copied by hand, a location row never written).
    {good, silent} =
      if good == [] and bad != [],
        do: good_elsewhere(file, instance, rows),
        else: {good, []}

    cond do
      # Nothing recorded: perhaps the object is there and only the row is missing.
      good == [] and bad == [] and unreadable == [] ->
        found_or_remake(file, instance, expected, original_ok?)

      bad == [] ->
        {left, good != []}

      good != [] ->
        restores = Enum.map(bad, &restore(instance, &1, hd(good)))
        # A copy that could not be put right is still bad: not "healthy".
        {restores ++ left, Enum.all?(restores, &(&1.kind == :restored))}

      # A size is made again from an intact original without waiting: it takes
      # a new key, so a copy nobody could check is not written over.
      remakeable?(instance, expected, original_ok?) ->
        remake(file, instance, expected, original_ok?, [])

      unreadable != [] or silent != [] ->
        # What cannot be made again is not given up while a bucket that could
        # not say may hold it. Left for a later attempt.
        {left ++ unread(name, silent), false}

      true ->
        remake(file, instance, expected, original_ok?, left)
    end
  end

  # The copies a verification found, by what they turned out to be.
  defp sort_copies(rows) do
    held = Enum.filter(rows, & &1.bucket)

    %{
      good: for(%{result: r, bucket: b} <- held, r == :ok or match?({:unrecorded, _}, r), do: b),
      bad: for(%{result: r, bucket: b} <- held, damaged?(r), do: b),
      unreadable: for(%{result: {:error, _}, bucket: b} <- held, do: b)
    }
  end

  defp found_or_remake(file, instance, expected, original_ok?) do
    case good_elsewhere(file, instance, []) do
      {[], silent} ->
        if silent == [] or remakeable?(instance, expected, original_ok?),
          do: remake(file, instance, expected, original_ok?, []),
          else: {unread(instance.variant_name, silent), false}

      {found, _silent} ->
        {Enum.map(
           found,
           &action(instance.variant_name, :recorded, bucket: &1.name, bucket_uuid: &1.uuid)
         ), true}
    end
  end

  # A size the file's set still asks for, while there is a good original to make
  # it from. The original and a burned copy cannot be made again.
  defp remakeable?(%{variant_name: "original"}, _expected, _original_ok?), do: false

  defp remakeable?(%{variant_name: name}, expected, original_ok?),
    do: original_ok? and Enum.any?(expected, fn {_dimension, n, _format} -> n == name end)

  defp unread(name, buckets),
    do: for(b <- buckets, do: action(name, :unreadable, bucket: b.name, bucket_uuid: b.uuid))

  # Enabled buckets the records do not name for this object: `{found, silent}`,
  # those that hold it with the checksum it was stored with (each recorded as a
  # location) and those that could not say.
  defp good_elsewhere(file, instance, rows) do
    recorded = FileReport.recorded_checksum(file, instance)
    named = for %{bucket: %{uuid: uuid}} <- rows, do: to_string(uuid)

    answers =
      for bucket <- Storage.list_enabled_buckets(),
          to_string(bucket.uuid) not in named,
          recorded != nil do
        {bucket, Manager.checksum_in(bucket, instance.file_name, FileReport.sum_opts(recorded))}
      end

    found =
      for {bucket, {:ok, read}} <- answers,
          FileReport.comparable_sum(read) == recorded do
        Locations.record(instance.file_name, bucket.uuid)
        bucket
      end

    {found, for({bucket, {:error, {:unchecked, _}}} <- answers, do: bucket)}
  end

  defp damaged?(:not_found), do: true
  defp damaged?({:mismatch, _recorded, _actual}), do: true
  defp damaged?(_), do: false

  defp restore(instance, %{enabled: false} = bad, _good),
    do: action(instance.variant_name, :skipped, bucket: bad.name, bucket_uuid: bad.uuid)

  defp restore(instance, bad, good) do
    case Manager.copy_object(good, bad, instance.file_name) do
      :ok ->
        action(instance.variant_name, :restored,
          bucket: bad.name,
          bucket_uuid: bad.uuid,
          from: good.name,
          from_uuid: good.uuid
        )

      {:error, _reason} ->
        action(instance.variant_name, :failed,
          bucket: bad.name,
          bucket_uuid: bad.uuid,
          from: good.name,
          from_uuid: good.uuid
        )
    end
  end

  # No good copy. A size is made again from the original; the original, and
  # anything not made from a size (a burned copy), cannot be.
  defp remake(file, instance, expected, original_ok?, extra) do
    name = instance.variant_name

    case {name, Enum.find(expected, fn {_d, n, _f} -> n == name end)} do
      {"original", _} ->
        {[action(name, :unrecoverable) | extra], false}

      {_, nil} ->
        {[action(name, :unrecoverable) | extra], false}

      {_, _} when not original_ok? ->
        {[action(name, :skipped) | extra], false}

      {_, {dimension, name, format}} ->
        case VariantGenerator.generate_variant(file, dimension, name, format, fresh_key: true) do
          {:ok, _} -> {[action(name, :regenerated) | extra], true}
          _ -> {[action(name, :failed) | extra], false}
        end
    end
  end

  defp action(name, kind, opts \\ []) do
    %{
      name: name,
      kind: kind,
      bucket: opts[:bucket],
      bucket_uuid: opts[:bucket_uuid],
      from: opts[:from],
      from_uuid: opts[:from_uuid],
      outcome: opts[:outcome]
    }
  end

  defp reload(file), do: Storage.get_file(file.uuid) || file
end
