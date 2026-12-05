defmodule LlamaCppSdk.BootSpecTest do
  use ExUnit.Case, async: true

  alias ExecutionPlane.Command
  alias LlamaCppSdk.{BootSpec, CommandBuilder}

  test "normalizes a boot spec into endpoint-ready defaults" do
    assert {:ok, spec} =
             BootSpec.new(
               model: "/models/Qwen3-14B-Instruct-Q4_K_M.gguf",
               port: 8091,
               ctx_size: 8_192,
               gpu_layers: "all",
               threads: 6,
               parallel: 2,
               flash_attn: true,
               embeddings: true,
               api_key: "local-token",
               api_prefix: "/llama",
               environment: %{"LLAMA_CACHE" => "/tmp/llama-cache"},
               metadata: %{deployment: :test}
             )

    assert spec.binary_path == "llama-server"
    assert spec.launcher_args == []
    assert spec.model == "/models/Qwen3-14B-Instruct-Q4_K_M.gguf"
    assert spec.alias == "Qwen3-14B-Instruct-Q4_K_M"
    assert spec.model_identity == "Qwen3-14B-Instruct-Q4_K_M"
    assert spec.host == "127.0.0.1"
    assert spec.port == 8091
    assert spec.gpu_layers == :all
    assert spec.flash_attn == :on
    assert spec.execution_surface == [surface_kind: :local_subprocess]
    assert spec.root_url == "http://127.0.0.1:8091"
    assert spec.base_url == "http://127.0.0.1:8091/llama/v1"
    assert spec.health_url == "http://127.0.0.1:8091/health"
    assert spec.headers == %{"authorization" => "Bearer local-token"}
    assert spec.environment["LLAMA_CACHE"] == "/tmp/llama-cache"
  end

  test "derives endpoint headers from api_key_file for northbound clients" do
    api_key_file =
      Path.join(System.tmp_dir!(), "llama_cpp_sdk_api_key_#{System.unique_integer()}")

    on_exit(fn ->
      File.rm(api_key_file)
    end)

    File.write!(api_key_file, "file-token\n")

    assert {:ok, spec} =
             BootSpec.new(
               model: "/models/demo.gguf",
               api_key_file: api_key_file
             )

    assert spec.api_key_file == api_key_file
    assert spec.headers == %{"authorization" => "Bearer file-token"}
  end

  test "renders the normalized boot spec into a llama-server command" do
    spec =
      BootSpec.new!(
        binary_path: "llama-server",
        model: "/models/demo.gguf",
        alias: "demo-model",
        host: "0.0.0.0",
        port: 8088,
        ctx_size: 16_384,
        gpu_layers: 99,
        threads: 8,
        threads_batch: 4,
        parallel: 3,
        flash_attn: :auto,
        embeddings: true,
        api_key: "fixture-token",
        api_prefix: "/proxy",
        timeout_seconds: 120,
        extra_args: ["--verbose", "--no-webui"],
        environment: %{"LLAMA_CACHE" => "/var/lib/llama-cache"}
      )

    assert %Command{command: "llama-server", args: args, env: env} = CommandBuilder.command(spec)

    assert args == [
             "--model",
             "/models/demo.gguf",
             "--alias",
             "demo-model",
             "--host",
             "0.0.0.0",
             "--port",
             "8088",
             "--ctx-size",
             "16384",
             "--gpu-layers",
             "99",
             "--threads",
             "8",
             "--threads-batch",
             "4",
             "--parallel",
             "3",
             "--flash-attn",
             "auto",
             "--embedding",
             "--api-key",
             "fixture-token",
             "--api-prefix",
             "/proxy",
             "--timeout",
             "120",
             "--verbose",
             "--no-webui"
           ]

    assert env["LLAMA_CACHE"] == "/var/lib/llama-cache"
  end

  test "instance keys stay stable across additive metadata changes" do
    first =
      BootSpec.new!(
        model: "/models/demo.gguf",
        alias: "demo-model",
        port: 8092,
        metadata: %{deployment: :a}
      )

    second =
      BootSpec.new!(
        model: "/models/demo.gguf",
        alias: "demo-model",
        port: 8092,
        metadata: %{deployment: :b}
      )

    third =
      BootSpec.new!(
        model: "/models/demo.gguf",
        alias: "demo-model",
        port: 8093,
        metadata: %{deployment: :a}
      )

    assert BootSpec.instance_key(first) == BootSpec.instance_key(second)
    refute BootSpec.instance_key(first) == BootSpec.instance_key(third)
  end

  test "rejects unix socket hosts for the first HTTP endpoint release" do
    assert {:error, {:unsupported_host, "/tmp/llama.sock"}} =
             BootSpec.new(model: "/models/demo.gguf", host: "/tmp/llama.sock")
  end

  test "rejects non-local execution surfaces for the first backend release" do
    assert {:error, {:unsupported_execution_surface, :ssh_exec}} =
             BootSpec.new(
               model: "/models/demo.gguf",
               execution_surface: [surface_kind: :ssh_exec]
             )
  end

  test "normalizes bounded string execution surface keys" do
    assert {:ok, spec} =
             BootSpec.new(
               model: "/models/demo.gguf",
               execution_surface: %{
                 "surface_kind" => "local_subprocess",
                 "target_id" => "target-1",
                 "lease_ref" => "lease-1"
               }
             )

    assert spec.execution_surface[:surface_kind] == :local_subprocess
    assert spec.execution_surface[:target_id] == "target-1"
    assert spec.execution_surface[:lease_ref] == "lease-1"
  end

  test "rejects unknown execution surface keys" do
    assert {:error, {:unsupported_execution_surface_key, "unexpected"}} =
             BootSpec.new(
               model: "/models/demo.gguf",
               execution_surface: %{
                 "surface_kind" => "local_subprocess",
                 "unexpected" => "value"
               }
             )
  end

  test "normalizes pooling strings through bounded values" do
    assert {:ok, spec} =
             BootSpec.new(
               model: "/models/demo.gguf",
               pooling: "mean"
             )

    assert spec.pooling == :mean

    assert {:error, {:pooling, "nearest"}} =
             BootSpec.new(model: "/models/demo.gguf", pooling: "nearest")
  end

  test "renders modern llama.cpp b13023 KV-cache, jinja, fit, reasoning, and diagnostic flags" do
    spec =
      BootSpec.new!(
        model: "/models/qwen.gguf",
        alias: "qwen",
        ctx_size: 8_192,
        gpu_layers: 99,
        cache_type_k: "q8_0",
        cache_type_v: "q8_0",
        jinja: true,
        fit: :on,
        reasoning: :auto,
        reasoning_format: "deepseek",
        reasoning_effort: "medium",
        reasoning_budget: 2_048,
        context_shift: false,
        metrics: true,
        props: true,
        slots: true
      )

    args = CommandBuilder.args(spec)

    assert "--cache-type-k" in args
    assert "q8_0" in args
    assert "--cache-type-v" in args
    assert "--jinja" in args
    assert "--fit" in args
    assert "--reasoning" in args
    assert "--reasoning-format" in args
    assert "deepseek" in args
    assert "--reasoning-effort" in args
    assert "medium" in args
    assert "--reasoning-budget" in args
    assert "2048" in args
    assert "--no-context-shift" in args
    assert "--metrics" in args
    assert "--props" in args
    assert "--slots" in args
  end
end
