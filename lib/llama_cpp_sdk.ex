defmodule LlamaCppSdk do
  @moduledoc """
  `llama.cpp` SDK and `self_hosted_inference_core` backend package.

  `LlamaCppSdk` supports two complementary modes targeting `llama-server`
  (`llama.cpp` `b13023`):

  1. **Client-only HTTP / SSE mode (`LlamaCppSdk.Client`)** — Connect directly
     to an already-running `llama-server` (or `llama-server.exe` on Windows)
     for `/v1/chat/completions`, `/v1/completions`, `/v1/embeddings`,
     `/v1/models`, `/v1/responses`, `/v1/messages`, `/health`, `/props`,
     `/slots`, `/completion`, `/infill`, `/tokenize`, `/detokenize`,
     `/apply-template`, `/reranking`, JSON schema / GBNF grammar output, and
     loopback locality checks (`local?/1`, `locality/1`) without spawning OS
     subprocesses.
  2. **Managed backend mode (`self_hosted_inference_core`)** — Normalize
     `llama-server` boot specs, render launch flags, probe readiness and health,
     and publish OpenAI-compatible `EndpointDescriptor` values through the
     self-hosted runtime kernel.
  """

  alias LlamaCppSdk.{Backend, BootSpec, Client}

  alias SelfHostedInferenceCore.{
    BackendManifest,
    ConsumerManifest,
    EndpointDescriptor,
    InstanceSpec
  }

  @type metadata :: %{
          app: atom(),
          backend: atom(),
          version: String.t()
        }

  @doc """
  Returns package metadata.

  ## Examples

      iex> LlamaCppSdk.backend_id()
      :llama_cpp_sdk

  """
  @spec metadata() :: metadata()
  def metadata do
    %{
      app: :llama_cpp_sdk,
      backend: backend_id(),
      version: version()
    }
  end

  @doc """
  Returns the backend identifier published to `self_hosted_inference_core`.
  """
  @spec backend_id() :: :llama_cpp_sdk
  def backend_id, do: :llama_cpp_sdk

  @doc """
  Returns the current package version.
  """
  @spec version() :: String.t()
  def version do
    case Application.spec(:llama_cpp_sdk, :vsn) do
      nil -> "0.2.0"
      version -> to_string(version)
    end
  end

  @doc """
  Creates a standalone HTTP/SSE client for an already-running `llama-server`.

  See `LlamaCppSdk.Client.new/1` for accepted target types and options.
  """
  @spec client(Client.init_target()) :: Client.t()
  def client(target \\ []), do: Client.new(target)

  @doc """
  Returns the normalized server root URL (without trailing `/v1`), or `nil` if invalid.
  """
  @spec base_url(Client.t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) ::
          String.t() | nil
  def base_url(target), do: Client.base_url(target)

  @doc """
  Returns `true` if the target is configured to reach a loopback HTTP endpoint
  (`localhost`, `127.0.0.0/8`, or `::1`), and `false` otherwise.

  This classifies the configured HTTP destination only; it does not inspect
  whether a local reverse proxy or tunnel forwards requests remotely.
  """
  @spec local?(Client.t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) ::
          boolean()
  def local?(target), do: Client.local?(target)

  @doc """
  Returns `:local` for loopback-configured endpoints and `:remote` otherwise.
  """
  @spec locality(Client.t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) ::
          :local | :remote
  def locality(target), do: Client.locality(target)

  @doc """
  Registers the `llama.cpp` backend with `self_hosted_inference_core`.
  """
  @spec register_backend() :: :ok | {:error, term()}
  def register_backend do
    SelfHostedInferenceCore.register_backend(Backend)
  end

  @doc """
  Unregisters the backend from `self_hosted_inference_core`.
  """
  @spec unregister_backend() :: :ok
  def unregister_backend do
    SelfHostedInferenceCore.unregister_backend(backend_id())
  end

  @doc """
  Returns the backend manifest published northbound.
  """
  @spec manifest() :: BackendManifest.t()
  def manifest, do: Backend.manifest()

  @doc """
  Normalizes a raw boot spec into `%LlamaCppSdk.BootSpec{}`.
  """
  @spec boot_spec(BootSpec.t() | keyword() | map()) :: {:ok, BootSpec.t()} | {:error, term()}
  def boot_spec(%BootSpec{} = spec), do: {:ok, spec}
  def boot_spec(attrs) when is_list(attrs) or is_map(attrs), do: BootSpec.new(attrs)

  @doc """
  Normalizes a raw boot spec and raises on invalid input.
  """
  @spec boot_spec!(BootSpec.t() | keyword() | map()) :: BootSpec.t()
  def boot_spec!(%BootSpec{} = spec), do: spec
  def boot_spec!(attrs), do: BootSpec.new!(attrs)

  @doc """
  Builds the `SelfHostedInferenceCore.InstanceSpec` for this backend.
  """
  @spec instance_spec(BootSpec.t() | keyword() | map()) ::
          {:ok, InstanceSpec.t()} | {:error, term()}
  def instance_spec(spec_or_attrs) do
    with {:ok, %BootSpec{} = spec} <- boot_spec(spec_or_attrs) do
      {:ok,
       InstanceSpec.new!(
         backend: backend_id(),
         startup_kind: :spawned,
         execution_surface: spec.execution_surface,
         backend_options: %{boot_spec: spec},
         metadata: spec.metadata
       )}
    end
  end

  @doc """
  Ensures a `:spawned` runtime instance for the given boot spec.
  """
  @spec ensure_instance(BootSpec.t() | keyword() | map(), keyword()) ::
          {:ok, SelfHostedInferenceCore.ensure_result()} | {:error, term()}
  def ensure_instance(spec_or_attrs, opts \\ []) do
    with {:ok, %InstanceSpec{} = instance_spec} <- instance_spec(spec_or_attrs) do
      SelfHostedInferenceCore.ensure_instance(instance_spec, opts)
    end
  end

  @doc """
  Resolves an endpoint for a compatible consumer through the shared kernel.
  """
  @spec resolve_endpoint(BootSpec.t() | keyword() | map(), ConsumerManifest.t(), keyword()) ::
          {:ok, SelfHostedInferenceCore.resolve_result()} | {:error, term()}
  def resolve_endpoint(spec_or_attrs, %ConsumerManifest{} = consumer_manifest, opts \\ []) do
    with {:ok, %InstanceSpec{} = instance_spec} <- instance_spec(spec_or_attrs) do
      SelfHostedInferenceCore.resolve_endpoint(instance_spec, consumer_manifest, opts)
    end
  end

  @doc """
  Returns backend compatibility for a consumer manifest.
  """
  @spec compatibility(ConsumerManifest.t()) :: SelfHostedInferenceCore.CompatibilityResult.t()
  def compatibility(%ConsumerManifest{} = consumer_manifest) do
    SelfHostedInferenceCore.compatibility(backend_id(), consumer_manifest)
  end

  @doc """
  Publishes the current endpoint descriptor for an instance.
  """
  @spec publish_endpoint(String.t()) ::
          {:ok, SelfHostedInferenceCore.EndpointDescriptor.t()} | {:error, term()}
  def publish_endpoint(instance_id) when is_binary(instance_id) do
    SelfHostedInferenceCore.publish_endpoint(instance_id)
  end
end
