# SPDX-License-Identifier: Apache-2.0
defmodule Zygo.Deps do
  @moduledoc """
  A dependency set built from a lockfile you uploaded.

  `state` is `"building"`, `"ready"` or `"failed"`. A build is minutes, so
  `Zygo.put_deps/3` answers as soon as the files are on disk and the work
  happens on the host — poll `Zygo.deps/2`, or send the `Zygo.serve_runtime/4`
  and let `retries:` wait out the 503.

  `log` is the build's own output. It is on this struct rather than at a
  second URL because the caller looking at `"failed"` is the caller who needs
  it. `tenants` are the tenants that uploaded these files; empty is the
  operator's own.

  `digests` is the SHA-256 of each uploaded file, in hex, which tells which
  set your files built; `bytes` is what the built set takes on the host's
  disk, 0 until it is built. `stopped_at` is the limit in bytes the build
  outgrew, when that is why it failed.
  """
  import Zygo.Parse

  @known ~w(id state kind image error log files tenants digests bytes stopped_at)

  defstruct id: "",
            state: "building",
            kind: "",
            image: "",
            error: nil,
            log: "",
            files: %{},
            tenants: [],
            digests: %{},
            bytes: 0,
            stopped_at: nil,
            extra: %{}

  @type t :: %__MODULE__{
          id: String.t(),
          state: String.t(),
          kind: String.t(),
          image: String.t(),
          error: String.t() | nil,
          log: String.t(),
          files: %{String.t() => non_neg_integer()},
          tenants: [String.t()],
          digests: %{String.t() => String.t()},
          bytes: non_neg_integer(),
          stopped_at: pos_integer() | nil,
          extra: map()
        }

  @doc "Whether the set finished building and can be named by a pool."
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{state: state}), do: state == "ready"

  @doc "Whether the build is still running."
  @spec building?(t()) :: boolean()
  def building?(%__MODULE__{state: state}), do: state == "building"

  @doc false
  def parse(raw) when is_map(raw) do
    %__MODULE__{
      id: str(raw, "id"),
      state: str(raw, "state", "building"),
      kind: str(raw, "kind"),
      image: str(raw, "image"),
      error: raw["error"],
      log: str(raw, "log"),
      files: map(raw, "files"),
      tenants: list(raw, "tenants"),
      digests: map(raw, "digests"),
      bytes: int(raw, "bytes"),
      stopped_at: raw["stopped_at"],
      extra: extra(raw, @known)
    }
  end
end
