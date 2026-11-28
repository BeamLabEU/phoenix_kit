defmodule PhoenixKit.Modules.Storage.WatermarkImageSetTest do
  @moduledoc """
  A watermark (V237) is only worth something if the clean original is not handed
  out next to the marked sizes. `Storage.list_image_set_variants/1` and
  `list_image_set_variants_for_files/1` — what `<.image_set>`, `<.photo_gallery>`
  and the media gallery build their pictures from — leave the original out (and a
  clean size as wide as a marked one) when the file's set has a watermark on, so a
  wide or high-DPI screen never picks the unmarked picture from a `srcset`.

  The renditions are written as rows: what is offered depends on the names and
  widths only, not on drawing anything.
  """
  use PhoenixKit.DataCase, async: false

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias PhoenixKit.Modules.Shared.Components.ImageSet
  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{FileInstance, Libraries, VariantSets}
  alias PhoenixKit.Users.Auth
  alias PhoenixKitWeb.Components.Core.PhotoGallery

  setup do
    n = System.unique_integer([:positive])

    {:ok, set} = VariantSets.create_variant_set(%{name: "Marked serving #{n}"})
    {:ok, library} = Libraries.create_system_library(%{name: "Marked serving #{n}"})
    {:ok, library} = VariantSets.set_library_variant_set(library, set.uuid)

    {:ok, set} =
      VariantSets.update_watermark(VariantSets.get_variant_set(set.uuid), %{
        "enabled" => "true",
        "text" => "example.com",
        "dimensions" => ["large"]
      })

    {:ok, user} =
      Auth.register_user(%{
        "email" => "wm-serving-#{n}@example.com",
        "password" => "ValidPassword123!"
      })

    %{set: set, library: library, user: user}
  end

  # A file with completed image renditions of these names and widths.
  defp file!(ctx, library_uuid, renditions) do
    {:ok, file} =
      Storage.create_file(%{
        original_file_name: "p.jpg",
        file_name: "p.jpg",
        mime_type: "image/jpeg",
        file_type: "image",
        ext: "jpg",
        size: 100,
        file_checksum: "c#{System.unique_integer([:positive])}",
        user_file_checksum: "u#{System.unique_integer([:positive])}",
        user_uuid: ctx.user.uuid,
        library_uuid: library_uuid,
        status: "active"
      })

    for {name, width} <- renditions do
      %FileInstance{}
      |> FileInstance.changeset(%{
        file_uuid: file.uuid,
        variant_name: name,
        file_name: "#{file.uuid}/#{name}",
        mime_type: if(String.ends_with?(name, "_webp"), do: "image/webp", else: "image/jpeg"),
        ext: "jpg",
        checksum: :sha256 |> :crypto.hash(name) |> Base.encode16(case: :lower),
        size: 10,
        width: width,
        height: div(width, 2),
        processing_status: "completed"
      })
      |> Repo.insert!()
    end

    file
  end

  @renditions [
    {"original", 4000},
    {"large", 1600},
    {"large_webp", 1600},
    {"medium", 800},
    {"xl_clean", 2400}
  ]

  defp names(variants), do: variants |> Enum.map(& &1.variant_name) |> Enum.sort()

  test "a watermarked file's list has no original and no clean size as wide as a marked one",
       ctx do
    file = file!(ctx, ctx.library.uuid, @renditions)

    assert names(Storage.list_image_set_variants(file.uuid)) ==
             ["large", "large_webp", "medium"]
  end

  test "a file of a set without a watermark keeps every rendition", ctx do
    file = file!(ctx, Libraries.media_uuid(), @renditions)

    assert names(Storage.list_image_set_variants(file.uuid)) ==
             Enum.sort(Enum.map(@renditions, &elem(&1, 0)))
  end

  test "switching the watermark off brings the original back", ctx do
    file = file!(ctx, ctx.library.uuid, @renditions)
    {:ok, _} = VariantSets.update_watermark(ctx.set, %{"enabled" => "false"})

    assert "original" in names(Storage.list_image_set_variants(file.uuid))
  end

  test "the batch applies each file's own set", ctx do
    marked = file!(ctx, ctx.library.uuid, @renditions)
    clean = file!(ctx, Libraries.media_uuid(), @renditions)

    map = Storage.list_image_set_variants_for_files([marked.uuid, clean.uuid])

    refute "original" in names(map[marked.uuid])
    assert "original" in names(map[clean.uuid])
  end

  test "watermarks_for_files/1 reads each file's set in one go", ctx do
    marked = file!(ctx, ctx.library.uuid, [])
    clean = file!(ctx, Libraries.media_uuid(), [])

    watermarks = VariantSets.watermarks_for_files([marked.uuid, clean.uuid, "not-a-uuid"])

    assert %{enabled: true, dimensions: ["large"]} = watermarks[marked.uuid]
    refute match?(%{enabled: true}, watermarks[clean.uuid])
    assert map_size(watermarks) == 2
    assert VariantSets.watermarks_for_files([]) == %{}
  end

  test "<.image_set> of a watermarked file never offers the original", ctx do
    file = file!(ctx, ctx.library.uuid, @renditions)
    assigns = %{uuid: file.uuid}

    html = rendered_to_string(~H|<ImageSet.image_set file_uuid={@uuid} alt="" />|)

    assert html =~ "/#{file.uuid}/large/"
    assert html =~ "1600w"
    refute html =~ "/#{file.uuid}/original/"
    refute html =~ "4000w"
    refute html =~ "2400w"
  end

  test "the gallery's src and download are the widest watermarked size", ctx do
    file = file!(ctx, ctx.library.uuid, @renditions)
    large = Enum.find(Storage.list_image_set_variants(file.uuid), &(&1.variant_name == "large"))

    [photo] = PhotoGallery.normalize([file.uuid])
    assert photo.src == large.url
    assert photo.download == large.url
    refute "original" in names(photo.variants)

    # Variants the caller loaded itself, original included, get the same rule.
    preloaded =
      for {name, width} <- @renditions,
          do: %{variant_name: name, mime_type: "image/jpeg", width: width, url: "/f/#{name}"}

    [photo] = PhotoGallery.normalize([%{file_uuid: file.uuid, variants: preloaded}])
    assert photo.download == "/f/large"
    assert names(photo.variants) == ["large", "large_webp", "medium"]
  end

  test "an uppercase file uuid is the same file: the clean original stays out", ctx do
    file = file!(ctx, ctx.library.uuid, @renditions)
    upper = String.upcase(file.uuid)

    assert names(Storage.list_image_set_variants(upper)) ==
             ["large", "large_webp", "medium"]

    preloaded =
      for {name, width} <- @renditions,
          do: %{variant_name: name, mime_type: "image/jpeg", width: width, url: "/f/#{name}"}

    [photo] = PhotoGallery.normalize([%{file_uuid: upper, variants: preloaded}])
    assert photo.file_uuid == file.uuid
    assert photo.download == "/f/large"
    refute "original" in names(photo.variants)
  end
end
